"""Local EdgeDeck recording cleanup. Stdout is a single JSON reply for the app."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

# The app bundle also carries these scripts. Import without writing into its
# signed resource directory when Python is launched directly from Finder.
sys.dont_write_bytecode = True
from replay import repeated_tail_start


HERE = Path(__file__).resolve().parent


class Review(Exception):
    """The source is valid but the automatic edit has insufficient evidence."""


def command(args, **kwargs):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kwargs)
    if result.returncode:
        detail = result.stderr.decode(errors="replace").strip().splitlines()
        raise ValueError(detail[-1] if detail else f"{args[0]} 执行失败")
    return result.stdout


def probe(source):
    result = command(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(source)])
    data = json.loads(result)
    streams = [s for s in data["streams"] if s["codec_type"] == "video" and not s.get("disposition", {}).get("attached_pic")]
    if not streams:
        raise ValueError("没有可读取的视频轨道")
    video = streams[0]
    w, h = video["width"], video["height"]
    rotate = next((s["rotation"] for s in video.get("side_data_list", []) if "rotation" in s), 0)
    if round(rotate) % 90:
        raise Review("画面旋转角度不规则，需要手动处理。")
    if round(rotate) % 180:
        w, h = h, w
    if video.get("color_transfer") in {"smpte2084", "arib-std-b67"}:
        raise Review("这是一段 HDR 录屏，请保留原片并使用支持 HDR 的编辑器。")
    duration = float(data["format"]["duration"])
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError("无法读取有效录制时长")
    audio_count = sum(s["codec_type"] == "audio" for s in data["streams"])
    return w, h, duration, video["index"], audio_count


def matching_recipe(source):
    recipe = HERE / "wechat-codexhost.json"
    identity = json.loads(recipe.read_text())["source"]
    if source.stat().st_size != identity["size_bytes"]:
        return None
    digest = hashlib.sha256()
    with source.open("rb") as f:
        for block in iter(lambda: f.read(1024*1024), b""):
            digest.update(block)
    return recipe if digest.hexdigest() == identity["sha256"] else None


def restore(source, output, recipe):
    renderer = str(HERE / "restore_layers.py")
    params = [str(source), str(output), "--recipe", str(recipe)]
    work = os.environ.get("EDGEDECK_CLEANUP_WORK")
    if work:
        # tempfile's default search falls back to /tmp when a volume goes offline.
        params += ["--work-dir", work]
    env = {**os.environ, "UV_OFFLINE": "1", "UV_PYTHON_DOWNLOADS": "never", "PYTHONDONTWRITEBYTECODE": "1"}
    configured = os.environ.get("EDGEDECK_CLEANUP_PYTHON")
    if configured:
        command([configured, renderer, *params], env=env)
        return
    if shutil.which("uv"):
        installed_cache = Path.home() / "Library/Application Support/EdgeDeck/RecordingCleanup/uv-cache"
        if installed_cache.is_dir():
            env.setdefault("UV_CACHE_DIR", str(installed_cache))
        try:
            command(["uv", "run", "--offline", "--no-project", "--script", renderer, *params], env=env)
            return
        except ValueError as exc:
            uv_error = str(exc)
    else:
        uv_error = "系统未找到 uv"
    available = subprocess.run([sys.executable, "-c", "import cv2,numpy"], capture_output=True)
    if available.returncode:
        raise ValueError("本地修补运行环境未就绪或渲染失败：" + uv_error)
    command([sys.executable, renderer, *params], env=env)


def outer_chrome(samples, height, stride):
    """Identify solid window chrome only around a stable, centered pillarboxed player."""
    # Sample both margins, away from icons at the very edge.
    def bright(row):
        edges = row[6:22] + row[-22:-6]
        return sum(v > 38 for v in edges) >= len(edges)*0.84

    def band(flags):
        limit = max(1, len(flags)//4)
        for y in range(limit):
            if not any(flags[y:y+3]):
                return y if y >= 4 else 0
        return 0

    def edge(row):
        left = next((i for i,v in enumerate(row) if v > 35), len(row))
        right = next((i for i,v in enumerate(reversed(row)) if v > 35), len(row))
        return left if 8 <= left <= .38*stride and abs(left-right) <= 3 else None

    guesses = []
    for raw in samples:
        rows = [raw[y*stride:(y+1)*stride] for y in range(height)]
        flags = [bright(row) for row in rows]
        central = rows[height//4:height*3//4:max(1,height//100)]
        paired = [x for x in (edge(row) for row in central) if x is not None]
        if not paired:
            continue
        pos = sorted(paired)[len(paired)//2]
        if sum(abs(v-pos) <= 2 for v in paired) >= len(central)*.42:
            guesses.append((band(flags),band(flags[::-1]),pos))
    if len(guesses) < 3 or len(guesses) != len(samples):
        return 0,0
    tops,bottoms,positions=zip(*guesses)
    if max(positions)-min(positions)>3:
        return 0,0
    return (min(tops) if max(tops)-min(tops)<=2 else 0,
            min(bottoms) if max(bottoms)-min(bottoms)<=2 else 0)


def full_pass_bounds(source, video_index, body):
    """Running union of FFmpeg cropdetect observations over the entire recording."""
    w,h,x,y=body
    filters=f"crop={w}:{h}:{x}:{y}:exact=1,format=yuv420p,cropdetect=limit=22:round=2:reset=0:skip=0"
    args=["ffmpeg","-nostdin","-hide_banner","-nostats","-loglevel","info","-i",str(source),
          "-map",f"0:{video_index}","-an","-vf",filters,"-fps_mode","passthrough","-enc_time_base:v","filter","-f","null","-"]
    pattern=re.compile(rb"crop=(\d+):(\d+):(\d+):(\d+)")
    bounds=None
    with subprocess.Popen(args,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE) as process:
        for line in process.stderr:
            match=pattern.search(line)
            if match:
                cw,ch,cx,cy=map(int,match.groups())
                if min(cw,ch)>0 and cx+cw<=w and cy+ch<=h:
                    bounds=(cw,ch,cx,cy)
        if process.wait():
            raise ValueError("无法完整分析录屏")
    return bounds


def removed_pixels_are_dark(source, video_index, body, bounds):
    # Line averages alone can miss a small logo, subtitle, or last-frame caption.
    # Mask out the proposed kept area and reject if any other luma pixel is bright.
    w,h,x,y=body
    cw,ch,cx,cy=bounds
    filters=(f"crop={w}:{h}:{x}:{y}:exact=1,format=yuv420p,"
             f"drawbox=x={cx}:y={cy}:w={cw}:h={ch}:color=black:t=fill,signalstats,"
             "metadata=mode=select:key=lavfi.signalstats.YMAX:value=48:function=greater,scale=2:2")
    found=command(["ffmpeg","-v","error","-nostdin","-i",str(source),"-map",f"0:{video_index}",
                   "-an","-vf",filters,"-frames:v","1","-fps_mode","passthrough","-enc_time_base:v","filter",
                   "-pix_fmt","gray","-f","rawvideo","-"])
    return not found


def chrome_stays_static(source, video_index, width, height, top, bottom):
    """Confirm the proposed title/footer bands stay still throughout playback."""
    bands = [(top, 0), (bottom, height - bottom)]
    bands = [(size, y) for size, y in bands if size > 0]
    if not bands:
        return True
    source_label = f"[0:{video_index}]"
    if len(bands) == 2:
        graph = [source_label + "split[upper][lower]"]
        inputs = ["[upper]", "[lower]"]
    else:
        graph, inputs = [], [source_label]
    for i, ((size, y), label) in enumerate(zip(bands, inputs)):
        graph.append(f"{label}crop={width}:{size}:0:{y}:exact=1,"
                     f"scale=48:6:flags=area,setsar=1,format=rgb24[band{i}]")
    result = "[band0]"
    if len(bands) == 2:
        graph.append("[band0][band1]vstack[result]")
        result = "[result]"
    args = ["ffmpeg", "-v", "error", "-nostdin", "-i", str(source), "-filter_complex",
            ";".join(graph), "-map", result, "-fps_mode", "passthrough",
            "-enc_time_base:v", "filter", "-f", "rawvideo", "-"]
    frame_bytes = 48 * 6 * 3 * len(bands)
    with subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        reference = process.stdout.read(frame_bytes)
        try:
            for frame in iter(lambda: process.stdout.read(frame_bytes), b""):
                if len(frame) != frame_bytes or any(abs(a-b) > 24 for a,b in zip(frame, reference)):
                    return False
            return len(reference) == frame_bytes and process.wait() == 0
        finally:
            if process.poll() is None:
                process.kill()
            process.wait()


def detect(source, info):
    w,h,duration,video_index,_=info
    stride=128
    samples=[]
    for fraction in (.03,.17,.34,.50,.68,.83,.96):
        thumb=command(["ffmpeg","-nostdin","-v","error","-ss",str(duration*fraction),"-i",str(source),
                       "-map",f"0:{video_index}","-frames:v","1","-vf",f"scale={stride}:{h}:flags=area",
                       "-pix_fmt","gray","-f","rawvideo","-"])
        if len(thumb)==stride*h:
            samples.append(thumb)
    top,bottom=outer_chrome(samples,h,stride)
    body=(w,h-top-bottom,0,top)
    bounds=full_pass_bounds(source,video_index,body)
    message="没有识别到可安全移除的边框，或界面文字压住了正文。请手选裁框和起止时间。"
    if not bounds:
        raise Review(message)
    cw,ch,cx,cy=bounds
    right=w-cx-cw
    lower=body[1]-cy-ch
    # A dark scene or an off-center desktop window can resemble an empty margin.
    if (min(cw,ch)<32 or cw*ch<w*h*.13 or abs(cx-right)>max(4,w*.035)
        or abs(cy-lower)>max(4,h*.035)):
        raise Review(message)
    if (top or bottom) and min(cx,right)<w*.05:
        raise Review(message)
    if max(cx,right,cy,lower)<max(4,min(w,h)*.012):
        raise Review(message)
    if (not removed_pixels_are_dark(source,video_index,body,bounds)
        or not chrome_stays_static(source,video_index,w,h,top,bottom)):
        raise Review(message)
    return cx,cy+top,cw,ch


def export(source, output, info, crop, keep):
    w,h,duration,video_index,audio=info
    x,y,cw,ch=crop
    start,end=keep
    if min(x,y)<0 or min(cw,ch)<=0 or cw%2 or ch%2 or x+cw>w or y+ch>h:
        raise ValueError(f"裁框须在 {w}×{h} 画面内，输出宽高须为偶数")
    if not (0<=start<end<=duration+.001):
        raise ValueError(f"所选时段超出录屏时长 {duration:.3f} 秒")
    if crop==(0,0,w,h) and start==0 and abs(end-duration)<.001:
        raise Review("选区与完整原片相同。可直接使用原片或缩小选区。")
    args=["ffmpeg","-nostdin","-hide_banner","-v","error","-n","-i",str(source)]
    vf=f"crop={cw}:{ch}:{x}:{y}:exact=1"
    trimming = start!=0 or abs(end-duration)>.001
    if trimming:
        vf=f"trim=start={start}:end={end},setpts=PTS-{start}/TB,"+vf
    args+=["-map",f"0:{video_index}","-vf",vf,"-c:v","libx264","-preset","fast","-crf","17",
           "-pix_fmt","yuv420p","-fps_mode:v","vfr","-enc_time_base:v","filter"]
    if audio:
        args+=["-map","0:a","-c:a","aac","-b:a","192k"]
        if trimming:
            args+=["-af",f"atrim=start={start}:end={end},asetpts=PTS-{start}/TB,aresample=async=1:first_pts=0,apad,atrim=duration={end-start}"]
    work = os.environ.get("EDGEDECK_CLEANUP_WORK") or output.parent
    with tempfile.TemporaryDirectory(dir=work,prefix=".edgedeck-clean-") as temp:
        ready=Path(temp)/"export.mp4"
        command(args+["-movflags","+faststart",str(ready)])
        check=probe(ready)
        if check[:2]!=(cw,ch) or check[-1]!=audio:
            raise ValueError("净版音视频轨道验证失败")
        os.link(ready,output)


class JSONParser(argparse.ArgumentParser):
    def error(self, message):
        print(json.dumps({"status": "error", "message": message}, ensure_ascii=False))
        self.exit(2)


def main():
    ap=JSONParser(description=__doc__)
    ap.add_argument("source",type=Path)
    ap.add_argument("output",type=Path)
    ap.add_argument("--crop",metavar="X,Y,W,H")
    ap.add_argument("--keep",metavar="START,END")
    a=ap.parse_args()
    paths=[os.environ.get("PATH",""),str(Path.home()/".local/bin"),"/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin"]
    os.environ["PATH"]=os.pathsep.join(p for p in paths if p)
    try:
        source=a.source.expanduser().resolve(strict=True)
        output=a.output.expanduser().absolute()
        if not source.is_file():
            raise ValueError("请选择一个本地录屏文件")
        if source.suffix.lower() not in {".mp4",".m4v",".mov"}:
            raise Review("这个容器需要人工处理。支持本地 MP4、M4V 和 MOV 录屏。")
        if output.suffix.lower()!=".mp4" or output.exists() or output.is_symlink() or output==source:
            raise ValueError("请选择新的 MP4 输出路径，已有文件将保留")
        for binary in ("ffmpeg","ffprobe"):
            if not shutil.which(binary):
                raise ValueError(f"缺少本机工具 {binary}")
        info=probe(source)
        manual=a.crop is not None or a.keep is not None
        recipe=None if manual else matching_recipe(source)
        if recipe:
            restore(source,output,recipe)
            mode="reviewed_recipe"
        elif manual:
            crop=tuple(map(int,a.crop.split(","))) if a.crop else (0,0,*info[:2])
            keep=tuple(map(float,a.keep.split(","))) if a.keep is not None else (0,info[2])
            export(source,output,info,crop,keep)
            mode="manual"
        else:
            whole = (0,0,*info[:2])
            try:
                crop=detect(source,info)
            except Review:
                crop = whole
            end = repeated_tail_start(source, info, crop)
            if end is None and crop == whole:
                raise Review("没有识别到可安全移除的外框或重复片尾。请手选画面与起止时间。")
            export(source,output,info,crop,(0,end if end is not None else info[2]))
            if end is None:
                mode = "outer_frame"
            else:
                mode = "replay_tail" if crop == whole else "outer_frame_and_replay"
        result={"status":"cleaned","output":str(output),"mode":mode}
    except Review as exc:
        result={"status":"needs_review","message":str(exc)}
    except (OSError,ValueError,KeyError,TypeError) as exc:
        print(json.dumps({"status":"error","message":str(exc)},ensure_ascii=False))
        return 1
    print(json.dumps(result,ensure_ascii=False))
    return 0


if __name__=="__main__":
    raise SystemExit(main())

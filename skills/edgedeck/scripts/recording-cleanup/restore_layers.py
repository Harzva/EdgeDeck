# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["numpy==2.5.5", "opencv-python-headless==4.14.0.94"]
# ///
"""Restore a reviewed recording recipe, using display pixels and half-open frame ranges.

crop/rect/probe/exclude are [x, y, width, height] in absolute display coordinates.
Each layers entry is applied in order. An aligned_patch samples its reference after
the preceding layers. FFmpeg with fsync, ffprobe, NumPy and OpenCV are required.
"""
import argparse
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

import cv2
import numpy as np


def probe(source, *args):
    return json.loads(subprocess.check_output(["ffprobe", "-v", "error", *args,
                                               "-of", "json", str(source)]))


def check_identity(source, match):
    if "size_bytes" in match and source.stat().st_size != match["size_bytes"]:
        raise ValueError("Recipe source byte count differs")
    if "sha256" in match:
        digest = hashlib.sha256()
        with source.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(chunk)
        if digest.hexdigest() != match["sha256"].lower():
            raise ValueError("Recipe source SHA-256 differs")


def rectangle(box, outer):
    x, y, w, h = box
    ox, oy, ow, oh = outer
    if any(type(v) is not int for v in box) or min(w,h) <= 0 or x < ox or y < oy or x+w > ox+ow or y+h > oy+oh:
        raise ValueError(f"Invalid rectangle {box} within {outer}")
    return np.s_[y-oy:y-oy+h, x-ox:x-ox+w]


def frame_range(bounds, count):
    a, b = bounds
    if type(a) is not int or type(b) is not int or not 0 <= a < b <= count:
        raise ValueError(f"Invalid frame range {bounds} for {count} frames")
    return a, b


def polygon(points, rect):
    pts = np.asarray(points)
    if pts.ndim != 2 or pts.shape[1] != 2 or len(pts) < 3 or not np.issubdtype(pts.dtype, np.integer):
        raise ValueError("Expected at least three integer pixel coordinates")
    pts = pts - np.asarray(rect[:2])
    if np.any(pts < 0) or np.any(pts >= np.asarray(rect[2:])):
        raise ValueError("Polygon is outside its rectangle")
    mask = np.zeros((rect[3], rect[2]), np.uint8)
    cv2.fillPoly(mask, [pts.astype(np.int32)], 255)
    return cv2.dilate(mask, np.ones((3,3), np.uint8))


def fetch_frames(source, numbers, canvas):
    if not numbers:
        return {}
    selection = "+".join(f"eq(n,{i})" for i in numbers)
    data = subprocess.check_output(["ffmpeg","-v","error","-i",str(source),"-map","0:v:0",
        "-vf",f"select='{selection}'","-frames:v",str(len(numbers)),"-fps_mode","passthrough",
        "-enc_time_base:v","filter","-pix_fmt","bgr24","-f","rawvideo","-"])
    w,h=canvas[2:]
    frames=np.frombuffer(data,np.uint8).reshape(len(numbers),h,w,3)
    return dict(zip(numbers,frames))


def apply_layers(frame, n, layers, raw):
    for (a,b), transform in layers:
        if a <= n < b:
            transform(frame,raw)
    return frame


def make_layer(item, crop, canvas, references, prior):
    kind=item["type"]
    if kind=="seek_bar":
        probe_rect=rectangle(item["probe"],canvas)
        top,bottom=item["rows"]
        lo,hi=top-crop[1],bottom-crop[1]
        if not 0<lo<hi<crop[3]:
            raise ValueError("Seek bar needs a clean row above and below")
        frac=(np.arange(1,hi-lo+1,dtype=float)/(hi-lo+1)).reshape(-1,1,1)
        def bar(im,raw):
            if np.median(raw[probe_rect])>item["threshold"]:
                im[lo:hi]=np.rint(im[lo-1]*(1-frac)+im[hi]*frac).astype(np.uint8)
        return bar
    if kind=="shade":
        floor=item["min_transmission"]
        slope=item["transmission_drop_per_row"]
        if not 0<floor<=1 or not np.isfinite(slope) or slope<0 or not np.isfinite(item["neutral_row"]):
            raise ValueError("Invalid shade transmission")
        rows=np.arange(crop[1],crop[1]+crop[3],dtype=np.float32)
        transmission=np.clip(1-(rows-item["neutral_row"])*slope,floor,1)
        affected=np.where(transmission<1)[0]
        start=int(affected[0]) if len(affected) else len(rows)
        gain=(1/transmission[start:])[:,None,None]
        def unshade(im,raw):
            im[start:]=np.rint(im[start:].astype(np.float32)*gain).clip(0,255).astype(np.uint8)
        return unshade
    rect=item["rect"]
    region=rectangle(rect,crop)
    if kind=="sampled_text":
        sample=references[item["sample_frame"]]
        gray=cv2.cvtColor(sample[rectangle(rect,canvas)],cv2.COLOR_BGR2GRAY)
        mask=np.zeros_like(gray)
        for r in item["regions"]:
            area=rectangle(r["rect"],rect)
            mask[area]=np.maximum(mask[area],np.where(gray[area]>r["min_luma"],255,0))
        mask=cv2.dilate(mask,np.ones((3,3),np.uint8))
    elif kind=="polygon":
        mask=polygon(item["points"],rect)
    elif kind=="aligned_patch":
        idx=item["sample_frame"]
        ref=references[idx]
        prepared=apply_layers(ref[rectangle(crop,canvas)].copy(),idx,prior,ref)
        patch=prepared[region].copy()
        alpha=cv2.GaussianBlur(polygon(item["points"],rect),(9,9),2).astype(np.float32)[:,:,None]/255
        track_mask=np.full(alpha.shape[:2],255,np.uint8)
        track_mask[rectangle(item["exclude"],rect)]=0
        ref_gray=cv2.cvtColor(patch,cv2.COLOR_BGR2GRAY)
        def align(im,raw):
            target=im[region]
            warp=np.eye(2,3,dtype=np.float32)
            try:
                _,warp=cv2.findTransformECC(cv2.cvtColor(target,cv2.COLOR_BGR2GRAY),ref_gray,
                    warp,cv2.MOTION_AFFINE,(cv2.TERM_CRITERIA_EPS|cv2.TERM_CRITERIA_COUNT,65,.0001),track_mask,3)
            except cv2.error:
                warp=np.eye(2,3,dtype=np.float32)
            mapped=cv2.warpAffine(patch,warp,tuple(rect[2:]),flags=cv2.INTER_LINEAR|cv2.WARP_INVERSE_MAP,
                                  borderMode=cv2.BORDER_REPLICATE)
            target[:]=np.rint(target*(1-alpha)+mapped*alpha).astype(np.uint8)
        return align
    else:
        raise ValueError(f"Unknown layer type {kind!r}")
    def fill(im,raw):
        im[region]=cv2.inpaint(np.ascontiguousarray(im[region]),mask,3,cv2.INPAINT_TELEA)
    return fill


def render(source, output, recipe, work):
    if output.exists() or output.is_symlink() or source==output:
        raise ValueError(f"Choose a new output path: {output}")
    if recipe["version"]!=1:
        raise ValueError("Unknown recipe version")
    match=recipe.get("source",{})
    check_identity(source,match)
    info=probe(source,"-show_streams","-show_format")
    video=next((s for s in info["streams"] if s["codec_type"]=="video"),None)
    if video is None:
        raise ValueError("Source has no video stream")
    has_audio=any(s["codec_type"]=="audio" for s in info["streams"])
    w,h=video["width"],video["height"]
    rotation=next((s["rotation"] for s in video.get("side_data_list",[]) if "rotation" in s),0)
    if rotation%90:
        raise ValueError("Only right-angle display rotations are supported")
    if rotation%180:
        w,h=h,w
    if (w,h)!=(match.get("width",w),match.get("height",h)):
        raise ValueError("Recipe display dimensions differ from input")
    if video.get("color_transfer") in {"smpte2084","arib-std-b67"}:
        raise ValueError("Use an HDR-aware renderer for this input")
    canvas=[0,0,w,h]
    crop=recipe.get("crop",canvas)
    cut=rectangle(crop,canvas)
    cw,ch=crop[2:]
    if cw%2 or ch%2:
        raise ValueError("MP4 output width and height must be even")
    frames=probe(source,"-select_streams","v:0","-show_frames",
        "-show_entries","frame=best_effort_timestamp,duration")["frames"]
    pts=[int(f["best_effort_timestamp"]) for f in frames]
    if not pts or any(b<=a for a,b in zip(pts,pts[1:])):
        raise ValueError("Source requires strictly increasing video timestamps")
    tb=Fraction(video["time_base"])
    first,last=frame_range(recipe.get("keep_frames",[0,len(pts)]),len(pts))
    # Prefer the presentation duration of the final sample, then its track duration.
    last_dur=int(frames[-1].get("duration",0))
    if last==len(pts) and not last_dur:
        if "duration_ts" in video:
            last_dur=int(video.get("start_pts",pts[0]))+int(video["duration_ts"])-pts[-1]
        if last_dur<=0:
            raise ValueError("No display duration for final frame")
    begin=pts[first]
    end=pts[last] if last<len(pts) else pts[-1]+last_dur
    if end<=pts[last-1]:
        raise ValueError("Invalid presentation end")
    items=recipe.get("layers",[])
    numbers=sorted({it["sample_frame"] for it in items if "sample_frame" in it})
    if any(type(n) is not int or not 0<=n<len(pts) for n in numbers):
        raise ValueError("Reference frame outside recording")
    references=fetch_frames(source,numbers,canvas)
    layers=[]
    for item in items:
        interval=frame_range(item.get("frames",[0,len(pts)]),len(pts))
        layers.append((interval,make_layer(item,crop,canvas,references,layers)))
    del references
    # fsync maps sequential raw pictures to the original presentation clock. A copy
    # at the last tick preserves the final hold, including on variable-rate input.
    timeline=[t-begin for t in pts[first:last]]
    duplicate=timeline[-1]<end-begin-1
    if duplicate:
        timeline.append(end-begin-1)
    with tempfile.TemporaryDirectory(dir=work) as td, tempfile.TemporaryDirectory(dir=output.parent) as pub:
        table=Path(td)/"pts.map"
        table.write_text("".join(f"{i} {t} {tb.numerator}/{tb.denominator}\n" for i,t in enumerate(timeline)))
        rendered=Path(pub)/"video.mp4"
        cmd=["ffmpeg","-v","error","-n","-copyts","-f","rawvideo","-pixel_format","bgr24","-video_size",f"{cw}x{ch}",
             "-framerate",str(1/tb),"-i","pipe:0"]
        if has_audio:
            tstart=float(begin*tb)
            tend=float(end*tb)
            duration=float((end-begin)*tb)
            cmd+=["-i",str(source),"-filter_complex",f"[1:a:0]atrim=start={tstart:.12f}:end={tend:.12f},"
                  f"asetpts=PTS-{tstart:.12f}/TB,aresample=async=1:first_pts=0,apad,atrim=duration={duration:.12f}[a]"]
        cmd+=["-map","0:v"]
        if has_audio:
            cmd+=["-map","[a]"]
        else:
            # Without AAC priming this track can start directly at zero. Avoid
            # edit-list rounding of the last display tick on short silent clips.
            cmd+=["-use_editlist","0"]
        cmd+=["-vf","fsync=pts.map,scale=out_color_matrix=bt709,format=yuv420p","-fps_mode:v","vfr",
              "-bsf:v",f"setts=duration='if(eq(N,{len(timeline)-1}),1,DURATION)'",
              "-enc_time_base:v",str(tb),"-movie_timescale",str(tb.denominator),
              "-video_track_timescale",str(tb.denominator),"-colorspace","bt709",
              "-color_primaries","bt709","-color_trc","bt709","-c:v","libx264","-bf","0","-crf","17",
              "-c:a","aac","-b:a","192k","-movflags","+faststart",str(rendered)]
        decode=["ffmpeg","-v","error","-i",str(source),"-map","0:v:0","-vf",
                f"trim=start_frame={first}:end_frame={last}","-fps_mode","passthrough","-enc_time_base:v","filter",
                "-frames:v",str(last-first),"-pix_fmt","bgr24","-f","rawvideo","pipe:1"]
        reader=subprocess.Popen(decode,stdout=subprocess.PIPE)
        try:
            encoder=subprocess.Popen(cmd,stdin=subprocess.PIPE,cwd=td)
            try:
                for n in range(first,last):
                    raw=np.frombuffer(reader.stdout.read(w*h*3),np.uint8).reshape(h,w,3)
                    img=apply_layers(raw[cut].copy(),n,layers,raw)
                    encoder.stdin.write(img.tobytes())
                if duplicate:
                    encoder.stdin.write(img.tobytes())
                encoder.stdin.close()
                if encoder.wait():
                    raise RuntimeError("FFmpeg encode failed")
            finally:
                if encoder.poll() is None:
                    encoder.kill()
                encoder.wait()
            if reader.wait():
                raise RuntimeError("FFmpeg decode failed")
        finally:
            reader.stdout.close()
            if reader.poll() is None:
                reader.kill()
            reader.wait()
        os.link(rendered,output)
    return {"output":str(output),"source_frames":[first,last],"size":[cw,ch],"duration":float((end-begin)*tb)}


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("source",type=Path)
    ap.add_argument("output",type=Path)
    ap.add_argument("--recipe",type=Path,required=True)
    ap.add_argument("--work-dir",type=Path,help="directory for temporary timestamp metadata")
    args=ap.parse_args()
    try:
        result=render(args.source.resolve(),args.output.absolute(),json.loads(args.recipe.read_text()),args.work_dir)
    except (KeyError,ValueError,TypeError,OSError,RuntimeError,subprocess.CalledProcessError) as e:
        ap.exit(1,f"{e}\n")
    print(json.dumps(result,ensure_ascii=False))


if __name__=="__main__":
    main()

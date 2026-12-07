"""Exercise automatic cut decisions, manual export and source preservation with FFmpeg."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


CLI = Path(__file__).resolve().parents[1] / "run.py"


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "requires local FFmpeg")
class CleanupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.work = Path(cls.tmp.name)
        cls.replay = cls.work / "replay.mp4"
        cls.mismatch = cls.work / "other-audio.mp4"
        cls.still = cls.work / "end-card.mp4"
        cls.ffmpeg(
            "-f", "lavfi", "-i", "testsrc2=size=160x128:rate=15:duration=14",
            "-f", "lavfi", "-i", "aevalsrc=0.4*sin(2*PI*(100*t+9*t*t)):s=48000:d=14",
            "-filter_complex",
            "[0:v]split[v][v2];[v2]trim=duration=4,setpts=PTS-STARTPTS[head];"
            "[v][head]concat=n=2:v=1:a=0,pad=320:128:80:0:black[video];"
            "[1:a]asplit[a][a2];[a2]atrim=duration=4,asetpts=PTS-STARTPTS[sound];"
            "[a][sound]concat=n=2:v=0:a=1[audio]",
            "-map", "[video]", "-map", "[audio]", "-c:v", "libx264", "-c:a", "aac", cls.replay,
        )
        cls.ffmpeg(
            "-i", cls.replay, "-f", "lavfi", "-i", "aevalsrc=0.4*sin(2*PI*(100*t+9*t*t)):s=48000:d=18",
            "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", cls.mismatch,
        )
        cls.ffmpeg("-f", "lavfi", "-i", "color=c=red:size=160x128:rate=15:duration=8", cls.still)

    @staticmethod
    def ffmpeg(*args):
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *args], check=True)

    def invoke(self, source, output, *options, expected_code=0):
        proc = subprocess.run(
            [sys.executable, CLI, source, output, *options], capture_output=True, text=True,
            env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"},
        )
        self.assertEqual(proc.returncode, expected_code, proc)
        return json.loads(proc.stdout)

    def assert_tracks(self, path, width, height, duration):
        streams = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-show_streams", "-of", "json", path,
        ]))["streams"]
        self.assertEqual([s["codec_type"] for s in streams], ["video", "audio"])
        self.assertEqual((streams[0]["width"], streams[0]["height"]), (width, height))
        for stream in streams:
            self.assertAlmostEqual(float(stream["duration"]), duration, places=2)

    def test_matching_video_and_audio_cut_exactly_at_restart(self):
        output = self.work / "clean.mp4"
        self.assertEqual(self.invoke(self.replay, output)["mode"], "outer_frame_and_replay")
        self.assert_tracks(output, 160, 128, 14)

    def test_different_audio_keeps_the_entire_tail(self):
        output = self.work / "full-time.mp4"
        self.assertEqual(self.invoke(self.mismatch, output)["mode"], "outer_frame")
        self.assert_tracks(output, 160, 128, 18)

    def test_static_and_single_frame_overlays_are_preserved(self):
        overlay = self.work / "caption.mp4"
        self.ffmpeg(
            "-f", "lavfi", "-i", "testsrc2=size=160x128:rate=15:duration=3", "-vf",
            "pad=320:128:80:0:black,drawbox=x=6:y=118:w=6:h=4:c=white:t=fill:enable='gte(t,2.9)'",
            overlay,
        )
        output = self.work / "uncertain.mp4"
        for source in (overlay, self.still):
            self.assertEqual(self.invoke(source, output)["status"], "needs_review")
            self.assertFalse(output.exists())

    def test_manual_crop_time_and_existing_output(self):
        output = self.work / "manual.mp4"
        options = ("--crop", "24,2,128,100", "--keep", "0.2,1.6")
        self.assertEqual(self.invoke(self.replay, output, *options)["mode"], "manual")
        self.assert_tracks(output, 128, 100, 1.4)
        before = output.read_bytes()
        self.assertEqual(self.invoke(self.replay, output, *options, expected_code=1)["status"], "error")
        self.assertEqual(before, output.read_bytes())


if __name__ == "__main__":
    unittest.main()

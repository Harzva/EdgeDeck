"""Conservative detection of a new playback that repeats the opening through EOF."""
from array import array
from bisect import bisect_left
import re
import subprocess
import sys


# The seek positions limit decode work on long recordings. We keep native frame
# timestamps so the cut falls at the actual transition, including on VFR input.
WINDOW_SECONDS = 12
MIN_REPEAT_SECONDS = 2.0
THUMB_WIDTH, THUMB_HEIGHT = 24, 16


def video_fingerprints(source, video_index, crop, seek):
    x, y, width, height = crop
    filters = (f"crop={width}:{height}:{x}:{y}:exact=1,"
               f"scale={THUMB_WIDTH}:{THUMB_HEIGHT}:flags=area,format=gray,showinfo")
    args = ["ffmpeg", "-nostdin", "-hide_banner", "-nostats", "-v", "info",
            "-copyts", "-start_at_zero", "-ss", str(seek), "-t", str(WINDOW_SECONDS + .5),
            "-i", str(source), "-map", f"0:{video_index}", "-an", "-vf", filters,
            "-fps_mode", "passthrough", "-enc_time_base:v", "filter", "-f", "rawvideo", "-"]
    proc = subprocess.run(args, capture_output=True)
    if proc.returncode:
        return []
    times = [float(t) for t in re.findall(rb"\bn:\s*\d+\s+pts:\s*-?\d+ pts_time:(\S+)", proc.stderr)]
    size = THUMB_WIDTH * THUMB_HEIGHT
    if len(proc.stdout) != len(times) * size or not times:
        return []
    return [(t, proc.stdout[i*size:(i+1)*size]) for i, t in enumerate(times)]


def difference(a, b):
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


def follows_opening(opening, times, tail, first):
    # Require a sequence of distinct images and compare every decoded tail frame,
    # including EOF. Static end cards and similar single frames provide no cut.
    anchors = []
    first_time = tail[first][0]
    for now, picture in tail[first:]:
        elapsed = now - first_time + times[0]
        index = bisect_left(times, elapsed)
        nearby = range(max(0, index-1), min(len(opening), index+2))
        corresponding = [i for i in nearby if abs(times[i] - elapsed) <= .045]
        if not any(difference(opening[i][1], picture) <= 2.8 for i in corresponding):
            return False
        if len(anchors) < 5 and all(difference(picture, old) >= 6 for old in anchors):
            anchors.append(picture)
    return len(anchors) >= 5


def audio_fingerprint(source, audio_index, seek, duration):
    args = ["ffmpeg", "-nostdin", "-v", "error", "-ss", str(seek), "-i", str(source),
            "-t", str(duration), "-map", f"0:a:{audio_index}", "-ac", "1", "-ar", "2000",
            "-f", "s16le", "-"]
    proc = subprocess.run(args, capture_output=True)
    if proc.returncode or len(proc.stdout) % 2:
        return []
    samples = array("h")
    samples.frombytes(proc.stdout)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def audio_agrees(source, audio_index, start, length):
    # Allow at most 20 ms of audio clock drift. Use the same alignment for the
    # entire suffix, and require audible, matching signal in each third.
    original = audio_fingerprint(source, audio_index, 0, length)
    repeated = audio_fingerprint(source, audio_index, start, length)
    count = min(len(original), len(repeated))
    if count < (length - .12) * 2000:
        return False
    margin = 40
    positions = range(margin, count-margin, 4)
    offsets = sorted(range(-margin, margin+1), key=abs)
    offset = min(offsets, key=lambda d: sum((original[i] - repeated[i+d])**2 for i in positions))
    for section in range(3):
        span = range(max(margin, count*section//3), min(count-margin, count*(section+1)//3))
        energy = sum(original[i]**2 for i in span)
        if not span or energy < 150**2 * len(span):
            return False
        error = sum((original[i] - repeated[i+offset])**2 for i in span)
        if error > .05 * energy:
            return False
    return True


def repeated_tail_start(source, info, crop):
    _, _, duration, stream, audio_count = info
    if duration < MIN_REPEAT_SECONDS * 2.5:
        return None
    opening = video_fingerprints(source, stream, crop, 0)
    tail = (opening if duration <= WINDOW_SECONDS else
            video_fingerprints(source, stream, crop, duration-WINDOW_SECONDS))
    if len(opening) < 6 or len(tail) < 6 or abs(opening[0][0]) > .05:
        return None
    # If audio or another stream extends beyond the last visible pictures, the
    # end is ambiguous. Keep it until the user chooses an out point.
    if not 0 < duration-tail[-1][0] <= .20:
        return None
    times = [t for t, _ in opening]
    matches = []
    for index in range(1, len(tail)):
        start, image = tail[index]
        length = duration - start
        if not MIN_REPEAT_SECONDS <= length <= min(WINDOW_SECONDS, duration*.40):
            continue
        if difference(opening[0][1], image) > 2.8:
            continue
        if difference(tail[index-1][1], image) < 7:
            continue
        if follows_opening(opening, times, tail, index):
            matches.append(start)
            if len(matches) > 1:
                return None
    if not matches:
        return None
    start = matches[0]
    if any(not audio_agrees(source, i, start, duration-start) for i in range(audio_count)):
        return None
    return start

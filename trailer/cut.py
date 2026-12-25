#!/usr/bin/env python3
"""Cuts the filmed takes, captions and music into `out/trailer/plunge-trailer.mp4` with ffmpeg.

    python3 trailer/cut.py

Reads `edl.py` (segments, captions, sounds), the takes `film.py` left in `out/trailer/takes/` (clips,
layouts, marks.json), `out/trailer/cards/` (cards.py) and `out/trailer/music.wav` (music.py). Writes one
1920×1080 60 fps segment per edit entry into `out/trailer/seg/`, joins them, lays the captions and the
fade over them, mixes the music with the games' effects on their marks, and makes `out/trailer/sheet.png`
(one frame a second) to look the cut over.
"""

import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import edl  # noqa: E402

OUT = os.path.join(REPO, "out", "trailer")
TAKES = os.path.join(OUT, "takes")
SEG = os.path.join(OUT, "seg")
FINAL = os.path.join(OUT, "plunge-trailer.mp4")
FPS = 60
# The element a `punch` frame crops: a game's canvas, or the launcher's screen.
PUNCH = ("div.pl-game", "div.lc-game")


def ffmpeg(*args):
    cmd = ["ffmpeg", "-v", "error", "-y"] + [str(a) for a in args]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if p.returncode != 0:
        raise SystemExit("cut: ffmpeg failed:\n%s\n%s" % (" ".join(cmd), p.stdout.decode("utf-8", "replace")))


def duration(path):
    p = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                       stdout=subprocess.PIPE, check=True)
    return float(p.stdout.decode().strip())


def clip_path(clip):
    take, name = clip.split("/")
    return os.path.join(TAKES, take, name + edl.THEME + ".mp4")


def punch_rect(clip):
    take = clip.split("/")[0]
    with open(os.path.join(TAKES, take, take + edl.THEME + ".layout.json")) as f:
        layout = json.load(f)
    k = layout["viewport"]["deviceScaleFactor"]
    for e in layout["elements"]:
        if e.get("visible") and e["path"].endswith(PUNCH):
            return [round(v * k) for v in e["rect"]]
    raise SystemExit("cut: no game or launcher screen in %s's layout" % take)


def segment(n, seg):
    length = seg["end"] - seg["start"]
    frames = round(length * FPS)
    dst = os.path.join(SEG, "%02d.mp4" % n)
    enc = ["-an", "-c:v", "libx264", "-preset", "medium", "-crf", "14", "-pix_fmt", "yuv420p", "-r", FPS,
           "-frames:v", frames, dst]
    if seg["frame"] == "still":
        card = os.path.join(OUT, seg["clip"].replace("/", os.sep) + ".png")
        ffmpeg("-loop", 1, "-t", length + 1, "-i", card, "-vf", "fps=%d,format=yuv420p" % FPS, *enc)
        return dst
    src = clip_path(seg["clip"])
    dur = duration(src)
    if seg["fit"]:
        timing = "setpts=PTS*%f,fps=%d" % (length / dur, FPS)
    else:
        if dur + 0.001 < seg["inp"] + length - 1.0 / FPS:
            raise SystemExit("cut: %s is %.3f s, the cut needs %.3f s" % (seg["clip"], dur, seg["inp"] + length))
        # Variable frame rate clips: pad the last frame, then take exact frames from `inp`.
        timing = "tpad=stop_mode=clone:stop_duration=1,fps=%d,trim=start=%f,setpts=PTS-STARTPTS" % (
            FPS, seg["inp"])
    frame = seg["frame"]
    if frame == "full":
        look = "scale=1920:1080:flags=lanczos"
    elif frame == "right":
        look = "crop=iw/2:ih:iw/2:0,scale=1920:1080:flags=lanczos"
    elif frame == "topleft":
        look = "crop=iw/2:ih/2:0:0,scale=1920:1080:flags=lanczos"
    elif frame == "punch":
        x, y, w, h = punch_rect(seg["clip"])
        look = "crop=%d:%d:%d:%d" % (w, h, x, y)
        if (w, h) != (1920, 1080):
            look += ",scale=1920:1080:flags=neighbor"
    else:
        raise SystemExit("cut: unknown frame %r" % frame)
    ffmpeg("-i", src, "-vf", "%s,%s,setsar=1" % (timing, look), *enc)
    return dst


def sound_marks():
    """(timeline seconds, effect file) for each recorded mark that lands inside its segment."""
    with open(os.path.join(TAKES, "marks.json")) as f:
        marks = json.load(f)
    hits = []
    for seg in edl.SEGMENTS:
        info = marks.get(seg["clip"])
        if not info or seg["fit"]:
            continue
        for name, ms in info["marks"]:
            t = seg["start"] + ms / 1000.0 - seg["inp"]
            if name in edl.SFX and seg["start"] <= t < seg["end"]:
                hits.append((t, os.path.join(REPO, edl.SFX[name])))
    return hits


def main():
    os.makedirs(SEG, exist_ok=True)
    parts = [segment(n, seg) for n, seg in enumerate(edl.SEGMENTS)]
    listing = os.path.join(SEG, "list.txt")
    with open(listing, "w") as f:
        f.writelines("file '%s'\n" % p for p in parts)
    video = os.path.join(SEG, "video.mp4")
    ffmpeg("-f", "concat", "-safe", 0, "-i", listing, "-c", "copy", video)

    inputs = ["-i", video, "-i", os.path.join(OUT, "music.wav")]
    graph, last = [], "0:v"
    for n, (_text, _gold, start, end) in enumerate(edl.CAPTIONS):
        inputs += ["-loop", 1, "-t", edl.TOTAL, "-i", os.path.join(OUT, "cards", "cap-%02d.png" % n)]
        i = n + 2
        graph.append("[%d:v]format=rgba,fade=t=in:st=%.2f:d=0.15:alpha=1,fade=t=out:st=%.2f:d=0.15:alpha=1[c%d]"
                     % (i, start, end - 0.15, n))
        graph.append("[%s][c%d]overlay=0:0:enable='between(t,%.2f,%.2f)'[v%d]" % (last, n, start, end, n))
        last = "v%d" % n
    graph.append("[%s]fade=t=out:st=%.2f:d=%.2f[vout]" % (last, edl.FADE_OUT, edl.TOTAL - edl.FADE_OUT))

    hits = sound_marks()
    first = len(edl.CAPTIONS) + 2
    mixins = ["[1:a]"]
    for n, (t, path) in enumerate(hits):
        inputs += ["-i", path]
        ms = round(t * 1000)
        graph.append("[%d:a]aresample=48000,aformat=channel_layouts=stereo,adelay=%d|%d,volume=%ddB[s%d]"
                     % (first + n, ms, ms, edl.SFX_GAIN_DB, n))
        mixins.append("[s%d]" % n)
    graph.append("%samix=inputs=%d:normalize=0:duration=first,loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000,"
                 "afade=t=out:st=%.2f:d=%.2f[aout]" % ("".join(mixins), len(mixins), edl.FADE_OUT,
                                                       edl.TOTAL - edl.FADE_OUT))
    ffmpeg(*inputs, "-filter_complex", ";".join(graph), "-map", "[vout]", "-map", "[aout]",
           "-c:v", "libx264", "-preset", "slow", "-crf", 17, "-pix_fmt", "yuv420p", "-r", FPS,
           "-c:a", "aac", "-b:a", "192k", "-ar", 48000, "-t", edl.TOTAL, "-movflags", "+faststart", FINAL)
    ffmpeg("-i", FINAL, "-vf", "fps=1,scale=384:216,tile=8x6", "-frames:v", 1, os.path.join(OUT, "sheet.png"))
    print("cut: %s (%.2f s, %d effects)" % (os.path.relpath(FINAL, REPO), duration(FINAL), len(hits)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

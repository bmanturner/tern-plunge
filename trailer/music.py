#!/usr/bin/env python3
"""Synthesizes the trailer's chiptune bed into `out/trailer/music.wav` (stdlib only; ours, MIT like the repo).

    python3 trailer/music.py

150 BPM in A minor, 4/4, one chord a bar (Am F C G), 29 bars = the trailer's 46.4 s: a triangle bass, a thin
square arpeggio, a square lead, and noise and sine drums. The arrangement follows the cut (`edl.py`): a
build over the launcher, the full groove under the gameplay, a thinner bar under "make", a stop on the save
(bar 19), a lift under the feature pages and one closing chord under the end card. 48 kHz 16-bit stereo,
peak at -3 dBFS.
"""

import array
import math
import os
import random
import struct
import sys
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import edl  # noqa: E402

OUT = os.path.join(REPO, "out", "trailer", "music.wav")
SR = 48000
STEP = 60.0 / edl.BPM / 4  # a 16th note: 0.1 s
BAR = 16 * STEP
BARS = round(edl.TOTAL / BAR)

NAMES = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
CHORDS = {"Am": ("A", "C", "E"), "F": ("F", "A", "C"), "C": ("C", "E", "G"), "G": ("G", "B", "D")}
MELODY = {"Am": [("A4", 2), ("C5", 2), ("E5", 4), ("D5", 2), ("C5", 2), ("A4", 4)],
          "F": [("A4", 2), ("C5", 2), ("F5", 4), ("E5", 2), ("C5", 2), ("A4", 4)],
          "C": [("G4", 2), ("C5", 2), ("E5", 4), ("G5", 2), ("E5", 2), ("C5", 4)],
          "G": [("G4", 2), ("B4", 2), ("D5", 4), ("B4", 2), ("D5", 2), ("G5", 4)]}
GAIN = {"lead": 0.22, "arp": 0.12, "bass": 0.30, "kick": 0.50, "snare": 0.25, "hat": 0.08}
PAN = {"arp": 0.3, "lead": -0.15}

left = array.array("d", bytes(8 * (round(edl.TOTAL * SR) + SR)))
right = array.array("d", bytes(8 * len(left)))
rng = random.Random(7)


def midi(name, octave=None):
    """'A4' or ('A', 4) → MIDI number (A4 = 69)."""
    if octave is None:
        name, octave = name[:-1], int(name[-1])
    return 12 * (octave + 1) + NAMES[name]


def freq(m):
    return 440.0 * 2 ** ((m - 69) / 12.0)


def chord_of(bar):
    if bar <= 24:
        return ("Am", "F", "C", "G")[(bar - 1) % 4]
    return {25: "Am", 26: "F", 27: "G", 28: "G"}.get(bar, "C")


def tones(chord, octave):
    """The chord's tones ascending from its root in `octave`."""
    root = midi(CHORDS[chord][0], octave)
    out = []
    for name in CHORDS[chord]:
        m = midi(name, octave)
        out.append(m + 12 if m < root else m)
    return out


def mix(voice, start, samples):
    pan = PAN.get(voice, 0.0)
    gl, gr = GAIN[voice] * min(1.0, 1.0 - pan), GAIN[voice] * min(1.0, 1.0 + pan)
    i0 = round(start * SR)
    for i, s in enumerate(samples):
        left[i0 + i] += s * gl
        right[i0 + i] += s * gr


def tone(voice, start, dur, m, wave_kind, duty=0.5, decay_to=0.3):
    """A note: 5 ms attack, exponential decay to `decay_to` over the note, 10 ms release."""
    f = freq(m)
    n, rel, att = round(dur * SR), round(0.010 * SR), round(0.005 * SR)
    k = math.log(decay_to) / max(1, n)
    out = []
    phase, dp = 0.0, f / SR
    for i in range(n + rel):
        if wave_kind == "tri":
            s = 4.0 * abs(phase - 0.5) - 1.0
        else:
            s = 1.0 if phase < duty else -1.0
        env = math.exp(k * min(i, n))
        if i < att:
            env *= i / att
        if i >= n:
            env *= 1.0 - (i - n) / rel
        out.append(s * env)
        phase += dp
        phase -= int(phase)
    mix(voice, start, out)


def kick(start):
    n = round(0.09 * SR)
    out, phase = [], 0.0
    for i in range(n):
        t = i / n
        phase += 2 * math.pi * (120.0 * (45.0 / 120.0) ** t) / SR
        out.append(math.sin(phase) * (1.0 - t) ** 1.5)
    mix("kick", start, out)


def snare(start):
    n = round(0.11 * SR)
    mix("snare", start, [rng.uniform(-1, 1) * math.exp(-5.0 * i / n) for i in range(n)])


def hat(start):
    n = round(0.025 * SR)
    prev, out = 0.0, []
    for i in range(n):
        x = rng.uniform(-1, 1)
        out.append((x - prev) * 0.5 * (1.0 - i / n))
        prev = x
    mix("hat", start, out)


def bar_parts(bar):
    """Which voices play in `bar`, and how: the arrangement."""
    full = {"bass", "arp", "lead", "kick", "snare", "hat"}
    if bar <= 2:
        return {"bass", "hat"}
    if bar <= 4:
        return {"bass", "hat", "arp"}
    if 13 <= bar <= 16:
        return {"arp", "bass-whole", "kick-one"}
    if bar in (17, 18):
        return {"arp", "bass-whole", "kick-one", "hat", "snare"}
    if bar in (25, 26):
        return full | {"snare-ands", "lead-run"}
    return full


def play_bar(bar):
    t0 = (bar - 1) * BAR
    chord = chord_of(bar)
    parts = bar_parts(bar)
    # Which 16ths sound at all: bar 19 stops after beat 1 (the save) and comes back with a snare fill on
    # beat 4; bar 28 rests on beat 4 before the end card.
    if bar == 19:
        live = set(range(4))
    elif bar == 28:
        live = set(range(12))
    else:
        live = set(range(16))
    root2 = midi(CHORDS[chord][0], 2)

    if "bass" in parts:
        for e in range(8):
            if 2 * e in live:
                m = root2 + (12 if e in (3, 7) else 0)
                tone("bass", t0 + 2 * e * STEP, 2 * STEP * 0.9, m, "tri", decay_to=0.6)
    if "bass-whole" in parts:
        tone("bass", t0, BAR * 0.95, root2, "tri", decay_to=0.4)
    if "arp" in parts:
        cyc = tones(chord, 4) + [midi(CHORDS[chord][0], 5)]
        for p in range(16):
            if p in live:
                tone("arp", t0 + p * STEP, STEP * 0.85, cyc[p % 4], "sq", duty=0.125, decay_to=0.5)
    if "lead-run" in parts:
        run = [m + 12 * o for o in (0, 1) for m in tones(chord, 4)] + [midi(CHORDS[chord][0], 6)]
        run += [run[1] + 24]
        for p in range(16):
            tone("lead", t0 + p * STEP, STEP * 0.9, run[p % 8], "sq", duty=0.25, decay_to=0.6)
    elif "lead" in parts:
        p = 0
        for note, length in MELODY[chord]:
            if p in live:
                n = min(length, max(q for q in live if q >= p) - p + 1)
                tone("lead", t0 + p * STEP, n * STEP * 0.95, midi(note), "sq", duty=0.25)
            p += length
    for p in range(16):
        t = t0 + p * STEP
        if p in live:
            if ("kick" in parts and p in (0, 8, 10)) or ("kick-one" in parts and p == 0):
                kick(t)
            if "snare" in parts and (p in (4, 12) or ("snare-ands" in parts and p % 4 == 2)):
                snare(t)
            if "hat" in parts and p % 2 == 0:
                hat(t)
        if (bar == 4 or bar == 19) and p >= 12:
            snare(t)


def closing_chord(bar):
    t0 = (bar - 1) * BAR
    for name in ("C4", "E4", "G4", "C5"):
        tone("lead", t0, BAR, midi(name), "sq", duty=0.25, decay_to=0.02)
        tone("arp", t0, BAR, midi(name), "sq", duty=0.125, decay_to=0.02)
    tone("bass", t0, BAR, midi("C2"), "tri", decay_to=0.02)


def main():
    for bar in range(1, BARS):
        play_bar(bar)
    closing_chord(BARS)
    n = round(edl.TOTAL * SR)
    peak = max(max(abs(v) for v in left[:n]), max(abs(v) for v in right[:n]))
    scale = 32767 * 10 ** (-3 / 20) / peak
    frames = bytearray()
    for i in range(n):
        frames += struct.pack("<hh", round(left[i] * scale), round(right[i] * scale))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with wave.open(OUT, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(bytes(frames))
    print("music: %d bars, %.1f s, %s" % (BARS, n / SR, os.path.relpath(OUT, REPO)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

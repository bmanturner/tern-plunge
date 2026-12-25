"""The trailer's edit: segments, captions and sounds on one 150 BPM grid (bar = 1.6 s). `cut.py`, `cards.py` and
`music.py` read it; change the cut here.

A segment shows `clip` (`<take>/<clip>`, filmed by `film.py`) from `inp` seconds in, on the timeline from
`start` to `end`. `frame`: `full` (the whole window scaled to 1920×1080), `right` (its right half),
`topleft` (its top-left quarter), `punch` (the game canvas or the launcher's screen at native pixels: both
are filmed at 3× their 320×180, 1920×1080 device pixels), `still` (a card in `out/trailer/`). `fit`
time-lapses the whole clip into the slot.
"""

BPM = 150
TOTAL = 46.4
# The takes are filmed in a light and a dark run; the trailer uses the dark one.
THEME = "-dark"

SEGMENTS = [
    {"clip": "open/open-a", "start": 0.0, "end": 2.4, "frame": "full"},
    {"clip": "open/open-b", "start": 2.4, "end": 6.4, "frame": "punch"},
    {"clip": "dungeon/dungeon", "start": 6.4, "end": 12.8, "frame": "punch"},
    {"clip": "platformer/platformer", "start": 12.8, "end": 19.2, "frame": "punch"},
    {"clip": "make/make", "start": 19.2, "end": 25.6, "frame": "punch"},
    {"clip": "edit/edit-a", "start": 25.6, "end": 29.6, "frame": "right"},
    {"clip": "edit/edit-b", "start": 29.6, "end": 32.0, "frame": "right"},
    {"clip": "agent/agent", "start": 32.0, "end": 35.2, "frame": "punch"},
    {"clip": "test/test", "start": 35.2, "end": 38.4, "frame": "topleft", "fit": True},
    {"clip": "gallery/g-lighting", "start": 38.4, "end": 39.2, "frame": "punch"},
    {"clip": "gallery/g-particles", "start": 39.2, "end": 40.0, "frame": "punch"},
    {"clip": "gallery/g-physics", "start": 40.0, "end": 40.8, "frame": "punch"},
    {"clip": "gallery/g-planes", "start": 40.8, "end": 41.6, "frame": "punch"},
    {"clip": "cards/end", "start": 41.6, "end": TOTAL, "frame": "still"},
]
for _s in SEGMENTS:
    _s.setdefault("inp", 0.0)
    _s.setdefault("fit", False)

# (text, the words shown in gold, start, end) in seconds.
CAPTIONS = [
    ("Pixel games that live in your terminal.", "your terminal", 0.3, 6.1),
    ("Play between builds.", "between builds", 8.2, 11.4),
    ("Press N. Pick a starter. Name it.", "N", 19.5, 25.3),
    ("Change a number. Save.", "Save", 25.9, 29.4),
    ("It keeps going from where it was.", "keeps going", 29.8, 31.8),
    ("Or hand it to your agent.", "your agent", 32.3, 35.0),
    ("plunge test plays it headless.", "plunge test", 35.5, 38.2),
    ("25 engine features.", "25", 38.6, 41.4),
]

# The games' own effects, played on the input marks the takes record (`@mark NAME`).
SFX = {"jump": "assets-src/kenney/digital-audio/Audio/phaseJump1.ogg",
       "swing": "assets-src/kenney/rpg-audio/Audio/knifeSlice.ogg"}
SFX_GAIN_DB = -9
FADE_OUT = 45.8

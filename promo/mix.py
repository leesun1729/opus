#!/usr/bin/env python3
"""Master original score + tactile foley cues and mux with promo/work/picture.mp4 -> dist/opus-launch.mp4."""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CINETIC_SCRIPTS = "/Users/leesun/.agents/skills/cinetic-studio/scripts"
sys.path.insert(0, CINETIC_SCRIPTS)
import stage as st

AUDIO = os.path.join(ROOT, "promo/work/audio")
PIC = os.path.join(ROOT, "promo/work/picture.mp4")
OUT = os.path.join(ROOT, "dist/opus-launch.mp4")
LOG = os.path.join(ROOT, "promo/work/cues.json")
os.makedirs(os.path.dirname(OUT), exist_ok=True)
for p in (OUT, LOG):
    if os.path.exists(p):
        os.remove(p)

bed = (os.path.join(AUDIO, "score_bed.wav"), 0.0)
FPS = 60

cues = [
    st.Cue(os.path.join(AUDIO, "fx_glass_open.wav"),  frame=2,    hit_ms=180, start=0.0, length=0.84, db=-7.0,  action="Open glass seam",   pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_whoosh_cut.wav"),  frame=192,  hit_ms=180, start=0.0, length=0.43, db=-8.0,  action="Enter macOS Home",  pan=-0.25),
    st.Cue(os.path.join(AUDIO, "fx_whoosh_cut.wav"),  frame=333,  hit_ms=180, start=0.0, length=0.43, db=-10.0, action="Slide to Playlist", pan=0.22),
    st.Cue(os.path.join(AUDIO, "fx_whoosh_cut.wav"),  frame=468,  hit_ms=180, start=0.0, length=0.43, db=-8.0,  action="Enter AMLL Lyrics", pan=-0.20),
    st.Cue(os.path.join(AUDIO, "fx_vinyl_drop.wav"),  frame=732,  hit_ms=25,  start=0.0, length=0.37, db=-5.5,  action="Vinyl needle drop", pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_whoosh_cut.wav"),  frame=972,  hit_ms=180, start=0.0, length=0.43, db=-7.5,  action="Device sweep",      pan=0.28),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1255, hit_ms=5,   start=0.0, length=0.08, db=-9.0,  action="Spec pill 1",       pan=-0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1271, hit_ms=5,   start=0.0, length=0.08, db=-9.0,  action="Spec pill 2",       pan=0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1286, hit_ms=5,   start=0.0, length=0.08, db=-9.0,  action="Spec pill 3",       pan=-0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1302, hit_ms=5,   start=0.0, length=0.08, db=-9.0,  action="Spec pill 4",       pan=0.35),
    st.Cue(os.path.join(AUDIO, "fx_mark_chime.wav"),  frame=1416, hit_ms=12,  start=0.0, length=1.60, db=-5.0,  action="Opus mark chime",   pan=0.0),
]

# Ducks: (frame, lead s, recovery s, dip dB)
ducks = [
    (2,    0.04, 0.35, -2.5),
    (732,  0.05, 0.32, -3.2),
    (1416, 0.06, 0.50, -2.2),
]

st.finish(
    PIC,
    OUT,
    26.0,
    FPS,
    bed=bed,
    cues=cues,
    ducks=ducks,
    fade=0.65,
    lufs=-14.5,
    log=LOG,
)
print(f"mastered -> {OUT} (cues logged to {LOG})")

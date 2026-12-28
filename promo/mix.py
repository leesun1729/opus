#!/usr/bin/env python3
"""Master 28.0s original 118 BPM score + ink/kinetic-type foley -> dist/opus-launch.mp4."""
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
    st.Cue(os.path.join(AUDIO, "fx_ink_swish.wav"),   frame=3,    hit_ms=180, start=0.0, length=0.70, db=-6.5, action="Ink stroke bloom",   pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_type_pop.wav"),    frame=26,   hit_ms=8,   start=0.0, length=0.13, db=-10.0, action="Jumping letters",   pan=-0.25),
    st.Cue(os.path.join(AUDIO, "fx_glass_open.wav"),  frame=83,   hit_ms=180, start=0.0, length=0.82, db=-7.5, action="OPUS aperture open", pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_ink_swish.wav"),   frame=192,  hit_ms=160, start=0.0, length=0.70, db=-6.0, action="Advancing ink matte",pan=-0.18),
    st.Cue(os.path.join(AUDIO, "fx_band_slice.wav"),  frame=480,  hit_ms=120, start=0.0, length=0.31, db=-6.5, action="Moving bands slice", pan=0.22),
    st.Cue(os.path.join(AUDIO, "fx_vinyl_drop.wav"),  frame=780,  hit_ms=25,  start=0.0, length=0.37, db=-5.0, action="Open-seam vinyl drop",pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_ink_swish.wav"),   frame=786,  hit_ms=180, start=0.0, length=0.68, db=-9.5, action="Ink droplet transfer",pan=-0.15),
    st.Cue(os.path.join(AUDIO, "fx_whoosh_cut.wav"),  frame=1056, hit_ms=180, start=0.0, length=0.43, db=-7.0, action="Coarse cut to mobile",pan=0.25),
    st.Cue(os.path.join(AUDIO, "fx_type_pop.wav"),    frame=1062, hit_ms=8,   start=0.0, length=0.13, db=-10.0, action="Mac pop",           pan=-0.35),
    st.Cue(os.path.join(AUDIO, "fx_type_pop.wav"),    frame=1076, hit_ms=8,   start=0.0, length=0.13, db=-10.0, action="iPhone pop",        pan=0.0),
    st.Cue(os.path.join(AUDIO, "fx_type_pop.wav"),    frame=1090, hit_ms=8,   start=0.0, length=0.13, db=-10.0, action="iPad pop",          pan=0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1354, hit_ms=5,   start=0.0, length=0.08, db=-9.0, action="Spec pill 1",        pan=-0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1366, hit_ms=5,   start=0.0, length=0.08, db=-9.0, action="Spec pill 2",        pan=0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1378, hit_ms=5,   start=0.0, length=0.08, db=-9.0, action="Spec pill 3",        pan=-0.35),
    st.Cue(os.path.join(AUDIO, "fx_pulse_click.wav"), frame=1390, hit_ms=5,   start=0.0, length=0.08, db=-9.0, action="Spec pill 4",        pan=0.35),
    st.Cue(os.path.join(AUDIO, "fx_mark_chime.wav"),  frame=1512, hit_ms=12,  start=0.0, length=1.60, db=-4.8, action="Opus mark chime",    pan=0.0),
]

ducks = [
    (3,    0.04, 0.30, -2.2),
    (780,  0.06, 0.34, -3.5),
    (1512, 0.06, 0.50, -2.2),
]

st.finish(
    PIC,
    OUT,
    28.0,
    FPS,
    bed=bed,
    cues=cues,
    ducks=ducks,
    fade=0.65,
    lufs=-14.5,
    log=LOG,
)
print(f"mastered -> {OUT} (cues logged to {LOG})")

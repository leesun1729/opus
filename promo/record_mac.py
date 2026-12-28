#!/usr/bin/env python3
"""Record LIVE 60fps screen footage & Retina stills from the user's real logged-in Opus macOS app."""
import os
import shutil
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "promo/work/shots")
CLIPS = os.path.join(ROOT, "promo/work/clips")
os.makedirs(OUT, exist_ok=True)
os.makedirs(CLIPS, exist_ok=True)

CAP_REQ = os.path.join(OUT, ".cap_req")
CAP_DONE = os.path.join(OUT, ".cap_done")
REC_REQ = os.path.join(OUT, ".rec_req")
REC_DONE = os.path.join(OUT, ".rec_done")
LOG = os.path.join(OUT, "mac_rec.log")

for p in (CAP_REQ, CAP_DONE, REC_REQ, REC_DONE, LOG):
    if os.path.exists(p):
        os.remove(p)

# Do NOT override AURA_DATA_DIR or AURA_PREFS_SUITE — uses the user's real logged-in account & synced playlists.
ONLY_AMLL = os.environ.get("AURA_PROMO_ONLY_AMLL") == "1"
open_cmd = [
    "open", "-n", "-W",
    "--stdout", LOG, "--stderr", LOG,
    "--env", "AURA_DEMO=promo_record",
    "--env", f"AURA_PROMO_OUT={OUT}",
    "--env", "AURA_WINDOW_SIZE=1360x860",
]
if ONLY_AMLL:
    open_cmd += ["--env", "AURA_PROMO_ONLY_AMLL=1"]
open_cmd.append(os.path.join(ROOT, "dist/Opus.app"))
proc = subprocess.Popen(open_cmd)

rec_proc = None
rec_name = None
deadline = time.time() + 180

while proc.poll() is None and time.time() < deadline:
    # Handle still screenshot request
    if os.path.exists(CAP_REQ):
        payload = open(CAP_REQ, "r", encoding="utf-8").read().strip()
        os.remove(CAP_REQ)
        if "|" in payload:
            fn, win_num, rect = payload.split("|", 2)
            dest = os.path.join(OUT, fn)
            r = subprocess.run(
                ["/usr/sbin/screencapture", "-x", "-o", "-l", win_num, dest],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            if r.returncode != 0 or not os.path.exists(dest) or os.path.getsize(dest) < 10000:
                subprocess.run(["/usr/sbin/screencapture", "-x", "-R", rect, dest])
            print(f"  snap {fn}: {os.path.getsize(dest)//1024 if os.path.exists(dest) else 0} KB", flush=True)
        open(CAP_DONE, "w", encoding="utf-8").write("ok")

    # Handle screen recording request (non-blocking so snaps inside the recording still run!)
    if os.path.exists(REC_REQ):
        payload = open(REC_REQ, "r", encoding="utf-8").read().strip()
        os.remove(REC_REQ)
        if "|" in payload:
            fn, dur_s, rect = payload.split("|", 2)
            dest = os.path.join(CLIPS, fn)
            if os.path.exists(dest):
                os.remove(dest)
            rec_name = fn
            rec_proc = subprocess.Popen(
                ["/usr/sbin/screencapture", "-x", "-v", "-V", dur_s, "-R", rect, dest],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            print(f"  rec start {fn} ({dur_s}s) rect={rect}", flush=True)

    # Check if active recording finished
    if rec_proc is not None and rec_proc.poll() is not None:
        dest = os.path.join(CLIPS, rec_name)
        sz = os.path.getsize(dest) // 1024 if os.path.exists(dest) else 0
        print(f"  rec done  {rec_name}: {sz} KB rc={rec_proc.returncode}", flush=True)
        rec_proc = None
        rec_name = None
        open(REC_DONE, "w", encoding="utf-8").write("ok")

    time.sleep(0.08)

if rec_proc is not None and rec_proc.poll() is None:
    rec_proc.wait(timeout=15)
    open(REC_DONE, "w", encoding="utf-8").write("ok")

print("--- mac_rec.log ---")
if os.path.exists(LOG):
    print(open(LOG, "r", encoding="utf-8", errors="replace").read())

# Normalize each recorded .mov to clean CFR 60fps 1360x860 SDR H.264 MP4
pairs = [("raw_mac_amll_live.mov", "mac_amll_live.mp4")] if ONLY_AMLL else [
    ("raw_mac_home_ambient.mov", "mac_home_ambient.mp4"),
    ("raw_mac_amll_live.mov", "mac_amll_live.mp4"),
    ("raw_mac_vinyl_ripples.mov", "mac_vinyl_ripples.mp4"),
]
for raw_name, clean_name in pairs:
    src = os.path.join(CLIPS, raw_name)
    dst = os.path.join(CLIPS, clean_name)
    if not os.path.exists(src) or os.path.getsize(src) < 10000:
        print(f"  WARNING: missing/empty {raw_name}")
        continue
    subprocess.run([
        "ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-i", src,
        "-vf", "fps=60,scale=1360:860:flags=lanczos,format=yuv420p",
        "-c:v", "libx264", "-crf", "14", "-preset", "fast", "-pix_fmt", "yuv420p", "-an",
        dst,
    ], check=True)
    print(f"  normalized {clean_name}: {os.path.getsize(dst)//1024} KB")

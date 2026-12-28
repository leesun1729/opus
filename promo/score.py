#!/usr/bin/env python3
"""Original 118 BPM cinematic-electronic score & tactile foley generator for Opus launch film.

Produces:
  promo/work/audio/score_bed.wav     (26.0 s, 48 kHz, 16-bit stereo PCM)
  promo/work/audio/fx_glass_open.wav
  promo/work/audio/fx_whoosh_cut.wav
  promo/work/audio/fx_vinyl_drop.wav
  promo/work/audio/fx_pulse_click.wav
  promo/work/audio/fx_mark_chime.wav
"""
import math
import os
import wave
import numpy as np

SR = 48000
DUR = 28.0
N = int(SR * DUR)
BPM = 118.0
BEAT = 60.0 / BPM  # ~0.50847 s
BAR = BEAT * 4.0

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "work", "audio")
os.makedirs(OUT_DIR, exist_ok=True)


def write_wav(path: str, stereo: np.ndarray):
    stereo = np.clip(stereo, -0.99, 0.99)
    pcm = (stereo * 32767.0).astype(np.int16)
    with wave.open(path, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        wf.writeframes(pcm.tobytes())


def hz(midi: float) -> float:
    return 440.0 * (2.0 ** ((midi - 69.0) / 12.0))


def onepole_lp(x: np.ndarray, cutoff_hz: float) -> np.ndarray:
    rc = 1.0 / (2.0 * math.pi * max(20.0, cutoff_hz))
    dt = 1.0 / SR
    a = dt / (rc + dt)
    y = np.empty_like(x)
    prev = 0.0
    for i in range(len(x)):
        prev += a * (x[i] - prev)
        y[i] = prev
    return y


def smooth_lp_fast(x: np.ndarray, cutoff_hz: float) -> np.ndarray:
    # FFT-based zero-phase smooth lowpass (much faster than Python loop for 1.25M samples)
    n = len(x)
    freqs = np.fft.rfftfreq(n, d=1.0 / SR)
    h = 1.0 / np.sqrt(1.0 + (freqs / max(20.0, cutoff_hz)) ** 4)
    return np.fft.irfft(np.fft.rfft(x) * h, n=n)


def smooth_hp_fast(x: np.ndarray, cutoff_hz: float) -> np.ndarray:
    n = len(x)
    freqs = np.fft.rfftfreq(n, d=1.0 / SR)
    h = 1.0 / np.sqrt(1.0 + (max(20.0, cutoff_hz) / np.maximum(freqs, 1.0)) ** 4)
    return np.fft.irfft(np.fft.rfft(x) * h, n=n)


def stereo_reverb_ir(tail_s: float = 1.9, seed: int = 7):
    rng = np.random.default_rng(seed)
    n = int(SR * tail_s)
    t = np.arange(n) / SR
    env = np.exp(-t / 0.52) * (1.0 - np.exp(-t / 0.015))
    l = smooth_lp_fast(rng.standard_normal(n) * env, 4800.0)
    r = smooth_lp_fast(rng.standard_normal(n) * env, 4600.0)
    # Remove very low mud from reverb tail
    l = smooth_hp_fast(l, 180.0)
    r = smooth_hp_fast(r, 180.0)
    norm = max(np.max(np.abs(l)), np.max(np.abs(r)), 1e-6)
    return l / norm, r / norm


def convolve_stereo(sig_l: np.ndarray, sig_r: np.ndarray, ir_l: np.ndarray, ir_r: np.ndarray, wet: float):
    n = len(sig_l)
    m = 1 << int(math.ceil(math.log2(n + len(ir_l))))
    fl = np.fft.rfft(sig_l, n=m)
    fr = np.fft.rfft(sig_r, n=m)
    wl = np.fft.irfft(fl * np.fft.rfft(ir_l, n=m), n=m)[:n]
    wr = np.fft.irfft(fr * np.fft.rfft(ir_r, n=m), n=m)[:n]
    # Normalize wet convolution gently
    scale = 0.012 * wet
    return sig_l + wl * scale, sig_r + wr * scale


def add_note_pad(buf_l, buf_r, start_s, dur_s, midis, gain, detune_c=5.5, pan_spread=0.45):
    i0 = max(0, int(start_s * SR))
    i1 = min(N, int((start_s + dur_s) * SR))
    if i1 <= i0:
        return
    t = np.arange(i1 - i0) / SR
    att = np.minimum(1.0, t / 0.14) ** 1.5
    rel = np.minimum(1.0, (dur_s - t) / 0.35)
    env = np.clip(att * np.clip(rel, 0.0, 1.0), 0.0, 1.0)
    acc_l = np.zeros_like(t)
    acc_r = np.zeros_like(t)
    n_voices = max(1, len(midis))
    for k, m in enumerate(midis):
        f = hz(m)
        f1 = f * (2.0 ** (-detune_c / 1200.0))
        f2 = f * (2.0 ** (+detune_c / 1200.0))
        # Rich warm tone: fundamental + subtle 2nd & 3rd harmonics
        w1 = np.sin(2 * math.pi * f1 * t) + 0.28 * np.sin(4 * math.pi * f1 * t) + 0.08 * np.sin(6 * math.pi * f1 * t)
        w2 = np.sin(2 * math.pi * f2 * t) + 0.28 * np.sin(4 * math.pi * f2 * t) + 0.08 * np.sin(6 * math.pi * f2 * t)
        pan = -pan_spread + (2.0 * pan_spread) * (k / max(1, n_voices - 1))
        gl = math.sqrt(0.5 * (1.0 - pan))
        gr = math.sqrt(0.5 * (1.0 + pan))
        acc_l += (w1 * 0.65 + w2 * 0.35) * gl
        acc_r += (w2 * 0.65 + w1 * 0.35) * gr
    scale = (gain / n_voices) * env
    buf_l[i0:i1] += acc_l * scale
    buf_r[i0:i1] += acc_r * scale


def add_pluck(buf_l, buf_r, start_s, dur_s, midi, gain, pan=0.0):
    i0 = max(0, int(start_s * SR))
    i1 = min(N, int((start_s + dur_s) * SR))
    if i1 <= i0:
        return
    t = np.arange(i1 - i0) / SR
    f = hz(midi)
    env = np.exp(-t / (dur_s * 0.32)) * (1.0 - np.exp(-t / 0.006))
    body = (
        np.sin(2 * math.pi * f * t)
        + 0.36 * np.sin(4 * math.pi * f * t) * np.exp(-t / 0.18)
        + 0.12 * np.sin(6 * math.pi * f * t) * np.exp(-t / 0.09)
    )
    gl = math.sqrt(0.5 * (1.0 - pan))
    gr = math.sqrt(0.5 * (1.0 + pan))
    buf_l[i0:i1] += body * env * gain * gl
    buf_r[i0:i1] += body * env * gain * gr


def add_kick(buf_l, buf_r, start_s, gain=0.65):
    dur_s = 0.34
    i0 = max(0, int(start_s * SR))
    i1 = min(N, int((start_s + dur_s) * SR))
    if i1 <= i0:
        return
    t = np.arange(i1 - i0) / SR
    freq = 44.0 + 130.0 * np.exp(-t / 0.032)
    phase = 2 * math.pi * np.cumsum(freq) / SR
    env = np.exp(-t / 0.115) * (1.0 - np.exp(-t / 0.0025))
    click = np.exp(-t / 0.004) * np.sin(2 * math.pi * 1850.0 * t) * 0.12
    hit = (np.tanh(np.sin(phase) * 1.4) * env + click) * gain
    buf_l[i0:i1] += hit
    buf_r[i0:i1] += hit


def add_hat(buf_l, buf_r, start_s, gain=0.09, decay_s=0.042, pan=0.15, rng=None):
    dur_s = decay_s * 5.0
    i0 = max(0, int(start_s * SR))
    i1 = min(N, int((start_s + dur_s) * SR))
    if i1 <= i0:
        return
    n = i1 - i0
    t = np.arange(n) / SR
    noise = rng.standard_normal(n)
    env = np.exp(-t / decay_s) * (1.0 - np.exp(-t / 0.0015))
    # Bright crisp tick
    h = np.diff(noise, prepend=0.0)
    h = h * env * gain
    buf_l[i0:i1] += h * math.sqrt(0.5 * (1.0 - pan))
    buf_r[i0:i1] += h * math.sqrt(0.5 * (1.0 + pan))


def add_clap(buf_l, buf_r, start_s, gain=0.18, rng=None):
    dur_s = 0.22
    i0 = max(0, int(start_s * SR))
    i1 = min(N, int((start_s + dur_s) * SR))
    if i1 <= i0:
        return
    n = i1 - i0
    t = np.arange(n) / SR
    burst = (
        np.exp(-t / 0.008)
        + 0.7 * np.exp(-np.maximum(0, t - 0.011) / 0.008) * (t >= 0.011)
        + 0.9 * np.exp(-np.maximum(0, t - 0.022) / 0.048) * (t >= 0.022)
    )
    noise_l = smooth_hp_fast(smooth_lp_fast(rng.standard_normal(n), 4200.0), 950.0)
    noise_r = smooth_hp_fast(smooth_lp_fast(rng.standard_normal(n), 4100.0), 980.0)
    buf_l[i0:i1] += noise_l * burst * gain
    buf_r[i0:i1] += noise_r * burst * gain


def build_score():
    rng = np.random.default_rng(2026)
    pad_l = np.zeros(N)
    pad_r = np.zeros(N)
    arp_l = np.zeros(N)
    arp_r = np.zeros(N)
    bass_l = np.zeros(N)
    bass_r = np.zeros(N)
    drum_l = np.zeros(N)
    drum_r = np.zeros(N)

    # Chord progression: Fm9 -> Dbmaj9 -> Abmaj7 -> Eb6/9 (1 bar each = ~2.034s)
    chords = [
        ([53, 56, 60, 63, 67], 41, [60, 63, 67, 72]),  # Fm9
        ([49, 53, 56, 60, 63], 37, [60, 63, 65, 68]),  # Dbmaj9
        ([56, 60, 63, 67, 72], 44, [60, 63, 67, 75]),  # Abmaj7
        ([51, 55, 58, 60, 65], 39, [58, 60, 65, 70]),  # Eb6/9
    ]

    num_bars = int(math.ceil(25.2 / BAR))
    for bar_i in range(num_bars):
        t0 = bar_i * BAR
        if t0 >= 25.0:
            break
        notes, bass_midi, arp_notes = chords[bar_i % len(chords)]

        # Energy arc matching the 7 visual beats (with dramatic half-bar rest at 12.6-13.0s)
        if t0 < 3.0:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.22, 0.11, False, False, False
        elif t0 < 8.0:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.30, 0.14, True, True, True
        elif t0 < 12.6:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.32, 0.17, True, True, True
        elif t0 < 17.6:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.35, 0.16, True, True, True
        elif t0 < 22.4:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.36, 0.18, True, True, True
        else:
            pad_gain, arp_gain, kick_on, clap_on, hat_on = 0.29, 0.14, True, False, True

        chord_dur = min(BAR * 1.04, 25.2 - t0)
        add_note_pad(pad_l, pad_r, t0, chord_dur, notes, pad_gain)

        # Warm pulsing sub bass on beats
        for b in range(4):
            tb = t0 + b * BEAT
            if tb >= 24.8:
                break
            bass_dur = BEAT * (0.95 if b == 0 else 0.72)
            bg = 0.28 if t0 < 3.0 else 0.42
            add_note_pad(bass_l, bass_r, tb, bass_dur, [bass_midi], bg, detune_c=1.2, pan_spread=0.0)

        # Delicate eighth-note arpeggio shimmer
        step = BEAT * 0.5
        for s in range(8):
            ts = t0 + s * step
            if ts >= 25.0:
                break
            m = arp_notes[(s + (bar_i % 2)) % len(arp_notes)] + (12 if s in (5, 7) else 0)
            pan = -0.5 + 1.0 * (s / 7.0)
            add_pluck(arp_l, arp_r, ts, 0.42, m, arp_gain * (0.78 + 0.22 * (s % 2 == 0)), pan=pan)

        # Kick / clap / hi-hat groove
        if t0 < 3.0:
            for b in (0, 2):
                add_kick(drum_l, drum_r, t0 + b * BEAT, gain=0.40)
        if kick_on:
            for b in range(4):
                tk = t0 + b * BEAT
                if tk < 24.8:
                    add_kick(drum_l, drum_r, tk, gain=0.62 if b in (0, 2) else 0.56)
        if clap_on:
            for b in (1, 3):
                tc = t0 + b * BEAT
                if tc < 24.7:
                    add_clap(drum_l, drum_r, tc, gain=0.14, rng=rng)
        if hat_on:
            for s in range(8):
                th = t0 + s * (BEAT * 0.5)
                if th < 24.8:
                    is_off = (s % 2 == 1)
                    add_hat(
                        drum_l,
                        drum_r,
                        th,
                        gain=0.075 if is_off else 0.042,
                        decay_s=0.048 if is_off else 0.025,
                        pan=0.22 if is_off else -0.18,
                        rng=rng,
                    )

    # Half-bar musical drop/rest at 12.55-13.00s right before the Ink Particle Transfer & Vinyl beat hit
    drop_i0, drop_i1 = int(12.55 * SR), int(12.98 * SR)
    ramp_dn = np.linspace(1.0, 0.14, int(0.14 * SR))
    drop_env = np.full(drop_i1 - drop_i0, 0.14)
    drop_env[:len(ramp_dn)] = ramp_dn
    for buf in (pad_l, pad_r, arp_l, arp_r, bass_l, bass_r, drum_l, drum_r):
        buf[drop_i0:drop_i1] *= drop_env

    # Final resolving Abmaj9 chord & airy bell tail at 25.20 s (fades smoothly to silence by 27.94 s)
    t_end = 25.20
    add_note_pad(pad_l, pad_r, t_end, 2.50, [44, 56, 60, 63, 67, 70], 0.34, detune_c=4.0, pan_spread=0.55)
    add_pluck(arp_l, arp_r, t_end, 2.20, 75, 0.22, pan=-0.2)
    add_pluck(arp_l, arp_r, t_end + 0.07, 2.15, 79, 0.18, pan=0.2)
    add_kick(drum_l, drum_r, t_end, gain=0.54)

    # Gentle sidechain ducking on pad & bass aligned to kick grid
    sc = np.ones(N)
    t_all = np.arange(N) / SR
    for bi in range(int(25.2 / BEAT) + 1):
        tk = bi * BEAT
        if tk > 25.0:
            break
        i0 = int(tk * SR)
        i1 = min(N, int((tk + 0.28) * SR))
        dt = np.arange(i1 - i0) / SR
        depth = 0.22 if tk < 3.0 else 0.44
        curve = 1.0 - depth * np.exp(-dt / 0.095)
        sc[i0:i1] = np.minimum(sc[i0:i1], curve)

    pad_l = smooth_lp_fast(pad_l, 2900.0) * sc
    pad_r = smooth_lp_fast(pad_r, 2900.0) * sc
    bass_l = smooth_lp_fast(bass_l, 210.0) * (0.65 + 0.35 * sc)
    bass_r = smooth_lp_fast(bass_r, 210.0) * (0.65 + 0.35 * sc)

    ir_l, ir_r = stereo_reverb_ir(1.85)
    pad_l, pad_r = convolve_stereo(pad_l, pad_r, ir_l, ir_r, wet=0.9)
    arp_l, arp_r = convolve_stereo(arp_l, arp_r, ir_l, ir_r, wet=1.1)

    mix_l = pad_l + arp_l + bass_l + drum_l
    mix_r = pad_r + arp_r + bass_r + drum_r

    # Clean head fade-in and tail fade-out to true silence by 27.94 s
    fade_in = np.minimum(1.0, t_all / 0.06)
    fade_out = np.clip((27.94 - t_all) / 0.58, 0.0, 1.0) ** 1.6
    mix_l *= fade_in * fade_out
    mix_r *= fade_in * fade_out

    # Normalize peak to -1.8 dBFS for comfortable mastering headroom in stage.py
    peak = max(float(np.max(np.abs(mix_l))), float(np.max(np.abs(mix_r))), 1e-6)
    gain = 0.81 / peak
    stereo = np.stack([mix_l * gain, mix_r * gain], axis=-1)
    out = os.path.join(OUT_DIR, "score_bed.wav")
    write_wav(out, stereo)
    print(f"wrote {out} ({DUR:.1f}s, {SR}Hz, peak={peak*gain:.3f})")


def build_foley():
    rng = np.random.default_rng(99)

    # 1) fx_glass_open.wav — shimmering resonant sweep
    d = 0.85
    n = int(SR * d)
    t = np.arange(n) / SR
    f = 420.0 + 1850.0 * (t / d) ** 1.4
    ph = 2 * math.pi * np.cumsum(f) / SR
    env = np.sin(math.pi * np.clip(t / d, 0, 1)) ** 1.4 * np.exp(-t / 0.42)
    air = smooth_hp_fast(smooth_lp_fast(rng.standard_normal(n), 5500.0), 1200.0) * 0.14
    l = (np.sin(ph) * 0.35 + np.sin(ph * 1.501) * 0.20 + air) * env
    r = (np.sin(ph * 1.003) * 0.35 + np.sin(ph * 1.498) * 0.20 + np.roll(air, 60)) * env
    write_wav(os.path.join(OUT_DIR, "fx_glass_open.wav"), np.stack([l * 0.72, r * 0.72], axis=-1))

    # 2) fx_whoosh_cut.wav — crisp stereo air sweep
    d = 0.44
    n = int(SR * d)
    t = np.arange(n) / SR
    env = np.sin(math.pi * np.clip(t / d, 0, 1)) ** 2.2
    raw = rng.standard_normal(n)
    body = smooth_hp_fast(smooth_lp_fast(raw, 2800.0), 260.0)
    pan = np.linspace(-0.75, 0.75, n)
    l = body * env * np.sqrt(0.5 * (1.0 - pan)) * 1.1
    r = body * env * np.sqrt(0.5 * (1.0 + pan)) * 1.1
    write_wav(os.path.join(OUT_DIR, "fx_whoosh_cut.wav"), np.stack([l * 0.75, r * 0.75], axis=-1))

    # 3) fx_vinyl_drop.wav — tactile needle touch + warm damped thud
    d = 0.38
    n = int(SR * d)
    t = np.arange(n) / SR
    thud = np.sin(2 * math.pi * (58.0 + 95.0 * np.exp(-t / 0.028)) * t) * np.exp(-t / 0.085)
    crackle = smooth_hp_fast(rng.standard_normal(n), 2400.0) * np.exp(-t / 0.012) * 0.18
    sig = (thud * 0.7 + crackle) * (1.0 - np.exp(-t / 0.002))
    write_wav(os.path.join(OUT_DIR, "fx_vinyl_drop.wav"), np.stack([sig, sig], axis=-1))

    # 4) fx_pulse_click.wav — delicate UI tick
    d = 0.09
    n = int(SR * d)
    t = np.arange(n) / SR
    sig = (np.sin(2 * math.pi * 1480.0 * t) * 0.5 + np.sin(2 * math.pi * 2960.0 * t) * 0.25) * np.exp(-t / 0.014)
    write_wav(os.path.join(OUT_DIR, "fx_pulse_click.wav"), np.stack([sig * 0.65, sig * 0.65], axis=-1))

    # 5) fx_mark_chime.wav — clean glassy harmonic resolve for final Opus lockup
    d = 1.65
    n = int(SR * d)
    t = np.arange(n) / SR
    n1 = np.sin(2 * math.pi * hz(80) * t) * np.exp(-t / 0.72)  # Ab5
    n2 = np.sin(2 * math.pi * hz(84) * np.maximum(0, t - 0.06)) * np.exp(-np.maximum(0, t - 0.06) / 0.85) * (t >= 0.06)  # C6
    n3 = np.sin(2 * math.pi * hz(87) * np.maximum(0, t - 0.12)) * np.exp(-np.maximum(0, t - 0.12) / 0.92) * (t >= 0.12)  # Eb6
    att = 1.0 - np.exp(-t / 0.006)
    l = (n1 * 0.45 + n2 * 0.32 + n3 * 0.24) * att
    r = (n1 * 0.42 + n2 * 0.36 + n3 * 0.26) * att
    write_wav(os.path.join(OUT_DIR, "fx_mark_chime.wav"), np.stack([l * 0.75, r * 0.75], axis=-1))

    # 6) fx_ink_swish.wav — wet brush/ink bloom sweep
    d = 0.72
    n = int(SR * d)
    t = np.arange(n) / SR
    env = np.sin(math.pi * np.clip(t / d, 0, 1)) ** 1.7
    grain = smooth_hp_fast(smooth_lp_fast(rng.standard_normal(n), 3400.0), 380.0)
    tone = np.sin(2 * math.pi * (240.0 + 480.0 * (t / d)) * t) * 0.14
    pan = np.linspace(-0.6, 0.6, n)
    l = (grain * 0.95 + tone) * env * np.sqrt(0.5 * (1.0 - pan))
    r = (np.roll(grain, 28) * 0.95 + tone) * env * np.sqrt(0.5 * (1.0 + pan))
    write_wav(os.path.join(OUT_DIR, "fx_ink_swish.wav"), np.stack([l * 0.78, r * 0.78], axis=-1))

    # 7) fx_type_pop.wav — tactile soft pop for jumping letters
    d = 0.14
    n = int(SR * d)
    t = np.arange(n) / SR
    f = 320.0 + 520.0 * np.exp(-t / 0.018)
    ph = 2 * math.pi * np.cumsum(f) / SR
    sig = np.sin(ph) * np.exp(-t / 0.028) * (1.0 - np.exp(-t / 0.002))
    write_wav(os.path.join(OUT_DIR, "fx_type_pop.wav"), np.stack([sig * 0.68, sig * 0.68], axis=-1))

    # 8) fx_band_slice.wav — crisp air slice for moving bands
    d = 0.32
    n = int(SR * d)
    t = np.arange(n) / SR
    env = np.sin(math.pi * np.clip(t / d, 0, 1)) ** 2.4
    raw = smooth_hp_fast(smooth_lp_fast(rng.standard_normal(n), 5200.0), 820.0)
    pan = np.linspace(0.7, -0.7, n)
    l = raw * env * np.sqrt(0.5 * (1.0 - pan))
    r = raw * env * np.sqrt(0.5 * (1.0 + pan))
    write_wav(os.path.join(OUT_DIR, "fx_band_slice.wav"), np.stack([l * 0.72, r * 0.72], axis=-1))
    print("wrote 8 foley WAVs")


if __name__ == "__main__":
    build_score()
    build_foley()

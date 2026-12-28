#!/usr/bin/env python3
"""Cinetic Studio 3.1.0 launch film renderer for Opus (1920x1080 @ 60fps, 28.0s = 1680 frames).

Combines:
- REAL 60fps live screen recordings from the user's logged-in Opus account (macOS & iPhone 18 Pro)
- Real-account portrait iPad Pro 13" still
- Cinetic 3.1.0 VFX & kinetic typography:
    * kt.InkFlow (stroke blooms into letters)
    * graphic.expose (8-sample shutter motion-blur jumping letters)
    * Footage-through-type (live 60fps vinyl & beat ripples inside giant "OPUS" letterforms)
    * fx.Front + fx.spill (advancing organic ink matte with luminous optical rim)
    * fx.bands (horizontal motion-blurred band slices)
    * Audio-driven per-glyph wave typography (from rhythm.pressure)
    * fx.Transfer (4,200 swirling ink droplets transferring phrase to phrase)
    * fx.split (open-a-seam transition)
    * fx.coarse_cut (18-frame pixel-grid resolution cut)
    * fx.wake / fx.ink_points / fx.deposit (wet ink trails & rising mist grains)
"""
import math
import os
import subprocess
import sys
import time

import cv2
import numpy as np
import skia as sk

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CINETIC = "/Users/leesun/.agents/skills/cinetic-studio/scripts"
sys.path.insert(0, CINETIC)

import fx
import graphic as g
import kinetic as kt
import rhythm

W, H = 1920, 1080
FPS = 60
DUR = 28.0
TOTAL_FRAMES = int(DUR * FPS)  # 1680
BPM = 118.0
BEAT_SEC = 60.0 / BPM

FONT_PATH = "/System/Library/Fonts/SFNS.ttf"
CLIPS_DIR = os.path.join(ROOT, "promo/work/clips")
SHOTS_DIR = os.path.join(ROOT, "promo/work/shots")
ICON_PATH = os.path.join(ROOT, "opusMusic/Resources/OpusIcon.png")
AUDIO_BED = os.path.join(ROOT, "promo/work/audio/score_bed.wav")
OUT_PIC = os.path.join(ROOT, "promo/work/picture.mp4")

os.makedirs(os.path.dirname(OUT_PIC), exist_ok=True)


# MARK: - Easing & Math

def clamp(x, a=0.0, b=1.0):
    return min(b, max(a, float(x)))


def mix(a, b, t):
    return a + (b - a) * t


def prog(t, t0, t1):
    return clamp((t - t0) / max(1e-6, t1 - t0))


def ease_out_cubic(x):
    u = 1.0 - clamp(x)
    return 1.0 - u * u * u


def ease_in_out_cubic(x):
    u = clamp(x)
    return 4.0 * u * u * u if u < 0.5 else 1.0 - ((-2.0 * u + 2.0) ** 3) / 2.0


def ease_out_quint(x):
    u = 1.0 - clamp(x)
    return 1.0 - u ** 5


def ease_out_back(x, s=1.25):
    u = clamp(x) - 1.0
    return 1.0 + u * u * ((s + 1.0) * u + s)


def beat_pulse(t, decay=5.8):
    ph = (t / BEAT_SEC) % 1.0
    return math.exp(-ph * decay)


# MARK: - Variable SFNS Typeface & Native Skia Glyph Layout (Zero HarfBuzz Overlap)

def make_font(size: float, weight: int = 600) -> sk.Font:
    tf_base = sk.Typeface.MakeFromFile(FONT_PATH)
    wght_tag = int.from_bytes(b"wght", "big")
    args = sk.FontArguments()
    coords = sk.FontArguments.VariationPosition.Coordinates(
        [sk.FontArguments.VariationPosition.Coordinate(wght_tag, float(weight))]
    )
    args.setVariationDesignPosition(sk.FontArguments.VariationPosition(coords))
    tf = tf_base.makeClone(args) or tf_base
    f = sk.Font(tf, float(size))
    f.setSubpixel(True)
    f.setEdging(sk.Font.Edging.kAntiAlias)
    return f


def layout_glyphs(font: sk.Font, text: str, cx: float, cy: float, tracking: float = 0.0):
    """Return list of (glyph_path_at_origin, base_x, base_y, char) and total width."""
    glyphs = font.textToGlyphs(text)
    pos = font.getPos(glyphs)
    # Measure raw advance width
    widths = font.getWidths(glyphs)
    xs = []
    cur = 0.0
    for i, (g_id, p, w) in enumerate(zip(glyphs, pos, widths)):
        xs.append(cur)
        cur += w + tracking
    total_w = max(0.0, cur - (tracking if glyphs else 0.0))
    metrics = font.getMetrics()
    baseline_y = cy - (metrics.fAscent + metrics.fDescent) * 0.5
    x0 = cx - total_w * 0.5
    items = []
    for i, (g_id, ch) in enumerate(zip(glyphs, text)):
        gp = font.getPath(g_id)
        if gp is None:
            gp = sk.Path()
        items.append((gp, x0 + xs[i], baseline_y, ch))
    return items, total_w, baseline_y


def union_path(items, dx_fn=None, dy_fn=None):
    out = sk.Path()
    for i, (gp, bx, by, ch) in enumerate(items):
        p = sk.Path(gp)
        ox = bx + (dx_fn(i) if dx_fn else 0.0)
        oy = by + (dy_fn(i) if dy_fn else 0.0)
        p.offset(ox, oy)
        out.addPath(p)
    return out


def render_path_alpha(path: sk.Path, w: int, h: int, ox: float = 0.0, oy: float = 0.0) -> np.ndarray:
    """Rasterize an sk.Path into float32 alpha mask [0,1] of shape (h, w)."""
    surf = sk.Surface(w, h)
    c = surf.getCanvas()
    c.clear(0x00000000)
    c.translate(-ox, -oy)
    c.drawPath(path, sk.Paint(AntiAlias=True, Color=0xFFFFFFFF))
    arr = surf.makeImageSnapshot().toarray()  # (h, w, 4) BGRA/RGBA
    return (arr[:, :, 3].astype(np.float32)) / 255.0


# MARK: - Preloaded Live Video Clip Streamer (RAM-cached small frames or sequential cv2)

class VideoClip:
    def __init__(self, path: str, target_w=None, target_h=None):
        cap = cv2.VideoCapture(path)
        if not cap.isOpened():
            raise FileNotFoundError(f"Cannot open clip: {path}")
        self.frames = []
        while True:
            ok, bgr = cap.read()
            if not ok:
                break
            rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
            if target_w and target_h and (rgb.shape[1] != target_w or rgb.shape[0] != target_h):
                rgb = cv2.resize(rgb, (target_w, target_h), interpolation=cv2.INTER_AREA)
            self.frames.append(rgb)
        cap.release()
        self.fps = 60.0
        self.count = len(self.frames)
        print(f"loaded clip {os.path.basename(path)}: {self.count} frames ({self.frames[0].shape[1]}x{self.frames[0].shape[0]})", flush=True)

    def at(self, sec: float) -> np.ndarray:
        idx = int(max(0, min(self.count - 1, round(sec * self.fps))))
        return self.frames[idx]


# MARK: - Studio Drawing Helpers (numpy RGB <-> Skia Canvas)

def make_aura_bg(blobs):
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    xx /= float(W)
    yy /= float(H)
    rgb = np.zeros((H, W, 3), dtype=np.float32)
    rgb[:, :, 0] = 0.032
    rgb[:, :, 1] = 0.032
    rgb[:, :, 2] = 0.048
    for cx, cy, r, col, gain in blobs:
        d2 = ((xx - cx) ** 2 + ((yy - cy) * (H / W)) ** 2) / max(1e-4, r * r)
        w = np.exp(-d2 * 2.2) * gain
        rgb[:, :, 0] += col[0] * w
        rgb[:, :, 1] += col[1] * w
        rgb[:, :, 2] += col[2] * w
    return np.clip(rgb * 255.0, 0, 255).astype(np.uint8)


def numpy_to_skia(rgb: np.ndarray) -> sk.Image:
    h, w, _ = rgb.shape
    rgba = np.empty((h, w, 4), dtype=np.uint8)
    rgba[:, :, :3] = rgb
    rgba[:, :, 3] = 255
    return sk.Image.fromarray(rgba, colorType=sk.ColorType.kRGBA_8888_ColorType)


def draw_rounded_window(canvas: sk.Canvas, rgb: np.ndarray, cx: float, cy: float, width: float, radius: float = 22.0, alpha: float = 1.0, shadow_a: float = 0.58):
    if alpha <= 0.004:
        return
    ih, iw, _ = rgb.shape
    h = width * (ih / max(1.0, iw))
    rect = sk.Rect.MakeXYWH(cx - width * 0.5, cy - h * 0.5, width, h)
    rrect = sk.RRect.MakeRectXY(rect, radius, radius)

    canvas.save()
    if alpha < 0.999:
        canvas.saveLayerAlpha(None, int(round(clamp(alpha) * 255)))
    # Drop shadow
    sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(int(shadow_a * 255), 0, 0, 0))
    sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 28.0))
    sh_rect = sk.Rect.MakeXYWH(rect.left(), rect.top() + 18, rect.width(), rect.height())
    canvas.drawRRect(sk.RRect.MakeRectXY(sh_rect, radius, radius), sh)

    # Clipped image
    img = numpy_to_skia(rgb)
    canvas.save()
    canvas.clipRRect(rrect, doAntiAlias=True)
    canvas.drawImageRect(img, rect, sk.SamplingOptions(sk.FilterMode.kLinear, sk.MipmapMode.kLinear))
    canvas.restore()

    # Crisp glass rim
    rim = sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=1.6, Color=sk.ColorSetARGB(68, 255, 255, 255))
    canvas.drawRRect(rrect, rim)

    if alpha < 0.999:
        canvas.restore()
    canvas.restore()


def draw_phone_frame(canvas: sk.Canvas, rgb: np.ndarray, cx: float, cy: float, screen_w: float, angle_deg: float = 0.0, alpha: float = 1.0):
    if alpha <= 0.004:
        return
    ih, iw, _ = rgb.shape
    screen_h = screen_w * (ih / max(1.0, iw))
    bezel = max(7.0, screen_w * 0.032)
    outer_w = screen_w + bezel * 2
    outer_h = screen_h + bezel * 2
    outer_r = outer_w * 0.148
    inner_r = outer_r - bezel * 0.82

    canvas.save()
    if alpha < 0.999:
        canvas.saveLayerAlpha(None, int(round(clamp(alpha) * 255)))
    canvas.translate(cx, cy)
    canvas.rotate(angle_deg)

    outer = sk.Rect.MakeXYWH(-outer_w * 0.5, -outer_h * 0.5, outer_w, outer_h)
    inner = sk.Rect.MakeXYWH(-screen_w * 0.5, -screen_h * 0.5, screen_w, screen_h)

    sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(155, 0, 0, 0))
    sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 26.0))
    canvas.drawRRect(sk.RRect.MakeRectXY(outer.makeOffset(0, 18), outer_r, outer_r), sh)

    body = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(255, 24, 25, 30))
    canvas.drawRRect(sk.RRect.MakeRectXY(outer, outer_r, outer_r), body)
    rim = sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=2.0, Color=sk.ColorSetARGB(110, 215, 224, 240))
    canvas.drawRRect(sk.RRect.MakeRectXY(outer, outer_r, outer_r), rim)

    img = numpy_to_skia(rgb)
    canvas.save()
    canvas.clipRRect(sk.RRect.MakeRectXY(inner, inner_r, inner_r), doAntiAlias=True)
    canvas.drawImageRect(img, inner, sk.SamplingOptions(sk.FilterMode.kLinear, sk.MipmapMode.kLinear))
    canvas.restore()

    if alpha < 0.999:
        canvas.restore()
    canvas.restore()


def draw_ipad_frame(canvas: sk.Canvas, rgb: np.ndarray, cx: float, cy: float, screen_h: float, angle_deg: float = 0.0, alpha: float = 1.0):
    if alpha <= 0.004:
        return
    ih, iw, _ = rgb.shape
    screen_w = screen_h * (iw / max(1.0, ih))
    bezel = max(11.0, min(screen_w, screen_h) * 0.028)
    outer_w = screen_w + bezel * 2
    outer_h = screen_h + bezel * 2
    outer_r = min(screen_w, screen_h) * 0.048
    inner_r = outer_r - bezel * 0.55

    canvas.save()
    if alpha < 0.999:
        canvas.saveLayerAlpha(None, int(round(clamp(alpha) * 255)))
    canvas.translate(cx, cy)
    canvas.rotate(angle_deg)

    outer = sk.Rect.MakeXYWH(-outer_w * 0.5, -outer_h * 0.5, outer_w, outer_h)
    inner = sk.Rect.MakeXYWH(-screen_w * 0.5, -screen_h * 0.5, screen_w, screen_h)

    sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(155, 0, 0, 0))
    sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 30.0))
    canvas.drawRRect(sk.RRect.MakeRectXY(outer.makeOffset(0, 20), outer_r, outer_r), sh)

    canvas.drawRRect(sk.RRect.MakeRectXY(outer, outer_r, outer_r), sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(255, 26, 27, 34)))
    canvas.drawRRect(sk.RRect.MakeRectXY(outer, outer_r, outer_r), sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=2.0, Color=sk.ColorSetARGB(96, 215, 224, 240)))

    img = numpy_to_skia(rgb)
    canvas.save()
    canvas.clipRRect(sk.RRect.MakeRectXY(inner, inner_r, inner_r), doAntiAlias=True)
    canvas.drawImageRect(img, inner, sk.SamplingOptions(sk.FilterMode.kLinear, sk.MipmapMode.kLinear))
    canvas.restore()

    if alpha < 0.999:
        canvas.restore()
    canvas.restore()


def draw_spec_pill(canvas: sk.Canvas, title: str, sub: str, cx: float, cy: float, w: float, h: float, accent_rgb, alpha: float, dy: float = 0.0, f_title=None, f_sub=None):
    if alpha <= 0.004:
        return
    rect = sk.Rect.MakeXYWH(cx - w * 0.5, cy - h * 0.5 + dy, w, h)
    rrect = sk.RRect.MakeRectXY(rect, 28, 28)
    canvas.save()
    if alpha < 0.999:
        canvas.saveLayerAlpha(None, int(round(clamp(alpha) * 255)))
    sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(120, 0, 0, 0))
    sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 18.0))
    canvas.drawRRect(sk.RRect.MakeRectXY(rect.makeOffset(0, 10), 28, 28), sh)

    canvas.drawRRect(rrect, sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(220, 26, 28, 36)))
    canvas.drawRRect(rrect, sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=1.5, Color=sk.ColorSetARGB(46, 255, 255, 255)))
    canvas.drawCircle(rect.left() + 38, rect.centerY(), 6.5, sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(255, *accent_rgb)))

    canvas.drawString(title, rect.left() + 64, rect.centerY() - 2, f_title, sk.Paint(AntiAlias=True, Color=0xFFFFFFFF))
    canvas.drawString(sub, rect.left() + 64, rect.centerY() + 28, f_sub, sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(168, 255, 255, 255)))

    if alpha < 0.999:
        canvas.restore()
    canvas.restore()


# MARK: - Main Render Pipeline

def main():
    t0 = time.time()
    print("Loading assets & live 60fps clips...", flush=True)

    # Pre-baked studio gradient plates
    bg_obsidian = make_aura_bg([(0.24, 0.30, 0.50, (0.98, 0.24, 0.38), 0.24), (0.78, 0.72, 0.52, (0.20, 0.42, 0.98), 0.22)])
    bg_cool = make_aura_bg([(0.20, 0.65, 0.52, (0.14, 0.44, 0.98), 0.25), (0.80, 0.32, 0.48, (0.98, 0.26, 0.42), 0.20)])
    bg_warm = make_aura_bg([(0.30, 0.48, 0.52, (0.98, 0.42, 0.16), 0.26), (0.74, 0.56, 0.48, (0.30, 0.78, 0.62), 0.22)])
    bg_jade = make_aura_bg([(0.28, 0.44, 0.52, (0.28, 0.78, 0.62), 0.26), (0.76, 0.62, 0.50, (0.98, 0.34, 0.44), 0.18)])

    # Load live 60fps recordings (user's real account!)
    clip_home = VideoClip(os.path.join(CLIPS_DIR, "mac_home_ambient.mp4"), 1360, 860)
    clip_amll = VideoClip(os.path.join(CLIPS_DIR, "mac_amll_live.mp4"), 1360, 860)
    clip_vinyl = VideoClip(os.path.join(CLIPS_DIR, "mac_vinyl_ripples.mp4"), 1360, 860)
    clip_ios = VideoClip(os.path.join(CLIPS_DIR, "ios_live.mp4"), 600, 1304)

    # Load portrait iPad Pro 13" still & official OpusIcon.png
    ipad_rgb = cv2.cvtColor(cv2.imread(os.path.join(SHOTS_DIR, "ipad_home.png")), cv2.COLOR_BGR2RGB)
    icon_img = sk.Image.open(ICON_PATH)

    # Audio-reactive load curve for Beat 3 wave typography (from actual 118 BPM score!)
    score_pcm = rhythm.decode(AUDIO_BED, rate=48000, stereo=True)
    audio_load = rhythm.pressure(score_pcm, (90, 2600), window_ms=25, start=0.0)

    # Fonts
    f_huge = make_font(310, 800)
    f_hero = make_font(86, 650)
    f_head = make_font(56, 620)
    f_wordmark = make_font(86, 720)
    f_sub = make_font(26, 420)
    f_pill_t = make_font(29, 640)
    f_pill_s = make_font(20, 420)

    # Pre-layout key phrases
    g_opus_huge, _, _ = layout_glyphs(f_huge, "OPUS", 960, 520, tracking=14.0)
    path_opus_huge = union_path(g_opus_huge)

    g_b1_sub, _, _ = layout_glyphs(f_head, "Feel every beat.", 960, 745, tracking=-0.8)
    g_b2_head, _, _ = layout_glyphs(f_head, "Liquid Glass. Live.", 960, 96, tracking=-0.8)
    g_b3_head, _, _ = layout_glyphs(f_head, "Every word, alive.", 960, 96, tracking=-0.8)
    g_b4_head, _, _ = layout_glyphs(f_head, "Spin the groove.", 960, 96, tracking=-0.8)
    g_b5_words = [
        layout_glyphs(f_head, "Mac.", 690, 96, -0.8)[0],
        layout_glyphs(f_head, "iPhone.", 940, 96, -0.8)[0],
        layout_glyphs(f_head, "iPad.", 1190, 96, -0.8)[0],
    ]
    g_b6_head, _, _ = layout_glyphs(f_hero, "Native SwiftUI + Rust", 960, 215, tracking=-1.5)

    # Precompute InkFlow for Beat 1 ("Opus" bloom from luminous horizontal stroke)
    crop_b1 = (580, 390, 760, 220)  # (x, y, w, h)
    g_b1_word, _, _ = layout_glyphs(make_font(128, 720), "Opus", 960, 500, tracking=-2.0)
    path_b1_word = union_path(g_b1_word)
    alpha_b1_word = render_path_alpha(path_b1_word, crop_b1[2], crop_b1[3], crop_b1[0], crop_b1[1])
    stroke_b1 = np.zeros_like(alpha_b1_word)
    stroke_b1[106:116, 110:650] = 1.0
    inkflow_b1 = kt.InkFlow(stroke_b1, alpha_b1_word, guide=111.0)
    # Wet ink wake & mist grains for Beat 1
    rng_b1 = np.random.default_rng(2026)
    wake_b1 = np.maximum(fx.wake(alpha_b1_word, 6 + 64 * (rng_b1.random(crop_b1[3]) ** 2.4), direction=1) - alpha_b1_word, 0.0)
    pts_b1 = fx.ink_points(alpha_b1_word, 2600, seed=11)
    drift_b1 = rng_b1.uniform([-28, -55], [28, 12], pts_b1.shape)

    # Precompute fx.Transfer for Beat 3 -> Beat 4 headline ("Every word, alive." -> "Spin the groove.")
    tcrop = (460, 36, 1000, 128)
    alpha_b3_h = render_path_alpha(union_path(g_b3_head), tcrop[2], tcrop[3], tcrop[0], tcrop[1])
    alpha_b4_h = render_path_alpha(union_path(g_b4_head), tcrop[2], tcrop[3], tcrop[0], tcrop[1])
    transfer_34 = fx.Transfer(alpha_b3_h, alpha_b4_h, count=4200, bend=(18, -32), spread=9, stagger=0.28, seed=7)

    # Precompute advancing organic ink matte for Beat 1 -> Beat 2
    sel_b2 = np.zeros((270, 480), dtype=np.float32)
    cv2.circle(sel_b2, (240, 135), 42, 1.0, -1)
    front_b2 = fx.Front.from_mask(sel_b2, cell=11, jitter=0.075, seed=17)

    # Precompute ink mist particles for Beat 6 ("Native SwiftUI + Rust")
    b6_crop = (400, 120, 1120, 160)
    alpha_b6 = render_path_alpha(union_path(g_b6_head), b6_crop[2], b6_crop[3], b6_crop[0], b6_crop[1])
    rng_b6 = np.random.default_rng(77)
    pts_b6 = fx.ink_points(alpha_b6, 3200, seed=21)
    drift_b6 = rng_b6.uniform([-20, -68], [20, -8], pts_b6.shape)

    # Precompute fx.Transfer for Beat 6 -> Beat 7 (spec headline dissolves straight into "Opus" wordmark!)
    g_b7_word, _, _ = layout_glyphs(f_wordmark, "Opus", 960, 622, tracking=-2.0)
    path_b7_word = union_path(g_b7_word)
    conv_crop = (400, 120, 1120, 600)
    alpha_conv_a = render_path_alpha(union_path(g_b6_head), conv_crop[2], conv_crop[3], conv_crop[0], conv_crop[1])
    alpha_conv_b = render_path_alpha(path_b7_word, conv_crop[2], conv_crop[3], conv_crop[0], conv_crop[1])
    transfer_67 = fx.Transfer(alpha_conv_a, alpha_conv_b, count=4600, bend=(-24, 28), spread=10, stagger=0.25, seed=13)

    # Precompute Beat 2 end frame (for clean Beat 2 -> Beat 3 fx.bands slice)
    def render_b2_canvas(t_local: float) -> np.ndarray:
        s = sk.Surface(W, H)
        c = s.getCanvas()
        c.drawImage(numpy_to_skia(bg_cool), 0, 0)
        p_in = ease_out_quint(prog(t_local, 0.0, 0.65))
        draw_rounded_window(c, clip_home.at(min(6.4, t_local + 0.5)), 960, 566 + mix(28, 0, p_in), mix(1230, 1300, ease_out_cubic(prog(t_local, 0.0, 4.8))), radius=22, alpha=1.0)
        p_txt = union_path(g_b2_head)
        c.drawPath(p_txt, sk.Paint(AntiAlias=True, Color=0xFFFFFFFF))
        return s.makeImageSnapshot().toarray()[:, :, :3].copy()

    def render_b3_base(t_local: float) -> np.ndarray:
        s = sk.Surface(W, H)
        c = s.getCanvas()
        c.drawImage(numpy_to_skia(bg_jade), 0, 0)
        p_in = ease_out_quint(prog(t_local, 0.0, 0.65))
        draw_rounded_window(c, clip_amll.at(min(6.8, t_local + 0.6)), 960, 566 + mix(24, 0, p_in), mix(1235, 1310, ease_out_cubic(prog(t_local, 0.0, 5.0))), radius=22, alpha=1.0)
        return s.makeImageSnapshot().toarray()[:, :, :3].copy()

    # Start FFmpeg pipe (exact Rec.709 limited-range H.264 flags)
    ff_bin = "/opt/homebrew/bin/ffmpeg" if os.path.exists("/opt/homebrew/bin/ffmpeg") else "/usr/local/bin/ffmpeg"
    ff = subprocess.Popen([
        ff_bin, "-y", "-hide_banner", "-loglevel", "error",
        "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
        "-vf", "scale=in_range=full:out_color_matrix=bt709:out_range=tv,format=yuv420p,setsar=1,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709",
        "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv",
        "-c:v", "libx264", "-crf", "16", "-preset", "medium", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
        OUT_PIC,
    ], stdin=subprocess.PIPE)

    # Cache Beat 2 / Beat 3 boundary plates for fx.bands
    plate_b2_end = None
    plate_b3_end = None
    plate_b4_end = None
    plate_b5_start = None
    white_paint = sk.Paint(AntiAlias=True, Color=0xFFFFFFFF)

    def paint_mask_overlay(base_rgb: np.ndarray, mask: np.ndarray, color_rgb, ox: int, oy: int, gain: float = 1.0):
        mh, mw = mask.shape
        a = np.clip(mask * gain, 0.0, 1.0)[..., None]
        roi = base_rgb[oy:oy + mh, ox:ox + mw].astype(np.float32)
        col = np.array(color_rgb, dtype=np.float32)[None, None, :]
        base_rgb[oy:oy + mh, ox:ox + mw] = np.clip(roi * (1.0 - a) + col * a, 0, 255).astype(np.uint8)

    for i in range(TOTAL_FRAMES):
        t = i / float(FPS)
        pulse = beat_pulse(t, decay=6.0)

        # ---- BEAT 1: 0.00 - 3.20 s (frames 0..191) — Ink Stroke Bloom + Footage-Through-Type + Jumping Letters ----
        if i < 192:
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_obsidian), 0, 0)

            # First 1.45s: InkFlow stroke splits into "Opus" with wet ink drift; then zooms into giant OPUS footage aperture!
            if t < 1.38:
                frame_rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()
                p_ink = ease_in_out_cubic(prog(t, 0.05, 0.88))
                m_ink = inkflow_b1.at(p_ink, stagger=0.32)
                # Subtle wet crimson wake during motion
                wake_g = 0.35 * math.sin(p_ink * math.pi)
                if wake_g > 0.01:
                    paint_mask_overlay(frame_rgb, wake_b1, (250, 56, 98), crop_b1[0], crop_b1[1], gain=wake_g)
                paint_mask_overlay(frame_rgb, m_ink, (255, 255, 255), crop_b1[0], crop_b1[1], gain=1.0)
                # Rising luminous ink droplets shedding from the bloom
                p_pt = prog(t, 0.25, 1.32)
                if 0.0 < p_pt < 1.0:
                    grains = fx.deposit(pts_b1 + p_pt * drift_b1, (crop_b1[3], crop_b1[2]), weight=3.2 * p_pt * (1.0 - p_pt))
                    paint_mask_overlay(frame_rgb, 1.0 - np.exp(-grains), (255, 120, 152), crop_b1[0], crop_b1[1], gain=0.85)
                # Fade-in subtle Opus icon above at 0.35s
                s2 = sk.Surface(W, H)
                c2 = s2.getCanvas()
                c2.drawImage(numpy_to_skia(frame_rgb), 0, 0)
                # Jumping subtitle "Feel every beat." with 8-sample shutter blur!
                def sub_path(fr):
                    tt = fr / float(FPS)
                    out = sk.Path()
                    for idx, (gp, bx, by, ch) in enumerate(g_b1_sub):
                        age = tt - (0.38 + idx * 0.022)
                        u = clamp(age / 0.44)
                        jump = -115.0 * (4.0 * u * (1.0 - u)) ** 1.7 if 0.0 < u < 1.0 else 0.0
                        if age >= 0:
                            pp = sk.Path(gp)
                            pp.offset(bx, by + jump)
                            out.addPath(pp)
                    return out
                g.expose(c2, sub_path, float(i), sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(220, 255, 255, 255)), samples=8, shutter=0.38)
                rgb = s2.makeImageSnapshot().toarray()[:, :, :3].copy()
            else:
                # Footage-Through-Type! Live 60fps spinning vinyl & beat ripples playing INSIDE giant "OPUS" letterforms!
                p_open = ease_in_out_cubic(prog(t, 1.38, 3.20))
                scale_t = mix(0.92, 1.18, ease_out_cubic(prog(t, 1.38, 2.75)))
                live_vin = clip_vinyl.at(min(6.4, (t - 1.38) * 1.1 + 1.4))
                vin_img = numpy_to_skia(live_vin)
                c.save()
                c.translate(960, 505)
                c.scale(scale_t, scale_t)
                c.translate(-960, -505)
                c.clipPath(path_opus_huge, doAntiAlias=True)
                c.drawImageRect(vin_img, sk.Rect.MakeXYWH(0, 0, W, H), sk.SamplingOptions(sk.FilterMode.kLinear))
                c.restore()
                # Subtle bright outline rim around OPUS letterforms
                rim_p = sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=2.5, Color=sk.ColorSetARGB(int(mix(190, 80, p_open)), 255, 255, 255))
                c.save()
                c.translate(960, 505)
                c.scale(scale_t, scale_t)
                c.translate(-960, -505)
                c.drawPath(path_opus_huge, rim_p)
                c.restore()
                # Jumping subtitle below
                def sub_path2(fr):
                    tt = fr / float(FPS)
                    out = sk.Path()
                    for idx, (gp, bx, by, ch) in enumerate(g_b1_sub):
                        age = tt - (1.42 + idx * 0.018)
                        u = clamp(age / 0.36)
                        jump = -72.0 * (4.0 * u * (1.0 - u)) ** 1.8 if 0.0 < u < 1.0 else 0.0
                        pp = sk.Path(gp)
                        pp.offset(bx, by + jump)
                        out.addPath(pp)
                    return out
                g.expose(c, sub_path2, float(i), white_paint, samples=6, shutter=0.34)
                rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            if i == 191:
                plate_b1_end = rgb.copy()

        # ---- BEAT 2: 3.20 - 8.00 s (frames 192..479) — Advancing Ink Matte -> Live 60fps macOS Home/Dark/Playlist ----
        elif i < 480:
            t_l = (i - 192) / float(FPS)
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_cool), 0, 0)
            p_in = ease_out_quint(prog(t_l, 0.0, 0.60))
            draw_rounded_window(
                c,
                clip_home.at(min(6.4, t_l * 1.25 + 0.15)),
                960, 566 + mix(24, 0, p_in),
                mix(1225, 1305, ease_out_cubic(prog(t_l, 0.0, 4.8))),
                radius=22,
            )
            # Jumping headline "Liquid Glass. Live."
            def b2_path(fr):
                tl = (fr - 192) / float(FPS)
                out = sk.Path()
                for idx, (gp, bx, by, ch) in enumerate(g_b2_head):
                    age = tl - (0.06 + idx * 0.018)
                    u = clamp(age / 0.40)
                    dy = -68.0 * (4.0 * u * (1.0 - u)) ** 1.7 if 0.0 < u < 1.0 else mix(-26, 0, ease_out_quint(clamp(age / 0.25)))
                    if age >= -0.02:
                        pp = sk.Path(gp)
                        pp.offset(bx, by + dy)
                        out.addPath(pp)
                return out
            g.expose(c, b2_path, float(i), white_paint, samples=8, shutter=0.36)
            dest_rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # Advancing organic ink matte with luminous crimson rim for first 34 frames!
            if i < 192 + 34:
                p_m = ease_in_out_cubic((i - 192) / 33.0)
                cov_s, rim_s = front_b2.at(p_m, softness=0.04, width=0.065)
                cov = cv2.resize(cov_s, (W, H), interpolation=cv2.INTER_LINEAR)
                rim = cv2.resize(rim_s, (W, H), interpolation=cv2.INTER_LINEAR)
                rgb = fx.matte(plate_b1_end, dest_rgb, cov)
                rgb = fx.spill(rgb, rim, (250, 48, 92), radius=34, gain=0.85)
            else:
                rgb = dest_rgb
            if i == 479:
                plate_b2_end = rgb.copy()

        # ---- BEAT 3: 8.00 - 13.00 s (frames 480..779) — Moving Bands -> Live 60fps AMLL Lyrics Spotlight + Wave Type ----
        elif i < 780:
            t_l = (i - 480) / float(FPS)
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_jade), 0, 0)

            # Frame 8.00-9.35s: full macOS window for album+lyrics context
            # Frame 9.35-10.35s (right at 10s!): magnify & pan into the right-hand AMLL word-by-word lyrics!
            # Frame 12.30-13.00s: gently ease back to center for Beat 4's fx.split transition
            p_in = ease_out_quint(prog(t_l, 0.0, 0.55))
            p_zoom_in = ease_in_out_cubic(prog(t_l, 1.25, 2.20))
            p_zoom_out = ease_in_out_cubic(prog(t_l, 4.25, 5.00))
            z_amt = p_zoom_in * (1.0 - p_zoom_out)

            frame_rgb_live = clip_amll.at(min(7.8, t_l * 1.05 + 0.45))
            # Outer clipped rounded studio viewport (keeps headline at y=96 completely unobstructed!)
            vp_w = mix(1235, 1360, z_amt)
            vp_h = vp_w * (860.0 / 1360.0)
            vp_h = min(820.0, vp_h)
            vp_cy = 566 + mix(20, 0, p_in)
            vp_rect = sk.Rect.MakeXYWH(960 - vp_w * 0.5, vp_cy - vp_h * 0.5, vp_w, vp_h)
            vp_rrect = sk.RRect.MakeRectXY(vp_rect, 22, 22)

            # Drop shadow behind studio viewport
            sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(150, 0, 0, 0))
            sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 28.0))
            c.drawRRect(sk.RRect.MakeRectXY(vp_rect.makeOffset(0, 18), 22, 22), sh)

            # Inside viewport: magnify from full width (vp_w) to 1780px and pan slightly left to center AMLL lyrics!
            inner_w = mix(vp_w, 1780.0, z_amt)
            inner_h = inner_w * (860.0 / 1360.0)
            inner_cx = mix(960.0, 690.0, z_amt)
            inner_rect = sk.Rect.MakeXYWH(inner_cx - inner_w * 0.5, vp_cy - inner_h * 0.5, inner_w, inner_h)

            c.save()
            c.clipRRect(vp_rrect, doAntiAlias=True)
            c.drawImageRect(
                numpy_to_skia(frame_rgb_live),
                inner_rect,
                sk.SamplingOptions(sk.FilterMode.kLinear, sk.MipmapMode.kLinear),
            )
            c.restore()
            # Crisp glass rim
            c.drawRRect(vp_rrect, sk.Paint(AntiAlias=True, Style=sk.Paint.kStroke_Style, StrokeWidth=1.6, Color=sk.ColorSetARGB(68, 255, 255, 255)))

            # Audio-driven wave typography ("Every word, alive.") riding the real 118 BPM score!
            env_a = float(audio_load.at(t))
            wave_amp = mix(18.0 + 18.0 * env_a, 0.0, ease_in_out_cubic(prog(t_l, 2.2, 4.1)))
            if i < 780 - 24:
                out_p = sk.Path()
                for idx, (gp, bx, by, ch) in enumerate(g_b3_head):
                    wy = math.sin(t_l * 6.5 - idx * 0.48) * wave_amp
                    pp = sk.Path(gp)
                    pp.offset(bx, by + wy)
                    out_p.addPath(pp)
                c.drawPath(out_p, white_paint)
            dest_rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # Horizontal motion-blurred band slice transition on entry (first 26 frames)
            if i < 480 + 26:
                p_b = (i - 480) / 25.0
                rgb = fx.bands(plate_b2_end, dest_rgb, p_b, cuts=[260, 480, 720, 910], order=[0.4, 0.0, 0.55, 0.2, 0.75], lag=0.38, blur=26, direction=-1)
            else:
                rgb = dest_rgb
            if i == 779:
                plate_b3_end = rgb.copy()

        # ---- BEAT 4: 13.00 - 17.60 s (frames 780..1055) — Open-a-Seam + Ink Transfer -> Live 60fps Vinyl & Ripples ----
        elif i < 1056:
            t_l = (i - 780) / float(FPS)
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_warm), 0, 0)
            scale_bump = 1.0 + 0.011 * pulse
            draw_rounded_window(
                c,
                clip_vinyl.at(min(6.4, t_l * 1.15 + 0.55)),
                960, 566,
                mix(1225, 1300, ease_out_cubic(prog(t_l, 0.0, 4.6))) * scale_bump,
                radius=22,
            )
            dest_rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # Open-a-seam split from live lyrics into live vinyl ripples (first 24 frames)
            if i < 780 + 24:
                p_s = (i - 780) / 23.0
                rgb = fx.split(plate_b3_end, dest_rgb, p_s, axis="x", pivot=0.5, bend=0.22, roll=0.45)
            else:
                rgb = dest_rgb

            # Ink Particle Transfer headline: "Every word, alive." -> 4,200 droplets -> "Spin the groove."
            p_tr = prog(t_l, 0.0, 0.75)
            if p_tr < 1.0:
                m_tr = transfer_34.at(p_tr, sigma=1.35)
                paint_mask_overlay(rgb, m_tr, (255, 255, 255), tcrop[0], tcrop[1], gain=1.0)
            else:
                paint_mask_overlay(rgb, alpha_b4_h, (255, 255, 255), tcrop[0], tcrop[1], gain=1.0)

            if i == 1055:
                plate_b4_end = rgb.copy()

        # ---- BEAT 5: 17.60 - 22.40 s (frames 1056..1343) — Coarse Cut -> Live 60fps iPhone 18 Pro + iPad Pro 13" ----
        elif i < 1344:
            t_l = (i - 1056) / float(FPS)
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_obsidian), 0, 0)

            p_in = ease_out_quint(prog(t_l, 0.0, 0.70))
            drift = ease_in_out_cubic(prog(t_l, 0.0, 4.8))

            # Portrait iPad Pro 13" (real account!) right side — ZERO clipping
            ipad_x = mix(1480, 1290, p_in) - 18.0 * drift
            draw_ipad_frame(c, ipad_rgb, ipad_x, 588, screen_h=700, angle_deg=1.4, alpha=1.0)

            # LIVE 60fps iPhone 18 Pro recording (crisp borderless original-aspect Now Playing with live progress!)
            ios_x = mix(420, 650, p_in) + 22.0 * drift
            ios_frame = clip_ios.at(min(10.6, 7.2 + t_l * 0.68))
            draw_phone_frame(c, ios_frame, ios_x, 582 + mix(42, 0, ease_out_back(prog(t_l, 0.0, 0.75), 0.9)), screen_w=322, angle_deg=-1.8, alpha=1.0)

            # Jumping word cascade: "Mac." · "iPhone." · "iPad."
            def b5_path(fr):
                tl = (fr - 1056) / float(FPS)
                out = sk.Path()
                for wi, wg in enumerate(g_b5_words):
                    age = tl - (0.05 + wi * 0.24)
                    if age < 0:
                        continue
                    u = clamp(age / 0.42)
                    jump = -86.0 * (4.0 * u * (1.0 - u)) ** 1.75 if 0.0 < u < 1.0 else 0.0
                    for gp, bx, by, ch in wg:
                        pp = sk.Path(gp)
                        pp.offset(bx, by + jump)
                        out.addPath(pp)
                return out
            g.expose(c, b5_path, float(i), white_paint, samples=8, shutter=0.38)
            dest_rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # 18-frame Resolution Cut (fx.coarse_cut)
            if i < 1056 + 18:
                p_c = (i - 1056) / 17.0
                rgb = fx.coarse_cut(plate_b4_end, dest_rgb, p_c, cell=48, origin=(960, 540), peak=7.0 / 17.0)
            else:
                rgb = dest_rgb

        # ---- BEAT 6: 22.40 - 25.20 s (frames 1344..1511) — Jumping Letters + Rising Ink Mist + Spec Pills ----
        elif i < 1512:
            t_l = (i - 1344) / float(FPS)
            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_cool), 0, 0)

            # Jumping "Native SwiftUI + Rust" with 8-sample shutter blur
            def b6_path(fr):
                tl = (fr - 1344) / float(FPS)
                out = sk.Path()
                for idx, (gp, bx, by, ch) in enumerate(g_b6_head):
                    age = tl - (idx * 0.015)
                    u = clamp(age / 0.42)
                    dy = -96.0 * (4.0 * u * (1.0 - u)) ** 1.7 if 0.0 < u < 1.0 else 0.0
                    if age >= 0:
                        pp = sk.Path(gp)
                        pp.offset(bx, by + dy)
                        out.addPath(pp)
                return out
            g.expose(c, b6_path, float(i), white_paint, samples=8, shutter=0.38)

            # Subtitle
            sub_a = int(clamp(prog(t_l, 0.25, 0.65)) * 175)
            c.drawString("Zero Electron  ·  C FFI Static Core  ·  Apple Silicon Ready", 960 - f_sub.measureText("Zero Electron  ·  C FFI Static Core  ·  Apple Silicon Ready") * 0.5, 290, f_sub, sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(sub_a, 255, 255, 255)))

            # 4 staggered crisp glass spec pills
            specs = [
                ("4 MB Native",     "macOS DMG · Zero Electron",      640, 505, (255, 118, 66),  0.14),
                ("AMLL 60 fps",     "Word-by-word spring lyrics",    1280, 505, (250, 62, 108),  0.34),
                ("Hi-Res Lossless", "Multi-source quality priority",  640, 675, (72, 168, 255),  0.54),
                ("Cloud Sync",      "NetEase & Kugou playlists",     1280, 675, (176, 98, 255),  0.74),
            ]
            for tt, ss, cx, cy, col, ts in specs:
                p = ease_out_quint(prog(t_l, ts, ts + 0.48))
                draw_spec_pill(c, tt, ss, cx, cy, 570, 124, col, p, dy=mix(30, 0, p), f_title=f_pill_t, f_sub=f_pill_s)

            rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # Rising luminous ink mist shedding from "Native SwiftUI + Rust"
            p_m = prog(t_l, 0.20, 1.85)
            if 0.0 < p_m < 1.0:
                grains = fx.deposit(pts_b6 + p_m * drift_b6, (b6_crop[3], b6_crop[2]), weight=2.8 * p_m * (1.0 - p_m))
                paint_mask_overlay(rgb, 1.0 - np.exp(-grains), (120, 198, 255), b6_crop[0], b6_crop[1], gain=0.72)

        # ---- BEAT 7: 25.20 - 28.00 s (frames 1512..1679) — Ink Convergence -> Locked Brand Signature + 1.60 s Hold ----
        else:
            t_l = (i - 1512) / float(FPS)
            p_lock = ease_out_quint(prog(t_l, 0.0, 1.18))  # 100% locked & stationary from 26.38s to 28.00s (1.62s hold!)

            surf = sk.Surface(W, H)
            c = surf.getCanvas()
            c.drawImage(numpy_to_skia(bg_obsidian), 0, 0)

            # Icon fades in cleanly as droplets settle into the "Opus" wordmark below
            p_icon = ease_out_quint(prog(t_l, 0.38, 1.25))
            icon_sz = 186.0 * mix(0.86, 1.0, p_icon)
            icon_rect = sk.Rect.MakeXYWH(960 - icon_sz * 0.5, 456 - icon_sz * 0.5, icon_sz, icon_sz)
            c.save()
            if p_icon < 0.999:
                c.saveLayerAlpha(None, int(round(clamp(p_icon) * 255)))
            sh = sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(115, 250, 56, 98))
            sh.setMaskFilter(sk.MaskFilter.MakeBlur(sk.kNormal_BlurStyle, 28.0))
            c.drawRRect(sk.RRect.MakeRectXY(icon_rect.makeOffset(0, 12), icon_sz * 0.225, icon_sz * 0.225), sh)
            c.save()
            c.clipRRect(sk.RRect.MakeRectXY(icon_rect, icon_sz * 0.225, icon_sz * 0.225), doAntiAlias=True)
            c.drawImageRect(icon_img, icon_rect, sk.SamplingOptions(sk.FilterMode.kLinear, sk.MipmapMode.kLinear))
            c.restore()
            if p_icon < 0.999:
                c.restore()
            c.restore()

            # Tagline
            tag = "v0.7.0  ·  macOS  ·  iOS  ·  iPadOS  ·  MIT License"
            tag_a = int(round(ease_out_cubic(prog(t_l, 0.35, 1.15)) * 178))
            c.drawString(tag, 960 - f_sub.measureText(tag) * 0.5, 706, f_sub, sk.Paint(AntiAlias=True, Color=sk.ColorSetARGB(tag_a, 255, 255, 255)))

            rgb = surf.makeImageSnapshot().toarray()[:, :, :3].copy()

            # Swirling ink droplets coalesce directly into the crisp "Opus" wordmark!
            p_conv = prog(t_l, 0.0, 0.92)
            if p_conv < 1.0:
                m_c = transfer_67.at(p_conv, sigma=1.35)
                paint_mask_overlay(rgb, m_c, (255, 255, 255), conv_crop[0], conv_crop[1], gain=1.0)
            else:
                paint_mask_overlay(rgb, alpha_conv_b, (255, 255, 255), conv_crop[0], conv_crop[1], gain=1.0)

        ff.stdin.write(rgb.tobytes())

        if (i + 1) % 240 == 0 or i == TOTAL_FRAMES - 1:
            print(f"rendered {i + 1}/{TOTAL_FRAMES} frames ({time.time() - t0:.1f}s)", flush=True)

    ff.stdin.close()
    rc = ff.wait()
    if rc != 0:
        raise RuntimeError(f"ffmpeg exited {rc}")
    print(f"DONE -> {OUT_PIC} ({os.path.getsize(OUT_PIC)//1024} KB in {time.time() - t0:.1f}s)", flush=True)


if __name__ == "__main__":
    main()

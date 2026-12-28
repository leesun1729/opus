# Opus Launch Film & Media Credits

All promotional assets in `docs/media/` and the launch film `dist/opus-launch.mp4`
were produced specifically for the Opus open-source project (`v0.7.0`).

## Audio

- **Score (`promo/work/audio/score_bed.wav`)**: Original 118 BPM composition synthesized procedurally by `promo/score.py` (`Fm9 → D♭maj9 → A♭maj7 → E♭6/9`, 28.0 s, 48 kHz stereo PCM). No third-party recordings or samples used.
- **Sound Effects (`promo/work/audio/fx_*.wav`)**: Original tactile foley (`fx_glass_open`, `fx_whoosh_cut`, `fx_vinyl_drop`, `fx_pulse_click`, `fx_mark_chime`, `fx_ink_swish`, `fx_type_pop`, `fx_band_slice`) synthesized procedurally by `promo/score.py`.
- **Mastering**: Integrated loudness targeted to −14.5 LUFS, true peak below −1.0 dBTP via `cinetic-studio/scripts/stage.py`.

## Visuals, Live Recordings & VFX

- **Live 60 fps Screen Recordings**: Real macOS & iPhone 18 Pro Simulator recordings captured from the author's Opus session (`mac_home_ambient.mp4`, `mac_amll_live.mp4`, `mac_vinyl_ripples.mp4`, `ios_live.mp4`).
- **Stills**: Real Retina captures of macOS, iPhone 18 Pro, and iPad Pro 13-inch (M5) framed via `promo/render.swift`.
- **App Icon**: `opusMusic/Resources/OpusIcon.png` (original white Liquid Glass mark included in this repository).
- **VFX & Compositor**: `promo/film_v31.py` powered by **Cinetic Studio 3.1.0** (`kt.InkFlow`, `graphic.expose` 8-sample shutter blur jumping letters, live footage-through-type, `fx.Front` + `fx.spill`, `fx.bands`, `fx.Transfer` ink droplets, `fx.split`, `fx.coarse_cut`, `fx.wake`, `fx.deposit`), piped to FFmpeg Rec.709 limited-range H.264 @ 1920×1080 60 fps.
- **Typography**: System sans-serif (`SF Pro Display` / `SF Pro Text` / `PingFang SC` via CoreText).

## Third-Party Music / Artwork Shown Inside Live Captures

Album covers, song titles, artist names, and lyric excerpts visible inside the real app captures come from public discovery endpoints and remain the property of their respective copyright holders. They are shown solely to demonstrate software functionality and are excluded from the repository's MIT license.

# Opus Launch Film & Media Credits

All promotional assets in `docs/media/` and the launch film `dist/opus-launch.mp4`
were produced specifically for the Opus open-source project (`v0.7.0`).

## Audio

- **Score (`promo/work/audio/score_bed.wav`)**: Original 118 BPM composition synthesized procedurally by `promo/score.py` (`Fm9 → D♭maj9 → A♭maj7 → E♭6/9`, 26.0 s, 48 kHz stereo PCM). No third-party recordings or samples used.
- **Sound Effects (`promo/work/audio/fx_*.wav`)**: Original tactile foley (`fx_glass_open`, `fx_whoosh_cut`, `fx_vinyl_drop`, `fx_pulse_click`, `fx_mark_chime`) synthesized procedurally by `promo/score.py`.
- **Mastering**: Integrated loudness targeted to −14.5 LUFS, true peak below −1.0 dBTP via `cinetic-studio/scripts/stage.py`.

## Visuals & Product Captures

- **macOS Screenshots (`mac_home_light.png`, `mac_home_dark.png`, `mac_playlist.png`, `mac_lyrics.png`, `mac_vinyl.png`)**: Real Retina captures of Opus (`Debug` build, isolated empty data directory, no personal accounts, cookies, or synced user playlists).
- **iPhone 18 Pro & iPad Pro 13-inch (M5) Screenshots**: Real Simulator captures of Opus (`opusIOS` scheme, `accounts.json` temporarily stashed and restored).
- **App Icon**: `opusMusic/Resources/OpusIcon.png` (original white Liquid Glass mark included in this repository).
- **Renderer**: `promo/render.swift` (native AppKit / CoreGraphics / CoreImage / CoreText / Accelerate compositor piped directly into FFmpeg Rec.709 limited-range H.264 @ 1920×1080 60 fps).
- **Typography**: System sans-serif (`SF Pro Display` / `SF Pro Text` / `PingFang SC` via CoreText).

## Third-Party Music / Artwork Shown Inside Live Captures

Album covers, song titles, artist names, and lyric excerpts visible inside the real app captures come from public discovery endpoints and remain the property of their respective copyright holders. They are shown solely to demonstrate software functionality and are excluded from the repository's MIT license.

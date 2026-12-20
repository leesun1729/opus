use std::path::Path;
use std::process::Command;

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

pub const WAVEFORM_BUCKETS: usize = 96;

/// Decode audio and reduce it to normalized peak buckets for the UI scrubber.
/// Uses pure-Rust symphonia first; falls back to ffmpeg when present (for
/// fragmented MP4 / DASH streams symphonia cannot open).
pub fn compute_peaks(path: &Path, buckets: usize) -> Result<Vec<f32>, String> {
    let buckets = buckets.max(8);
    match symphonia_peaks(path, buckets) {
        Ok(p) if !p.is_empty() => Ok(p),
        Ok(_) => ffmpeg_peaks(path, buckets),
        Err(first) => ffmpeg_peaks(path, buckets).map_err(|_| first),
    }
}

fn symphonia_peaks(path: &Path, buckets: usize) -> Result<Vec<f32>, String> {
    let file = std::fs::File::open(path).map_err(|e| format!("open: {e}"))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions {
                enable_gapless: true,
                ..Default::default()
            },
            &MetadataOptions::default(),
        )
        .map_err(|e| format!("probe: {e}"))?;
    let mut format = probed.format;
    let track = format.default_track().ok_or_else(|| "no audio track".to_string())?.clone();
    let track_id = track.id;
    let sample_rate = track.codec_params.sample_rate.unwrap_or(44_100).max(1) as usize;
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|e| format!("decoder: {e}"))?;

    let window_frames = (sample_rate / 4).max(256);
    let mut windows: Vec<f32> = Vec::new();
    let mut acc_energy = 0f64;
    let mut acc_frames = 0usize;
    let mut decoded_any = false;

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(SymError::ResetRequired) => break,
            Err(e) => {
                if decoded_any {
                    break;
                }
                return Err(format!("packet: {e}"));
            }
        };
        if packet.track_id() != track_id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(decoded) => {
                decoded_any = true;
                let spec = *decoded.spec();
                let channels = spec.channels.count().max(1);
                let capacity = decoded.capacity() as u64;
                let mut sample_buf = SampleBuffer::<f32>::new(capacity, spec);
                sample_buf.copy_interleaved_ref(decoded);
                let samples = sample_buf.samples();
                for frame in samples.chunks(channels) {
                    let mut energy = 0f64;
                    for &v in frame {
                        energy += (v as f64) * (v as f64);
                    }
                    acc_energy += energy / channels as f64;
                    acc_frames += 1;
                    if acc_frames >= window_frames {
                        // RMS loudness per 250 ms window: tracks dynamics far better
                        // than raw peak amplitude, which saturates in mastered music.
                        windows.push((acc_energy / acc_frames as f64).sqrt() as f32);
                        acc_energy = 0.0;
                        acc_frames = 0;
                    }
                }
            }
            Err(SymError::DecodeError(_)) => continue,
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(e) => {
                if decoded_any {
                    break;
                }
                return Err(format!("decode: {e}"));
            }
        }
    }
    if acc_frames > 0 {
        windows.push((acc_energy / acc_frames as f64).sqrt() as f32);
    }
    if windows.is_empty() {
        return Err("no samples decoded".into());
    }
    Ok(windows_to_buckets(&windows, buckets))
}

fn ffmpeg_peaks(path: &Path, buckets: usize) -> Result<Vec<f32>, String> {
    let mut last_err = String::from("ffmpeg not available");
    for bin in ["ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"] {
        let output = match Command::new(bin)
            .args(["-v", "error", "-i"])
            .arg(path)
            .args(["-f", "f32le", "-ac", "1", "-ar", "8000", "-"])
            .output()
        {
            Ok(o) => o,
            Err(e) => {
                last_err = format!("{bin}: {e}");
                continue;
            }
        };
        if !output.status.success() || output.stdout.len() < 64 {
            last_err = format!("{bin}: decode failed");
            continue;
        }
        let samples: Vec<f32> = output
            .stdout
            .chunks_exact(4)
            .map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]]))
            .collect();
        if samples.is_empty() {
            continue;
        }
        let per_bucket = (samples.len() / buckets).max(1);
        let mut peaks: Vec<f32> = Vec::with_capacity(buckets);
        let mut idx = 0usize;
        for _ in 0..buckets {
            let end = (idx + per_bucket).min(samples.len());
            if idx >= end {
                peaks.push(0.0);
                continue;
            }
            let energy: f64 = samples[idx..end].iter().map(|&v| (v as f64) * (v as f64)).sum::<f64>()
                / (end - idx) as f64;
            peaks.push(energy.sqrt() as f32);
            idx = end;
        }
        if peaks.iter().any(|&p| p > 0.0) {
            return Ok(normalize(peaks));
        }
    }
    Err(last_err)
}

fn windows_to_buckets(windows: &[f32], buckets: usize) -> Vec<f32> {
    let n = windows.len();
    let mut out = Vec::with_capacity(buckets);
    if n <= buckets {
        for i in 0..buckets {
            let pos = if buckets > 1 {
                i as f32 * (n.saturating_sub(1)) as f32 / (buckets - 1) as f32
            } else {
                0.0
            };
            let lo = pos.floor() as usize;
            let hi = (lo + 1).min(n.saturating_sub(1));
            let frac = pos - lo as f32;
            out.push(windows[lo] * (1.0 - frac) + windows[hi] * frac);
        }
    } else {
        for i in 0..buckets {
            let start = i * n / buckets;
            let end = ((i + 1) * n / buckets).max(start + 1).min(n);
            let slice = &windows[start..end];
            let mean = slice.iter().sum::<f32>() / slice.len() as f32;
            out.push(mean);
        }
    }
    normalize(out)
}

fn normalize(values: Vec<f32>) -> Vec<f32> {
    let max = values.iter().fold(0f32, |m, &v| m.max(v));
    if max <= 1e-6 {
        return values.into_iter().map(|_| 0.08).collect();
    }
    values
        .into_iter()
        .map(|v| {
            let n = (v / max).clamp(0.0, 1.0);
            // Perceptual curve keeps quiet passages visible in the scrubber.
            (0.08 + 0.92 * n.powf(1.2)).clamp(0.08, 1.0)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn buckets_downsample_and_normalize() {
        let windows = vec![0.0, 0.5, 1.0, 0.25, 0.75, 0.5, 0.25, 0.0];
        let peaks = windows_to_buckets(&windows, 4);
        assert_eq!(peaks.len(), 4);
        assert!(peaks.iter().all(|&p| (0.08..=1.0).contains(&p)));
        assert!((peaks.iter().cloned().fold(0.0f32, f32::max) - 1.0).abs() < 1e-5);
    }

    #[test]
    fn buckets_upsample_short_input() {
        let windows = vec![0.2, 0.8];
        let peaks = windows_to_buckets(&windows, 10);
        assert_eq!(peaks.len(), 10);
        assert!(peaks.iter().any(|&p| p > 0.95));
    }
}

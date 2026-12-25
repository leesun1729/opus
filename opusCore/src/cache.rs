use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::model::{CacheStats, LyricsResult};

/// Sidecar metadata for a cached audio file (quality / real decoded duration /
/// whether the stream is only a preview clip).
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct CachedAudioMeta {
    #[serde(default)]
    pub quality: String,
    #[serde(default)]
    pub bitrate: Option<i64>,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub format: String,
    #[serde(default)]
    pub preview: bool,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub notice: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub source_name: String,
}

const AUDIO_EXTS: &[&str] = &["m4a", "mp3", "flac", "ogg", "wav", "aac", "mp4", "m4s"];
const MAX_AUDIO_BYTES: u64 = 1_600 * 1024 * 1024; // 1.6 GB soft cap
const PRUNE_TARGET_BYTES: u64 = 1_200 * 1024 * 1024;
const MAX_COVER_BYTES: u64 = 96 * 1024 * 1024;

#[derive(Clone)]
pub struct Cache {
    pub root: PathBuf,
}

impl Cache {
    pub fn new(root: PathBuf) -> Self {
        let cache = Cache { root };
        let _ = fs::create_dir_all(cache.audio_dir());
        let _ = fs::create_dir_all(cache.covers_dir());
        let _ = fs::create_dir_all(cache.waveforms_dir());
        let _ = fs::create_dir_all(cache.lyrics_dir());
        cache
    }

    pub fn audio_dir(&self) -> PathBuf {
        self.root.join("audio")
    }

    pub fn covers_dir(&self) -> PathBuf {
        self.root.join("covers")
    }

    pub fn waveforms_dir(&self) -> PathBuf {
        self.root.join("waveforms")
    }

    pub fn lyrics_dir(&self) -> PathBuf {
        self.root.join("lyrics")
    }

    pub fn meta_dir(&self) -> PathBuf {
        self.root.join("meta")
    }

    /// Sidecar metadata for a cached audio file, if recorded.
    pub fn load_audio_meta(&self, key: &str) -> Option<CachedAudioMeta> {
        let path = self.meta_dir().join(format!("{}.json", hash_hex(key)));
        let data = fs::read(path).ok()?;
        serde_json::from_slice::<CachedAudioMeta>(&data).ok()
    }

    pub fn save_audio_meta(&self, key: &str, meta: &CachedAudioMeta) {
        let _ = fs::create_dir_all(self.meta_dir());
        if let Ok(data) = serde_json::to_vec(meta) {
            let path = self.meta_dir().join(format!("{}.json", hash_hex(key)));
            let tmp = path.with_extension("json.part");
            if fs::write(&tmp, data).is_ok() {
                let _ = fs::rename(&tmp, &path);
            }
        }
    }

    /// Cached synced lyrics for a track key, if any non-empty result was stored.
    pub fn load_lyrics(&self, key: &str) -> Option<LyricsResult> {
        let path = self.lyrics_dir().join(format!("{}.json", hash_hex(key)));
        let data = fs::read(path).ok()?;
        serde_json::from_slice::<LyricsResult>(&data)
            .ok()
            .filter(|r| !r.lines.is_empty())
    }

    pub fn save_lyrics(&self, key: &str, result: &LyricsResult) {
        if result.lines.is_empty() {
            return;
        }
        let _ = fs::create_dir_all(self.lyrics_dir());
        if let Ok(data) = serde_json::to_vec(result) {
            let path = self.lyrics_dir().join(format!("{}.json", hash_hex(key)));
            let tmp = path.with_extension("json.part");
            if fs::write(&tmp, data).is_ok() {
                let _ = fs::rename(&tmp, &path);
            }
        }
    }

    /// Find a cached audio file for a track key (hash of `source:id`).
    pub fn find_audio(&self, key: &str) -> Option<PathBuf> {
        let stem = hash_hex(key);
        for ext in AUDIO_EXTS {
            let p = self.audio_dir().join(format!("{stem}.{ext}"));
            if let Ok(md) = fs::metadata(&p) {
                if md.is_file() && md.len() > 2048 {
                    return Some(p);
                }
            }
        }
        None
    }

    /// Persist downloaded audio atomically and return the final path.
    pub fn write_audio(&self, key: &str, bytes: &[u8], ext: &str) -> Result<PathBuf, String> {
        if bytes.len() < 512 {
            return Err("audio download was unexpectedly small".into());
        }
        let stem = hash_hex(key);
        let dir = self.audio_dir();
        let _ = fs::create_dir_all(&dir);
        let ext = if ext.is_empty() { "m4a" } else { ext };
        let final_path = dir.join(format!("{stem}.{ext}"));
        let tmp_path = dir.join(format!("{stem}.{ext}.part"));
        fs::write(&tmp_path, bytes).map_err(|e| format!("write audio cache: {e}"))?;
        if final_path.exists() {
            let _ = fs::remove_file(&final_path);
        }
        fs::rename(&tmp_path, &final_path).map_err(|e| format!("finalize audio cache: {e}"))?;
        // Drop stale copies with other extensions for the same key.
        for other in AUDIO_EXTS {
            let p = dir.join(format!("{stem}.{other}"));
            if p != final_path && p.exists() {
                let _ = fs::remove_file(p);
            }
        }
        self.prune_audio();
        Ok(final_path)
    }

    pub fn find_cover(&self, url: &str) -> Option<PathBuf> {
        let stem = hash_hex(&format!("cover:{url}"));
        for ext in ["jpg", "jpeg", "png", "webp", "gif", "img"] {
            let p = self.covers_dir().join(format!("{stem}.{ext}"));
            if let Ok(md) = fs::metadata(&p) {
                if md.is_file() && md.len() > 64 {
                    return Some(p);
                }
            }
        }
        None
    }

    pub fn write_cover(&self, url: &str, bytes: &[u8], ext: &str) -> Result<PathBuf, String> {
        if bytes.len() < 64 {
            return Err("cover image is empty".into());
        }
        let stem = hash_hex(&format!("cover:{url}"));
        let dir = self.covers_dir();
        let _ = fs::create_dir_all(&dir);
        let ext = if ext.is_empty() { "jpg" } else { ext };
        let path = dir.join(format!("{stem}.{ext}"));
        let tmp = dir.join(format!("{stem}.{ext}.part"));
        fs::write(&tmp, bytes).map_err(|e| format!("write cover cache: {e}"))?;
        let _ = fs::remove_file(&path);
        fs::rename(&tmp, &path).map_err(|e| format!("finalize cover cache: {e}"))?;
        self.prune_covers();
        Ok(path)
    }

    pub fn waveform_path(&self, key: &str) -> PathBuf {
        self.waveforms_dir().join(format!("{}.json", hash_hex(key)))
    }

    pub fn load_waveform(&self, key: &str) -> Option<Vec<f32>> {
        let path = self.waveform_path(key);
        let data = fs::read(path).ok()?;
        serde_json::from_slice::<Vec<f32>>(&data).ok().filter(|v| !v.is_empty())
    }

    pub fn save_waveform(&self, key: &str, peaks: &[f32]) {
        let _ = fs::create_dir_all(self.waveforms_dir());
        if let Ok(data) = serde_json::to_vec(peaks) {
            let path = self.waveform_path(key);
            let tmp = path.with_extension("json.part");
            if fs::write(&tmp, data).is_ok() {
                let _ = fs::rename(&tmp, &path);
            }
        }
    }

    pub fn stats(&self) -> CacheStats {
        let (audio_bytes, audio_files) = dir_stats(&self.audio_dir());
        let (cover_bytes, cover_files) = dir_stats(&self.covers_dir());
        CacheStats {
            audio_bytes,
            audio_files,
            cover_bytes,
            cover_files,
            cache_dir: self.root.to_string_lossy().to_string(),
            audio_dir: self.audio_dir().to_string_lossy().to_string(),
        }
    }

    pub fn clear(&self, what: &str) {
        let what = what.to_lowercase();
        if what == "audio" || what == "all" {
            clear_dir(&self.audio_dir());
            clear_dir(&self.waveforms_dir());
            clear_dir(&self.meta_dir());
        }
        if what == "covers" || what == "all" {
            clear_dir(&self.covers_dir());
        }
        if what == "lyrics" || what == "all" {
            clear_dir(&self.lyrics_dir());
        }
        if what == "all" || what == "catalog" {
            for f in ["bilibili_wbi.json"] {
                let _ = fs::remove_file(self.root.join(f));
            }
        }
    }

    fn prune_audio(&self) {
        let (total, _) = dir_stats(&self.audio_dir());
        if total <= MAX_AUDIO_BYTES {
            return;
        }
        let mut entries = files_with_time(&self.audio_dir(), AUDIO_EXTS);
        entries.sort_by_key(|(_, _, t)| *t);
        let mut remaining = total;
        for (path, len, _) in entries {
            if remaining <= PRUNE_TARGET_BYTES {
                break;
            }
            if fs::remove_file(&path).is_ok() {
                remaining = remaining.saturating_sub(len);
            }
        }
    }

    fn prune_covers(&self) {
        let (total, _) = dir_stats(&self.covers_dir());
        if total <= MAX_COVER_BYTES {
            return;
        }
        let mut entries = files_with_time(&self.covers_dir(), &["jpg", "jpeg", "png", "webp", "gif", "img"]);
        entries.sort_by_key(|(_, _, t)| *t);
        let mut remaining = total;
        for (path, len, _) in entries {
            if remaining <= MAX_COVER_BYTES * 3 / 4 {
                break;
            }
            if fs::remove_file(&path).is_ok() {
                remaining = remaining.saturating_sub(len);
            }
        }
    }
}

pub fn dir_stats(dir: &Path) -> (u64, usize) {
    let mut bytes = 0;
    let mut count = 0;
    if let Ok(rd) = fs::read_dir(dir) {
        for entry in rd.flatten() {
            if let Ok(md) = entry.metadata() {
                if md.is_file() {
                    bytes += md.len();
                    count += 1;
                }
            }
        }
    }
    (bytes, count)
}

fn files_with_time(dir: &Path, exts: &[&str]) -> Vec<(PathBuf, u64, SystemTime)> {
    let mut out = Vec::new();
    if let Ok(rd) = fs::read_dir(dir) {
        for entry in rd.flatten() {
            let path = entry.path();
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("")
                .to_lowercase();
            if !exts.contains(&ext.as_str()) {
                continue;
            }
            if let Ok(md) = entry.metadata() {
                if md.is_file() {
                    let t = md.modified().unwrap_or(UNIX_EPOCH);
                    out.push((path, md.len(), t));
                }
            }
        }
    }
    out
}

fn clear_dir(dir: &Path) {
    if let Ok(rd) = fs::read_dir(dir) {
        for entry in rd.flatten() {
            let p = entry.path();
            if p.is_file() {
                let _ = fs::remove_file(p);
            }
        }
    }
}

pub fn hash_hex(s: &str) -> String {
    format!("{:x}", md5::compute(s.as_bytes()))
}

/// Detect the container/codec from the first bytes so the cached file gets a
/// file extension AVFoundation understands.
pub fn sniff_audio_ext(bytes: &[u8]) -> &'static str {
    if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" {
        return "m4a";
    }
    if bytes.starts_with(b"fLaC") {
        return "flac";
    }
    if bytes.starts_with(b"OggS") {
        return "ogg";
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        return "wav";
    }
    if bytes.starts_with(b"ID3") || (bytes.len() >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
        return "mp3";
    }
    "m4a"
}

/// Basic magic-byte check to reject HTML error pages or truncated responses
/// before caching downloaded bytes as audio.
pub fn looks_like_audio(bytes: &[u8]) -> bool {
    if bytes.len() < 16 {
        return false;
    }
    if bytes.starts_with(b"ID3") || bytes.starts_with(b"fLaC") || bytes.starts_with(b"OggS") {
        return true;
    }
    if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" {
        return true;
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        return true;
    }
    if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 {
        return true;
    }
    false
}

pub fn sniff_image_ext(bytes: &[u8], content_type: &str) -> &'static str {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return "jpg";
    }
    if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        return "png";
    }
    if bytes.len() > 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return "webp";
    }
    if bytes.starts_with(b"GIF8") {
        return "gif";
    }
    let ct = content_type.to_lowercase();
    if ct.contains("png") {
        "png"
    } else if ct.contains("webp") {
        "webp"
    } else if ct.contains("gif") {
        "gif"
    } else {
        "jpg"
    }
}

pub fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn now_secs() -> i64 {
    now_millis() / 1000
}

/// Write a file atomically (temp + rename), creating parent directories.
pub fn atomic_write(path: &Path, data: &[u8]) -> Result<(), String> {
    static TMP_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("create dir: {e}"))?;
    }
    let seq = TMP_SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let base = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("data");
    // Unique temp name so concurrent writers targeting the same file never
    // clobber each other's temporary file; rename itself is atomic on macOS.
    let tmp = path.with_file_name(format!(".{base}.{}.{}.tmp", std::process::id(), seq));
    fs::write(&tmp, data).map_err(|e| format!("write temp file: {e}"))?;
    // POSIX rename replaces an existing file atomically; removing first would
    // open a window where neither file exists after a crash.
    fs::rename(&tmp, path).map_err(|e| format!("rename temp file: {e}"))
}

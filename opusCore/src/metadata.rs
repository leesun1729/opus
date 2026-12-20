use std::path::Path;

use lofty::file::{AudioFile, TaggedFileExt};
use lofty::tag::Accessor;

use crate::cache::{sniff_image_ext, Cache};
use crate::model::Track;

/// Read tags, duration and embedded cover from a local audio file using lofty.
pub fn probe_local(path: &Path, cache: &Cache) -> Result<Track, String> {
    let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let tagged = lofty::probe::Probe::open(&abs)
        .map_err(|e| format!("打开音频文件失败: {e}"))?
        .read()
        .map_err(|e| format!("解析音频元数据失败: {e}"))?;

    let duration_ms = tagged.properties().duration().as_millis() as i64;

    let mut title = abs
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("未命名曲目")
        .to_string();
    let mut artist = String::new();
    let mut album = String::new();
    let mut artwork_path: Option<String> = None;

    if let Some(tag) = tagged.primary_tag().or_else(|| tagged.first_tag()) {
        if let Some(t) = tag.title() {
            let t = t.trim();
            if !t.is_empty() {
                title = t.to_string();
            }
        }
        if let Some(a) = tag.artist() {
            artist = a.trim().to_string();
        }
        if let Some(a) = tag.album() {
            album = a.trim().to_string();
        }
        if let Some(pic) = tag.pictures().first() {
            let bytes = pic.data();
            if bytes.len() > 64 {
                let ext = sniff_image_ext(bytes, "");
                let key_url = format!("local-art:{}:{}", abs.to_string_lossy(), bytes.len());
                if let Ok(cover_path) = cache.write_cover(&key_url, bytes, ext) {
                    artwork_path = Some(cover_path.to_string_lossy().to_string());
                }
            }
        }
    }

    if artist.is_empty() {
        artist = "未知艺人".into();
    }

    Ok(Track {
        id: abs.to_string_lossy().to_string(),
        source: "local".into(),
        title,
        artist,
        album,
        duration_ms,
        cover_url: String::new(),
        local_path: Some(abs.to_string_lossy().to_string()),
        artwork_path,
        preview: false,
        play_count: None,
        extra: None,
    })
}

/// Decode the duration of an in-memory audio file (used to detect preview
/// clips returned by third-party resolvers).
pub fn probe_bytes_duration_ms(bytes: &[u8], ext: &str) -> Option<i64> {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    if bytes.len() < 512 {
        return None;
    }
    let dir = std::env::temp_dir().join("opus-probe");
    std::fs::create_dir_all(&dir).ok()?;
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    let ext = if ext.is_empty() { "m4a" } else { ext };
    let path = dir.join(format!("p{}-{}-{}.{}", std::process::id(), crate::cache::now_millis(), n, ext));
    if std::fs::write(&path, bytes).is_err() {
        return None;
    }
    let duration = lofty::probe::Probe::open(&path)
        .ok()
        .and_then(|probe| probe.read().ok())
        .map(|tagged| tagged.properties().duration().as_millis() as i64)
        .filter(|ms| *ms > 0);
    let _ = std::fs::remove_file(&path);
    duration
}

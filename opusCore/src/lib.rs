//! AuraCore — the Rust core behind opus.
//!
//! Responsibilities:
//!   * platform adapters (Bilibili + LX Music compatible sources: NetEase / QQ / Kugou / Kuwo / Migu)
//!     for search, metadata and audio resolution
//!   * audio download cache, cover cache, waveform (peak) analysis
//!   * local file metadata + embedded artwork extraction (lofty)
//!   * playback queue state machine (shuffle / repeat / play-next / persistence)
//!   * library persistence (playlists, favourites, recently played) and playlist import
//!
//! Swift talks to this crate through the C ABI at the bottom of this file. Every
//! call returns a heap-allocated UTF-8 JSON envelope: `{"ok":bool,"data":…,"error":…}`.

pub mod adapters;
pub mod cache;
pub mod http;
pub mod library;
pub mod lyrics;
pub mod metadata;
pub mod model;
pub mod playlist;
pub mod queue;
pub mod qrc;
pub mod ttml;
pub mod waveform;

use std::ffi::{CStr, CString};
use std::collections::{HashMap, HashSet};
use std::os::raw::{c_char, c_int};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde::de::DeserializeOwned;
use serde::Serialize;

use crate::adapters::bilibili::{Bilibili, FallbackAudio};
use crate::adapters::lx::{is_lx_platform, LxMusic, LxStream, ResolveEvent};
use crate::adapters::music_playlists::MusicPlaylists;
use crate::adapters::referer_for_url;
use crate::cache::{
    atomic_write, hash_hex, now_millis, now_secs, sniff_audio_ext, sniff_image_ext, Cache, CachedAudioMeta,
};
use crate::http::{build_client, header_map, UA_WEB};
use crate::library::Library;
use crate::metadata::probe_local;
use crate::model::*;
use crate::playlist::{curated_lx_playlist, pick_best_bilibili};
use crate::queue::Queue;
use crate::waveform::{compute_peaks, WAVEFORM_BUCKETS};

/// A network resolution shared by every caller asking for the same track.
/// Keeping it here (rather than only in the UI) also protects the cache from
/// concurrent writers when playback and background prefetch overlap.
struct Flight<T> {
    result: Mutex<Option<T>>,
    ready: Condvar,
}

fn single_flight<T: Clone + Send + 'static>(
    slots: &Mutex<HashMap<String, Arc<Flight<T>>>>,
    key: String,
    run: impl FnOnce() -> T,
) -> T {
    let (flight, leader) = {
        let mut map = slots.lock().unwrap_or_else(|e| e.into_inner());
        match map.get(&key) {
            Some(existing) => (Arc::clone(existing), false),
            None => {
                let created = Arc::new(Flight { result: Mutex::new(None), ready: Condvar::new() });
                map.insert(key.clone(), Arc::clone(&created));
                (created, true)
            }
        }
    };
    if leader {
        let value = run();
        *flight.result.lock().unwrap_or_else(|e| e.into_inner()) = Some(value.clone());
        flight.ready.notify_all();
        let mut map = slots.lock().unwrap_or_else(|e| e.into_inner());
        if map.get(&key).is_some_and(|current| Arc::ptr_eq(current, &flight)) {
            map.remove(&key);
        }
        return value;
    }
    let mut result = flight.result.lock().unwrap_or_else(|e| e.into_inner());
    while result.is_none() {
        result = flight.ready.wait(result).unwrap_or_else(|e| e.into_inner());
    }
    result.clone().expect("flight result was published")
}

struct Inner {
    data_dir: PathBuf,
    cache: Cache,
    bilibili: Bilibili,
    lx: Arc<LxMusic>,
    music_playlists: MusicPlaylists,
    queue: Queue,
    library: Library,
    cover_client: reqwest::blocking::Client,
    inflight: Mutex<HashMap<String, Arc<Flight<Result<ResolveResponse, String>>>>>,
}

/// Public handle to the Rust core. Cheap to clone (Arc inside).
#[derive(Clone)]
pub struct Core {
    inner: Arc<Inner>,
}

impl Core {
    pub fn new(data_dir: PathBuf) -> Core {
        let _ = std::fs::create_dir_all(&data_dir);
        let cache_dir = data_dir.join("cache");
        let cache = Cache::new(cache_dir);
        let queue = Queue::new(data_dir.clone());
        let library = Library::new(data_dir.clone());
        let cover_client = build_client(25, false);
        Core {
            inner: Arc::new(Inner {
                data_dir,
                cache,
                bilibili: Bilibili::new(),
                lx: Arc::new(LxMusic::new()),
                music_playlists: MusicPlaylists::new(),
                queue,
                library,
                cover_client,
                inflight: Mutex::new(HashMap::new()),
            }),
        }
    }

    pub fn version() -> &'static str {
        env!("CARGO_PKG_VERSION")
    }

    pub fn data_dir(&self) -> &Path {
        &self.inner.data_dir
    }

    pub(crate) fn cache(&self) -> &Cache {
        &self.inner.cache
    }

    pub(crate) fn bilibili(&self) -> &Bilibili {
        &self.inner.bilibili
    }

    pub(crate) fn music_playlists(&self) -> &MusicPlaylists {
        &self.inner.music_playlists
    }

    // ───────────────────────────── search ─────────────────────────────

    pub fn search(&self, source: &str, query: &str, limit: u32) -> Result<SearchResponse, String> {
        let source = normalize_source(source);
        let limit = limit.clamp(1, 30) as usize;
        match source.as_str() {
            "bilibili" => {
                let tracks = self.inner.bilibili.search(query, limit)?;
                Ok(SearchResponse {
                    source: source.clone(),
                    query: query.to_string(),
                    tracks,
                    notice: None,
                })
            }
            other if is_lx_platform(other) => {
                let tracks = self.inner.lx.search(other, query, limit)?;
                Ok(SearchResponse {
                    source: source.clone(),
                    query: query.to_string(),
                    tracks,
                    notice: None,
                })
            }
            other => Err(format!("不支持的平台: {other}")),
        }
    }

    pub(crate) fn search_lx(&self, platform: &str, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let source = normalize_source(platform);
        self.inner.lx.search(&source, query, limit)
    }

    pub(crate) fn resolve_short_link(&self, url: &str) -> Result<String, String> {
        let resp = self
            .inner
            .cover_client
            .get(url)
            .headers(header_map(&[("User-Agent", UA_WEB)]))
            .send()
            .map_err(|e| format!("短链解析失败: {e}"))?;
        Ok(resp.url().to_string())
    }

    // ───────────────────────────── resolve ─────────────────────────────

    /// Resolve a track to a locally cached audio file, downloading it if needed.
    /// Heavy / blocking: call from a background task.
    pub fn resolve(&self, input: &Track) -> Result<ResolveResponse, String> {
        let source = normalize_source(&input.source);
        match source.as_str() {
            "local" => self.resolve_local(input),
            "bilibili" => self.resolve_bilibili_coalesced(input),
            other if is_lx_platform(other) => self.resolve_lx_coalesced(input),
            other => Err(format!("不支持的平台: {other}")),
        }
    }

    fn resolve_local(&self, input: &Track) -> Result<ResolveResponse, String> {
        let path_str = input
            .local_path
            .clone()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| input.id.clone());
        let path = PathBuf::from(&path_str);
        if !path.is_file() {
            return Err(format!("本地文件不存在: {path_str}"));
        }
        let track = probe_local(&path, &self.inner.cache)?;
        let key = track.key();
        let peaks = waveform_for(&self.inner.cache, &key, &path);
        let format = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("audio")
            .to_lowercase();
        Ok(ResolveResponse {
            duration_ms: track.duration_ms,
            local_path: path.to_string_lossy().to_string(),
            preview: false,
            quality: "本地文件".into(),
            bitrate: None,
            format,
            waveform: peaks,
            cached: false,
            notice: None,
            track,
        })
    }

    fn resolve_bilibili_coalesced(&self, input: &Track) -> Result<ResolveResponse, String> {
        if input.id.trim().is_empty() {
            return Err("曲目缺少 Bilibili 视频 ID".into());
        }
        let key = format!("bilibili:{}", input.id);
        if self.inner.cache.find_audio(&key).is_some() {
            return self.resolve_bilibili(input);
        }
        single_flight(&self.inner.inflight, key, || {
            match catch_unwind(AssertUnwindSafe(|| self.resolve_bilibili(input))) {
                Ok(result) => result,
                Err(_) => Err("音源解析内部错误".into()),
            }
        })
    }

    fn resolve_bilibili(&self, input: &Track) -> Result<ResolveResponse, String> {
        let mut track = input.clone();
        track.source = "bilibili".into();
        track.cover_url = normalize_url(&track.cover_url);
        let key = track.key();
        let cache = &self.inner.cache;

        if let Some(path) = cache.find_audio(&key) {
            return Ok(self.cached_resolve_response(track, &key, path, "Bilibili"));
        }

        let direct_attempt = self.inner.bilibili.resolve_stream(&input.id).and_then(|stream| {
            let bytes = self
                .inner
                .bilibili
                .download(&stream.url, &stream.backups, &stream.referer)?;
            Ok((stream, bytes))
        });

        match direct_attempt {
            Ok((stream, bytes)) => {
                let info = &stream.info;
                let is_part = input.id.contains(':');
                if !is_part || track.title.trim().is_empty() {
                    track.title = info.title.clone();
                }
                if track.artist.trim().is_empty() {
                    track.artist = info.artist.clone();
                }
                if track.cover_url.trim().is_empty() {
                    track.cover_url = info.cover_url.clone();
                }
                let ext = sniff_audio_ext(&bytes).to_string();
                let probed = crate::metadata::probe_bytes_duration_ms(&bytes, &ext).unwrap_or(0);
                let actual_duration = if probed > 0 {
                    probed
                } else if stream.duration_ms > 0 {
                    stream.duration_ms
                } else {
                    info.duration_ms
                };
                if !is_part || track.duration_ms <= 0 {
                    track.duration_ms = actual_duration;
                }
                track.preview = false;
                let path = cache.write_audio(&key, &bytes, &ext)?;
                let peaks = waveform_for(cache, &key, &path);
                let duration_ms = if actual_duration > 0 { actual_duration } else { track.duration_ms };
                let bitrate = stream.bitrate.map(|b| if b > 0 && b < 10_000 { b * 1000 } else { b });
                let meta = CachedAudioMeta {
                    quality: stream.quality.clone(),
                    bitrate,
                    duration_ms,
                    format: ext.clone(),
                    preview: false,
                    notice: String::new(),
                    source_name: format!("B站·{}", info.bvid),
                };
                cache.save_audio_meta(&key, &meta);
                Ok(ResolveResponse {
                    track,
                    local_path: path.to_string_lossy().to_string(),
                    duration_ms,
                    preview: false,
                    quality: stream.quality,
                    bitrate: stream.bitrate,
                    format: ext,
                    waveform: peaks,
                    cached: false,
                    notice: None,
                })
            }
            Err(primary_err) => {
                if !track.title.trim().is_empty() {
                    if let Ok(audio) =
                        self.inner
                            .bilibili
                            .resolve_fallback(&track, Some(&input.id), Duration::from_secs(12))
                    {
                        return self.finish_bilibili_fallback(
                            &track,
                            &key,
                            audio,
                            "原视频暂不可用，已通过 B站匹配替代音源".into(),
                        );
                    }
                }
                Err(primary_err)
            }
        }
    }

    fn cached_resolve_response(
        &self,
        mut track: Track,
        key: &str,
        path: PathBuf,
        default_quality: &str,
    ) -> ResolveResponse {
        let cache = &self.inner.cache;
        let ext = file_ext(&path, "m4a");
        let peaks = waveform_for(cache, key, &path);
        let meta = cache.load_audio_meta(key).unwrap_or_default();
        let duration_ms = if meta.duration_ms > 0 { meta.duration_ms } else { track.duration_ms };
        if duration_ms > 0 {
            track.duration_ms = duration_ms;
        }
        let preview = meta.preview;
        track.preview = preview;
        let notice = if meta.notice.trim().is_empty() {
            None
        } else {
            Some(meta.notice.clone())
        };
        let quality = if meta.quality.trim().is_empty() {
            default_quality.to_string()
        } else {
            meta.quality.clone()
        };
        let format = if meta.format.trim().is_empty() {
            ext
        } else {
            meta.format.clone()
        };
        ResolveResponse {
            track,
            local_path: path.to_string_lossy().to_string(),
            duration_ms,
            preview,
            quality,
            bitrate: meta.bitrate,
            format,
            waveform: peaks,
            cached: true,
            notice,
        }
    }

    fn finish_bilibili_fallback(
        &self,
        track: &Track,
        key: &str,
        audio: FallbackAudio,
        notice: String,
    ) -> Result<ResolveResponse, String> {
        let cache = &self.inner.cache;
        let path = cache.write_audio(key, &audio.bytes, &audio.ext)?;
        let peaks = waveform_for(cache, key, &path);
        let mut final_track = track.clone();
        let duration_ms = if audio.duration_ms > 0 {
            audio.duration_ms
        } else {
            final_track.duration_ms
        };
        if duration_ms > 0 {
            final_track.duration_ms = duration_ms;
        }
        final_track.preview = false;
        let quality = if audio.quality.trim().is_empty() {
            "B站音源".to_string()
        } else {
            format!("B站 · {}", audio.quality.trim())
        };
        let meta = CachedAudioMeta {
            quality: quality.clone(),
            bitrate: audio.bitrate,
            duration_ms,
            format: audio.ext.clone(),
            preview: false,
            // Only show the fallback toast on the cold rescue; subsequent cached
            // plays stay quiet while keeping the "B站 · …" quality label.
            notice: String::new(),
            source_name: format!("B站·{}", audio.matched_bvid),
        };
        cache.save_audio_meta(key, &meta);
        Ok(ResolveResponse {
            track: final_track,
            local_path: path.to_string_lossy().to_string(),
            duration_ms,
            preview: false,
            quality,
            bitrate: audio.bitrate,
            format: audio.ext,
            waveform: peaks,
            cached: false,
            notice: Some(notice),
        })
    }

    /// Resolve a track through the LX Music compatible source chain.
    ///
    /// Resolve concurrently, validate downloaded bytes, and skip trial clips
    /// whenever a full-length source is available.
    fn resolve_lx(&self, input: &Track) -> Result<ResolveResponse, String> {
        self.resolve_lx_inner(input)
    }

    fn resolve_lx_coalesced(&self, input: &Track) -> Result<ResolveResponse, String> {
        let source = normalize_source(&input.source);
        if !is_lx_platform(&source) {
            return Err(format!("不支持的平台: {}", input.source));
        }
        if input.id.trim().is_empty() {
            return Err("曲目缺少平台 ID".into());
        }
        let key = format!("{source}:{}", input.id);
        if self.inner.cache.find_audio(&key).is_some() {
            return self.resolve_lx(input);
        }
        single_flight(&self.inner.inflight, key, || {
            match catch_unwind(AssertUnwindSafe(|| self.resolve_lx(input))) {
                Ok(result) => result,
                Err(_) => Err("音源解析内部错误".into()),
            }
        })
    }

    fn resolve_lx_inner(&self, input: &Track) -> Result<ResolveResponse, String> {
        let source = normalize_source(&input.source);
        if !is_lx_platform(&source) {
            return Err(format!("不支持的平台: {}", input.source));
        }
        if input.id.trim().is_empty() {
            return Err("曲目缺少平台 ID".into());
        }
        let mut track = input.clone();
        track.source = source;
        track.cover_url = normalize_url(&track.cover_url);
        let key = track.key();
        let cache = &self.inner.cache;

        if let Some(path) = cache.find_audio(&key) {
            return Ok(self.cached_resolve_response(track, &key, path, "缓存音质"));
        }

        // Providers, URL lookup and audio downloads run independently. The first
        // complete, duration-validated stream wins; a slow provider must not hold
        // up a healthy one. Only this thread writes the winner to the cache.
        let expected = track.duration_ms.max(0);
        let deadline = Instant::now() + Duration::from_secs(16);
        let (tx, rx) = mpsc::channel();
        let mut outstanding = self.inner.lx.start_resolution(&track, tx.clone())?;
        let mut seen_urls = HashSet::new();
        let mut errors: Vec<String> = Vec::new();
        let mut preview_fallback: Option<(Vec<u8>, LxStream, i64, String)> = None;
        let mut timed_out = false;
        while outstanding > 0 {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                timed_out = true;
                break;
            }
            match rx.recv_timeout(remaining) {
                Ok(ResolveEvent::Provider(outcome)) => {
                    outstanding -= 1;
                    errors.extend(outcome.errors);
                    for stream in outcome.candidates {
                        // The same CDN URL can arrive from more than one backup.
                        if !seen_urls.insert(stream.url.clone()) {
                            continue;
                        }
                        outstanding += 1;
                        self.inner.lx.download_async(tx.clone(), stream);
                    }
                }
                Ok(ResolveEvent::Downloaded { stream, bytes, duration_ms: actual, ext }) => {
                    outstanding -= 1;
                    let is_preview = stream.preview_hint
                        || (expected >= 100_000 && actual > 0 && actual <= 80_000)
                        || (expected > 0 && actual > 0 && actual * 100 < expected * 65);
                    if is_preview {
                        if preview_fallback.is_none() {
                            preview_fallback = Some((bytes, stream, actual, ext));
                        }
                        continue;
                    }
                    return self.finish_lx_stream(&track, &key, bytes, stream, actual, ext, false, None);
                }
                Ok(ResolveEvent::DownloadFailed { stream, error }) => {
                    outstanding -= 1;
                    errors.push(format!(
                        "{}: {error}",
                        if stream.source_name.trim().is_empty() {
                            "未知音源"
                        } else {
                            stream.source_name.trim()
                        }
                    ));
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    timed_out = true;
                    break;
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
        }
        if timed_out {
            errors.push("部分音源响应超时（16 秒）".into());
        }
        // When primary LX providers fail or only yield a short trial clip,
        // continue searching Bilibili for a matching full-length audio stream.
        if !track.title.trim().is_empty() {
            match self.inner.bilibili.resolve_fallback(&track, None, Duration::from_secs(12)) {
                Ok(audio) => {
                    let notice = if preview_fallback.is_some() {
                        "原平台仅提供试听，已通过 B站获取完整音源".to_string()
                    } else {
                        "原平台暂无音源，已通过 B站获取音源".to_string()
                    };
                    return self.finish_bilibili_fallback(&track, &key, audio, notice);
                }
                Err(bili_err) => {
                    errors.push(format!("B站备用: {bili_err}"));
                }
            }
        }
        if let Some((bytes, stream, actual, ext)) = preview_fallback {
            let notice = format!(
                "当前音源仅提供试听片段（{}）",
                if stream.source_name.trim().is_empty() {
                    "未知音源"
                } else {
                    stream.source_name.trim()
                }
            );
            return self.finish_lx_stream(&track, &key, bytes, stream, actual, ext, true, Some(notice));
        }
        Err(format!(
            "音源解析失败{}",
            if errors.is_empty() {
                String::new()
            } else {
                format!("：{}", errors.join("；"))
            }
        ))
    }

    #[allow(clippy::too_many_arguments)]
    fn finish_lx_stream(
        &self,
        track: &Track,
        key: &str,
        bytes: Vec<u8>,
        stream: LxStream,
        actual_duration_ms: i64,
        ext: String,
        preview: bool,
        notice: Option<String>,
    ) -> Result<ResolveResponse, String> {
        let cache = &self.inner.cache;
        let path = cache.write_audio(key, &bytes, &ext)?;
        let peaks = waveform_for(cache, key, &path);
        let mut final_track = track.clone();
        let duration_ms = if actual_duration_ms > 0 {
            actual_duration_ms
        } else {
            final_track.duration_ms
        };
        if duration_ms > 0 {
            final_track.duration_ms = duration_ms;
        }
        final_track.preview = preview;
        let quality = if stream.quality.trim().is_empty() {
            "标准".to_string()
        } else {
            stream.quality.clone()
        };
        let meta = CachedAudioMeta {
            quality: quality.clone(),
            bitrate: stream.bitrate,
            duration_ms,
            format: ext.clone(),
            preview,
            notice: notice.clone().unwrap_or_default(),
            source_name: stream.source_name.clone(),
        };
        cache.save_audio_meta(key, &meta);
        Ok(ResolveResponse {
            track: final_track,
            local_path: path.to_string_lossy().to_string(),
            duration_ms,
            preview,
            quality,
            bitrate: stream.bitrate,
            format: ext,
            waveform: peaks,
            cached: false,
            notice,
        })
    }

    // ───────────────────────────── lyrics ─────────────────────────────

    /// Look up synced lyrics for a track (QQ Music → NetEase fallback), with a
    /// permanent on-disk cache for successful matches.
    pub fn fetch_lyrics(&self, input: &Track) -> Result<LyricsResult, String> {
        // Versioned cache key so upgrades to the lyric sources/parser do not get
        // masked by older line-only cached files.
        let key = format!("lyrics_v2:{}", input.key());
        if let Some(cached) = self.inner.cache.load_lyrics(&key) {
            return Ok(cached);
        }
        let result = crate::lyrics::fetch_lyrics(&self.inner.cover_client, input)?;
        if !result.lines.is_empty() {
            self.inner.cache.save_lyrics(&key, &result);
        }
        Ok(result)
    }

    // ───────────────────────────── covers ─────────────────────────────

    /// Download a cover (with platform Referer) into the cache and return its path.
    pub fn fetch_cover(&self, url: &str, _key: &str) -> Result<CoverResult, String> {
        let url = normalize_url(url);
        if url.is_empty() {
            return Err("封面地址为空".into());
        }
        if let Some(path) = self.inner.cache.find_cover(&url) {
            return Ok(CoverResult {
                path: path.to_string_lossy().to_string(),
            });
        }
        let mut req = self.inner.cover_client.get(&url).headers(header_map(&[
            ("Accept", "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"),
            ("Accept-Language", "zh-CN,zh;q=0.9"),
        ]));
        if let Some(referer) = referer_for_url(&url) {
            req = req.header(reqwest::header::REFERER, referer);
        }
        let resp = req.send().map_err(|e| format!("封面下载失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("封面下载 HTTP {}", status.as_u16()));
        }
        if let Some(len) = resp.content_length() {
            if len > 15 * 1024 * 1024 {
                return Err("封面文件过大".into());
            }
        }
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_string();
        let bytes = resp.bytes().map_err(|e| format!("封面读取失败: {e}"))?;
        let ext = sniff_image_ext(&bytes, &content_type);
        let path = self.inner.cache.write_cover(&url, &bytes, ext)?;
        Ok(CoverResult {
            path: path.to_string_lossy().to_string(),
        })
    }

    // ───────────────────────────── queue ─────────────────────────────

    pub fn queue_state(&self) -> QueueView {
        self.inner.queue.state()
    }

    pub fn queue_play(&self, tracks: Vec<Track>, start_index: usize) -> Result<QueueView, String> {
        self.inner.queue.play(tracks, start_index)
    }

    pub fn queue_enqueue(&self, track: Track) -> QueueView {
        self.inner.queue.enqueue(track)
    }

    pub fn queue_play_next(&self, track: Track) -> QueueView {
        self.inner.queue.play_next(track)
    }

    pub fn queue_jump(&self, index: usize) -> Result<QueueView, String> {
        self.inner.queue.jump(index)
    }

    pub fn queue_remove(&self, index: usize) -> Result<QueueView, String> {
        self.inner.queue.remove(index)
    }

    pub fn queue_move_upcoming(&self, from: usize, to: usize) -> Result<QueueView, String> {
        self.inner.queue.move_upcoming(from, to)
    }

    pub fn queue_next(&self, ended: bool) -> QueueView {
        self.inner.queue.next(ended)
    }

    pub fn queue_previous(&self) -> QueueView {
        self.inner.queue.previous()
    }

    pub fn queue_set_shuffle(&self, shuffle: bool) -> QueueView {
        self.inner.queue.set_shuffle(shuffle)
    }

    pub fn queue_set_repeat(&self, mode: &str) -> Result<QueueView, String> {
        self.inner.queue.set_repeat(mode)
    }

    pub fn queue_clear(&self) -> QueueView {
        self.inner.queue.clear()
    }

    // ───────────────────────────── library ─────────────────────────────

    pub fn library_state(&self) -> LibraryState {
        self.inner.library.state()
    }

    pub fn library_create_playlist(&self, name: &str) -> Result<Playlist, String> {
        self.inner.library.create_playlist(name)
    }

    pub fn library_delete_playlist(&self, id: &str) -> Result<String, String> {
        self.inner.library.delete_playlist(id)?;
        Ok(id.to_string())
    }

    pub fn library_rename_playlist(&self, id: &str, name: &str) -> Result<Playlist, String> {
        self.inner.library.rename_playlist(id, name)
    }

    pub fn library_add_tracks(&self, playlist_id: &str, tracks: Vec<Track>) -> Result<Playlist, String> {
        self.inner.library.add_tracks(playlist_id, tracks)
    }

    pub fn library_remove_track(&self, playlist_id: &str, track_key: &str) -> Result<Playlist, String> {
        self.inner.library.remove_track(playlist_id, track_key)
    }

    pub fn library_move_track(&self, playlist_id: &str, from: usize, to: usize) -> Result<Playlist, String> {
        self.inner.library.move_track(playlist_id, from, to)
    }

    pub fn library_toggle_favorite(&self, track: Track) -> Vec<Track> {
        self.inner.library.toggle_favorite(track)
    }

    pub fn library_record_play(&self, track: Track) -> Vec<Track> {
        self.inner.library.record_play(track)
    }

    pub(crate) fn library_add_playlist(&self, playlist: Playlist) -> Result<Playlist, String> {
        self.inner.library.add_playlist(playlist)
    }

    pub fn import_playlist(&self, req: &ImportRequest) -> Result<ImportResponse, String> {
        playlist::import_playlist(self, req)
    }

    /// First-launch content: seed two curated playlists (Bilibili + LX Music
    /// sources) when missing. Safe to call on every launch; a no-op once the
    /// library is bootstrapped.
    pub fn bootstrap(&self) -> LibraryState {
        let (need_bili, need_lx) = {
            let guard = self.inner.library.lock();
            if guard.bootstrapped {
                return guard.to_state();
            }
            let has_bili = guard.playlists.iter().any(|p| p.name == "华语流行 · 每日精选");
            let has_lx = guard
                .playlists
                .iter()
                .any(|p| p.name == "华语热歌 · 音乐源精选" || p.source == "netease");
            (!has_bili, !has_lx)
        };
        let queries = [
            "周杰伦 晴天",
            "周杰伦 夜曲",
            "林俊杰 江南",
            "陈奕迅 十年",
            "邓紫棋 光年之外",
            "五月天 倔强",
            "孙燕姿 遇见",
            "王菲 红豆",
        ];
        let mut new_playlists: Vec<Playlist> = Vec::new();
        if need_bili {
            let mut picked: Vec<Track> = Vec::new();
            std::thread::scope(|scope| {
                let handles: Vec<_> = queries
                    .iter()
                    .map(|q| {
                        scope.spawn(move || {
                            self.inner
                                .bilibili
                                .search(q, 6)
                                .ok()
                                .and_then(|tracks| pick_best_bilibili(tracks, q))
                        })
                    })
                    .collect();
                for handle in handles {
                    if let Ok(Some(track)) = handle.join() {
                        picked.push(track);
                    }
                }
            });
            picked.retain(|t| !t.title.is_empty());
            let mut seen = std::collections::HashSet::new();
            picked.retain(|t| seen.insert(t.key()));
            if !picked.is_empty() {
                new_playlists.push(Playlist {
                    id: String::new(),
                    name: "华语流行 · 每日精选".into(),
                    source: "bilibili".into(),
                    tracks: picked,
                    created_at: now_millis(),
                    note: None,
                });
            }
        }
        if need_lx {
            if let Some(playlist) = curated_lx_playlist(self, &queries) {
                new_playlists.push(playlist);
            }
        }
        let mut guard = self.inner.library.lock();
        if guard.bootstrapped {
            return guard.to_state();
        }
        for (i, mut p) in new_playlists.into_iter().enumerate() {
            if guard.playlists.iter().any(|existing| existing.name == p.name) {
                continue;
            }
            p.id = format!("pl_boot_{:x}_{i}", now_millis());
            guard.playlists.push(p);
        }
        let has_bili_seed = guard.playlists.iter().any(|p| p.name == "华语流行 · 每日精选");
        let has_lx_seed = guard
            .playlists
            .iter()
            .any(|p| p.name == "华语热歌 · 音乐源精选" || p.source == "netease");
        let seeds_ok = (!need_bili || has_bili_seed) && (!need_lx || has_lx_seed);
        if !guard.playlists.is_empty() && seeds_ok {
            guard.bootstrapped = true;
            self.inner.library.request_save();
        }
        guard.to_state()
    }

    /// Warm Bilibili WBI keys (LX platform APIs are stateless).
    pub fn warmup(&self) -> Result<(), String> {
        let mut errs: Vec<String> = Vec::new();
        std::thread::scope(|scope| {
            let b = scope.spawn(|| self.inner.bilibili.warmup());
            let l = scope.spawn(|| self.inner.lx.warmup());
            match b.join() {
                Ok(Ok(())) => {}
                Ok(Err(e)) => errs.push(format!("bilibili: {e}")),
                Err(_) => errs.push("bilibili: warmup panicked".into()),
            }
            match l.join() {
                Ok(Ok(())) => {}
                Ok(Err(e)) => errs.push(format!("lx: {e}")),
                Err(_) => errs.push("lx: warmup panicked".into()),
            }
        });
        if errs.len() >= 2 {
            Err(errs.join("; "))
        } else {
            Ok(())
        }
    }

    // ───────────────────────────── cache / waveform ─────────────────────────────

    pub fn cache_stats(&self) -> CacheStats {
        self.inner.cache.stats()
    }

    pub fn cache_clear(&self, what: &str) -> CacheStats {
        self.inner.cache.clear(what);
        self.inner.cache.stats()
    }

    pub fn waveform(&self, path: &str, key: Option<&str>) -> Result<WaveformResult, String> {
        let p = Path::new(path);
        if !p.is_file() {
            return Err("音频文件不存在".into());
        }
        if let Some(k) = key {
            if let Some(peaks) = self.inner.cache.load_waveform(k) {
                return Ok(WaveformResult { peaks });
            }
        }
        let peaks = compute_peaks(p, WAVEFORM_BUCKETS)?;
        if let Some(k) = key {
            self.inner.cache.save_waveform(k, &peaks);
        }
        Ok(WaveformResult { peaks })
    }
}

fn normalize_source(source: &str) -> String {
    match source.trim().to_lowercase().as_str() {
        "bili" | "b站" | "bilibili" => "bilibili".into(),
        "netease" | "wy" | "网易云" | "网易云音乐" => "netease".into(),
        "qq" | "qq音乐" | "tx" => "qq".into(),
        "kugou" | "kg" | "酷狗" | "酷狗音乐" => "kugou".into(),
        "kuwo" | "kw" | "酷我" | "酷我音乐" => "kuwo".into(),
        "migu" | "mg" | "咪咕" | "咪咕音乐" => "migu".into(),
        "local" | "file" | "本地" => "local".into(),
        other => other.to_string(),
    }
}

fn waveform_for(cache: &Cache, key: &str, path: &Path) -> Option<Vec<f32>> {
    if let Some(peaks) = cache.load_waveform(key) {
        return Some(peaks);
    }
    match compute_peaks(path, WAVEFORM_BUCKETS) {
        Ok(peaks) => {
            cache.save_waveform(key, &peaks);
            Some(peaks)
        }
        Err(_) => None,
    }
}

fn file_ext(path: &Path, fallback: &str) -> String {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_lowercase())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| fallback.to_string())
}

// ═══════════════════════════════ C ABI ═══════════════════════════════

/// Opaque handle exposed to Swift.
pub struct AuraCore {
    core: Core,
}

#[derive(Serialize)]
struct Envelope<T: Serialize> {
    ok: bool,
    data: Option<T>,
    error: Option<String>,
}

#[derive(Serialize)]
struct VersionData {
    name: &'static str,
    version: &'static str,
}

fn encode_envelope<T: Serialize>(result: Result<T, String>) -> *mut c_char {
    let envelope = match result {
        Ok(data) => Envelope {
            ok: true,
            data: Some(data),
            error: None,
        },
        Err(error) => Envelope::<T> {
            ok: false,
            data: None,
            error: Some(error),
        },
    };
    let json = serde_json::to_string(&envelope).unwrap_or_else(|e| {
        format!("{{\"ok\":false,\"data\":null,\"error\":\"serialize error: {e}\"}}")
    });
    let safe = json.replace('\0', " ");
    CString::new(safe)
        .map(|c| c.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

fn respond<T: Serialize, F: FnOnce() -> Result<T, String>>(f: F) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => encode_envelope(result),
        Err(payload) => {
            let msg = if let Some(s) = payload.downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = payload.downcast_ref::<String>() {
                s.clone()
            } else {
                "unknown panic".to_string()
            };
            encode_envelope::<T>(Err(format!("AuraCore 内部错误: {msg}")))
        }
    }
}

fn with_core<T: Serialize, F: FnOnce(&Core) -> Result<T, String>>(
    core: *mut AuraCore,
    f: F,
) -> *mut c_char {
    if core.is_null() {
        return encode_envelope::<T>(Err("AuraCore 句柄为空".into()));
    }
    respond(|| {
        let c = unsafe { &*core };
        f(&c.core)
    })
}

fn arg(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err("参数为空指针".into());
    }
    let s = unsafe { CStr::from_ptr(ptr) };
    Ok(s.to_string_lossy().into_owned())
}

fn parse_json<T: DeserializeOwned>(ptr: *const c_char, name: &str) -> Result<T, String> {
    let raw = arg(ptr)?;
    serde_json::from_str::<T>(&raw).map_err(|e| format!("{name} JSON 解析失败: {e}"))
}

#[no_mangle]
pub extern "C" fn aura_version() -> *mut c_char {
    respond(|| {
        Ok(VersionData {
            name: "opus-core",
            version: Core::version(),
        })
    })
}

#[no_mangle]
pub extern "C" fn aura_string_free(s: *mut c_char) {
    if !s.is_null() {
        unsafe {
            let _ = CString::from_raw(s);
        }
    }
}

#[no_mangle]
pub extern "C" fn aura_core_new(config_dir: *const c_char) -> *mut AuraCore {
    let dir = arg(config_dir)
        .ok()
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
            PathBuf::from(home).join("Library/Application Support/AuraMusic")
        });
    let core = Core::new(dir);
    Box::into_raw(Box::new(AuraCore { core }))
}

#[no_mangle]
pub extern "C" fn aura_core_free(core: *mut AuraCore) {
    if !core.is_null() {
        unsafe {
            let _ = Box::from_raw(core);
        }
    }
}

#[no_mangle]
pub extern "C" fn aura_search(core: *mut AuraCore, source: *const c_char, query: *const c_char, limit: c_int) -> *mut c_char {
    with_core(core, |c| {
        let source = arg(source)?;
        let query = arg(query)?;
        c.search(&source, &query, limit.max(1) as u32)
    })
}

#[no_mangle]
pub extern "C" fn aura_resolve(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        c.resolve(&track)
    })
}

#[no_mangle]
pub extern "C" fn aura_fetch_cover(core: *mut AuraCore, url: *const c_char, key: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let url = arg(url)?;
        let key = arg(key).unwrap_or_default();
        c.fetch_cover(&url, &key)
    })
}

#[no_mangle]
pub extern "C" fn aura_fetch_lyrics(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        c.fetch_lyrics(&track)
    })
}

#[no_mangle]
pub extern "C" fn aura_waveform(core: *mut AuraCore, path: *const c_char, key: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let path = arg(path)?;
        let key = arg(key).ok().filter(|s| !s.is_empty());
        c.waveform(&path, key.as_deref())
    })
}

// ── queue ──

#[no_mangle]
pub extern "C" fn aura_queue_state(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.queue_state()))
}

#[no_mangle]
pub extern "C" fn aura_queue_play(core: *mut AuraCore, tracks_json: *const c_char, start_index: c_int) -> *mut c_char {
    with_core(core, |c| {
        let tracks: Vec<Track> = parse_json(tracks_json, "tracks")?;
        c.queue_play(tracks, start_index.max(0) as usize)
    })
}

#[no_mangle]
pub extern "C" fn aura_queue_enqueue(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        Ok(c.queue_enqueue(track))
    })
}

#[no_mangle]
pub extern "C" fn aura_queue_play_next(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        Ok(c.queue_play_next(track))
    })
}

#[no_mangle]
pub extern "C" fn aura_queue_jump(core: *mut AuraCore, index: c_int) -> *mut c_char {
    with_core(core, |c| c.queue_jump(index.max(0) as usize))
}

#[no_mangle]
pub extern "C" fn aura_queue_remove(core: *mut AuraCore, index: c_int) -> *mut c_char {
    with_core(core, |c| c.queue_remove(index.max(0) as usize))
}

#[no_mangle]
pub extern "C" fn aura_queue_move_upcoming(core: *mut AuraCore, from: c_int, to: c_int) -> *mut c_char {
    with_core(core, |c| c.queue_move_upcoming(from.max(0) as usize, to.max(0) as usize))
}

#[no_mangle]
pub extern "C" fn aura_queue_next(core: *mut AuraCore, ended: c_int) -> *mut c_char {
    with_core(core, |c| Ok(c.queue_next(ended != 0)))
}

#[no_mangle]
pub extern "C" fn aura_queue_previous(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.queue_previous()))
}

#[no_mangle]
pub extern "C" fn aura_queue_set_shuffle(core: *mut AuraCore, shuffle: c_int) -> *mut c_char {
    with_core(core, |c| Ok(c.queue_set_shuffle(shuffle != 0)))
}

#[no_mangle]
pub extern "C" fn aura_queue_set_repeat(core: *mut AuraCore, mode: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let mode = arg(mode)?;
        c.queue_set_repeat(&mode)
    })
}

#[no_mangle]
pub extern "C" fn aura_queue_clear(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.queue_clear()))
}

// ── library ──

#[no_mangle]
pub extern "C" fn aura_library_state(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.library_state()))
}

#[no_mangle]
pub extern "C" fn aura_library_create_playlist(core: *mut AuraCore, name: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let name = arg(name)?;
        c.library_create_playlist(&name)
    })
}

#[no_mangle]
pub extern "C" fn aura_library_delete_playlist(core: *mut AuraCore, id: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let id = arg(id)?;
        c.library_delete_playlist(&id).map(|id| serde_json::json!({ "id": id }))
    })
}

#[no_mangle]
pub extern "C" fn aura_library_rename_playlist(core: *mut AuraCore, id: *const c_char, name: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let id = arg(id)?;
        let name = arg(name)?;
        c.library_rename_playlist(&id, &name)
    })
}

#[no_mangle]
pub extern "C" fn aura_library_add_tracks(core: *mut AuraCore, playlist_id: *const c_char, tracks_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let id = arg(playlist_id)?;
        let tracks: Vec<Track> = parse_json(tracks_json, "tracks")?;
        c.library_add_tracks(&id, tracks)
    })
}

#[no_mangle]
pub extern "C" fn aura_library_remove_track(core: *mut AuraCore, playlist_id: *const c_char, track_key: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let id = arg(playlist_id)?;
        let key = arg(track_key)?;
        c.library_remove_track(&id, &key)
    })
}

#[no_mangle]
pub extern "C" fn aura_library_move_track(core: *mut AuraCore, playlist_id: *const c_char, from: c_int, to: c_int) -> *mut c_char {
    with_core(core, |c| {
        let id = arg(playlist_id)?;
        c.library_move_track(&id, from.max(0) as usize, to.max(0) as usize)
    })
}

#[no_mangle]
pub extern "C" fn aura_library_toggle_favorite(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        let favorites = c.library_toggle_favorite(track);
        Ok(serde_json::json!({ "favorites": favorites }))
    })
}

#[no_mangle]
pub extern "C" fn aura_library_record_play(core: *mut AuraCore, track_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let track: Track = parse_json(track_json, "track")?;
        let recent = c.library_record_play(track);
        Ok(serde_json::json!({ "recent": recent }))
    })
}

#[no_mangle]
pub extern "C" fn aura_import_playlist(core: *mut AuraCore, request_json: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let req: ImportRequest = parse_json(request_json, "import request")?;
        c.import_playlist(&req)
    })
}

#[no_mangle]
pub extern "C" fn aura_bootstrap(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.bootstrap()))
}

#[no_mangle]
pub extern "C" fn aura_warmup(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| c.warmup().map(|_| serde_json::json!({"warm": true})))
}

#[no_mangle]
pub extern "C" fn aura_cache_stats(core: *mut AuraCore) -> *mut c_char {
    with_core(core, |c| Ok(c.cache_stats()))
}

#[no_mangle]
pub extern "C" fn aura_cache_clear(core: *mut AuraCore, what: *const c_char) -> *mut c_char {
    with_core(core, |c| {
        let what = arg(what)?;
        Ok(c.cache_clear(&what))
    })
}

#[cfg(test)]
mod resolve_tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Barrier;

    #[test]
    fn concurrent_callers_share_one_resolution_and_later_callers_can_retry() {
        let slots: Arc<Mutex<HashMap<String, Arc<Flight<String>>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let calls = Arc::new(AtomicUsize::new(0));
        let barrier = Arc::new(Barrier::new(4));
        let mut workers = Vec::new();
        for _ in 0..4 {
            let slots = Arc::clone(&slots);
            let calls = Arc::clone(&calls);
            let barrier = Arc::clone(&barrier);
            workers.push(std::thread::spawn(move || {
                barrier.wait();
                single_flight(&slots, "qq:mid".into(), || {
                    calls.fetch_add(1, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(120));
                    "resolved".to_string()
                })
            }));
        }
        for worker in workers {
            assert_eq!(worker.join().unwrap(), "resolved");
        }
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert!(slots.lock().unwrap().is_empty());
        assert_eq!(
            single_flight(&slots, "qq:mid".into(), || {
                calls.fetch_add(1, Ordering::SeqCst);
                "retried".to_string()
            }),
            "retried"
        );
        assert_eq!(calls.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn bilibili_cache_hit_serves_offline_without_network() {
        let dir = std::env::temp_dir().join(format!("aura_bili_cache_test_{}", now_millis()));
        let core = Core::new(dir.clone());
        let track = Track {
            id: "BV1offline0000".into(),
            source: "bilibili".into(),
            title: "缓存测试曲目".into(),
            artist: "测试艺人".into(),
            album: String::new(),
            duration_ms: 180_000,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        };
        let mut fake_mp3 = b"ID3\x04\x00\x00\x00\x00\x00\x00".to_vec();
        fake_mp3.resize(4096, 0);
        let key = track.key();
        core.inner.cache.write_audio(&key, &fake_mp3, "mp3").unwrap();
        core.inner.cache.save_audio_meta(
            &key,
            &CachedAudioMeta {
                quality: "192 kbps".into(),
                bitrate: Some(192_000),
                duration_ms: 181_000,
                format: "mp3".into(),
                preview: false,
                notice: String::new(),
                source_name: "B站·BV1offline0000".into(),
            },
        );
        let resolved = core.resolve(&track).unwrap();
        assert!(resolved.cached);
        assert_eq!(resolved.quality, "192 kbps");
        assert_eq!(resolved.duration_ms, 181_000);
        assert_eq!(resolved.track.key(), key);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[allow(dead_code)]
fn _unused_helpers() {
    let _ = hash_hex("");
    let _ = now_secs();
    let _ = atomic_write;
}

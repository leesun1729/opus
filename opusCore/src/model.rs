use serde::{Deserialize, Serialize};

/// Maximum number of tracks imported from one external link or text list.
pub const MAX_IMPORT_TRACKS: usize = 2000;

/// A playable item. `source` is one of `bilibili`, `netease`, `qq`, `kugou`,
/// `kuwo`, `migu` or `local`.
/// `id` is the platform-native id (BV id / optional `BV:cid`, NetEase song id,
/// QQ songmid, Kugou file hash, Kuwo rid, Migu copyrightId) or the absolute file
/// path for local files. `extra` carries optional platform-specific hints
/// (QQ `strMediaMid`, Kugou `album_id`, …).
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Track {
    pub id: String,
    pub source: String,
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: String,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub cover_url: String,
    /// Local file path for `local` tracks, otherwise `None`.
    #[serde(default)]
    pub local_path: Option<String>,
    /// Cached cover file on disk (extracted from local tags or downloaded by core).
    #[serde(default)]
    pub artwork_path: Option<String>,
    /// True when the resolvable audio is a preview / audition clip.
    #[serde(default)]
    pub preview: bool,
    #[serde(default)]
    pub play_count: Option<i64>,
    /// Optional platform-specific playback hint (kept opaque to the UI).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extra: Option<String>,
}

impl Track {
    pub fn key(&self) -> String {
        format!("{}:{}", self.source, self.id)
    }

    /// Some platforms (e.g. Bilibili search) return relative or protocol-less URLs.
    pub fn normalized_cover(&self) -> String {
        normalize_url(&self.cover_url)
    }
}

pub fn normalize_url(url: &str) -> String {
    let u = url.trim();
    if u.starts_with("//") {
        format!("https:{u}")
    } else if u.starts_with("http://") {
        format!("https://{}", &u[7..])
    } else {
        u.to_string()
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SearchResponse {
    pub source: String,
    pub query: String,
    pub tracks: Vec<Track>,
    #[serde(default)]
    pub notice: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ResolveResponse {
    pub track: Track,
    pub local_path: String,
    pub duration_ms: i64,
    pub preview: bool,
    pub quality: String,
    #[serde(default)]
    pub bitrate: Option<i64>,
    pub format: String,
    #[serde(default)]
    pub waveform: Option<Vec<f32>>,
    #[serde(default)]
    pub cached: bool,
    #[serde(default)]
    pub notice: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct LyricWord {
    /// Absolute onset and end, in milliseconds from the start of the track.
    pub start_ms: i64,
    pub end_ms: i64,
    pub text: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct LyricLine {
    pub time_ms: i64,
    #[serde(default)]
    pub end_ms: Option<i64>,
    pub text: String,
    #[serde(default)]
    pub translation: Option<String>,
    /// Word/syllable timing when the provider supplies a karaoke timeline.
    /// Empty means that only the line onset is known; clients must not mistake
    /// an invented split for timing supplied by the recording.
    #[serde(default)]
    pub words: Vec<LyricWord>,
    /// Romanization / phonetic transcription line, if supplied by the source.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub romanization: Option<String>,
    /// True for background vocal lines (`x-bg` or bracketed YRC convention).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub is_bg: Option<bool>,
    /// True for duet lines aligned to the opposite side (from TTML `ttm:agent`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub is_duet: Option<bool>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct LyricsResult {
    #[serde(default)]
    pub lines: Vec<LyricLine>,
    #[serde(default)]
    pub synced: bool,
    #[serde(default)]
    pub source: String,
    #[serde(default)]
    pub notice: Option<String>,
    #[serde(default)]
    pub matched_title: Option<String>,
    #[serde(default)]
    pub matched_artist: Option<String>,
}

impl LyricsResult {
    pub fn empty(notice: Option<String>) -> Self {
        LyricsResult {
            lines: Vec::new(),
            synced: false,
            source: String::new(),
            notice,
            matched_title: None,
            matched_artist: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub source: String,
    #[serde(default)]
    pub tracks: Vec<Track>,
    #[serde(default)]
    pub created_at: i64,
    /// Optional import summary (source count, dedup/missed breakdown) shown in UI.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
pub struct LibraryState {
    #[serde(default)]
    pub playlists: Vec<Playlist>,
    #[serde(default)]
    pub favorites: Vec<Track>,
    #[serde(default)]
    pub recent: Vec<Track>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct QueueView {
    pub tracks: Vec<Track>,
    pub current: Option<Track>,
    pub current_index: Option<usize>,
    /// Derived on the Swift side from `tracks` + `up_next_indices` to avoid
    /// sending the same track list twice over FFI.
    #[serde(default, skip_serializing)]
    pub up_next: Vec<Track>,
    /// Track indices (into `tracks`) parallel to `up_next`.
    pub up_next_indices: Vec<usize>,
    pub shuffle: bool,
    /// `off` | `all` | `one`
    pub repeat_mode: String,
    /// True when `next()` reached the end with repeat off.
    pub at_end: bool,
    pub total: usize,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ImportRequest {
    /// `file` | `text` | `link`
    pub mode: String,
    pub payload: String,
    #[serde(default)]
    pub source: Option<String>,
    #[serde(default)]
    pub name: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ImportResponse {
    pub playlist: Playlist,
    #[serde(default)]
    pub missed: Vec<String>,
    #[serde(default)]
    pub notice: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CacheStats {
    pub audio_bytes: u64,
    pub audio_files: usize,
    pub cover_bytes: u64,
    pub cover_files: usize,
    pub cache_dir: String,
    pub audio_dir: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CoverResult {
    pub path: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct WaveformResult {
    pub peaks: Vec<f32>,
}

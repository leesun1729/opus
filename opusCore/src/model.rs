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
    /// Optional cloud/imported playlist cover image URL.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover_url: Option<String>,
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

// ───────────────────── Accounts & Discovery ─────────────────────

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct AccountProfile {
    pub platform: String,
    pub user_id: String,
    pub nickname: String,
    #[serde(default)]
    pub avatar_url: String,
    #[serde(default)]
    pub signature: String,
    #[serde(default)]
    pub vip_label: String,
    #[serde(default)]
    pub level: i32,
    #[serde(default)]
    pub playlist_count: usize,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct AccountsState {
    #[serde(default)]
    pub netease: Option<AccountProfile>,
    #[serde(default)]
    pub kugou: Option<AccountProfile>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct QrLoginStart {
    pub platform: String,
    pub key: String,
    pub qr_url: String,
    #[serde(default)]
    pub qr_image_url: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct QrLoginPoll {
    pub platform: String,
    /// One of `"waiting"`, `"scanned"`, `"authorized"`, `"expired"`.
    pub status: String,
    #[serde(default)]
    pub message: String,
    #[serde(default)]
    pub nickname: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub profile: Option<AccountProfile>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct RemotePlaylistSummary {
    pub id: String,
    pub source: String,
    pub name: String,
    #[serde(default)]
    pub creator: String,
    #[serde(default)]
    pub cover_url: String,
    #[serde(default)]
    pub track_count: usize,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub is_user_owned: bool,
    #[serde(default)]
    pub is_favorites: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RemotePlaylistDetail {
    pub playlist: RemotePlaylistSummary,
    pub tracks: Vec<Track>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct DiscoveryFeed {
    #[serde(default)]
    pub daily_songs: Vec<Track>,
    #[serde(default)]
    pub radar_songs: Vec<Track>,
    #[serde(default)]
    pub recommended_songs: Vec<Track>,
    #[serde(default)]
    pub recommended_playlists: Vec<RemotePlaylistSummary>,
    #[serde(default)]
    pub netease_playlists: Vec<RemotePlaylistSummary>,
    #[serde(default)]
    pub kugou_playlists: Vec<RemotePlaylistSummary>,
    #[serde(default)]
    pub notice: Option<String>,
}

/// Cross-source hints packed transparently into `Track.extra` as JSON.
/// Backward-compatible with legacy plain-string `extra` (QQ `strMediaMid`,
/// Kugou `album_id`), which maps to `raw`.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct TrackHints {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub raw: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub qq_mid: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ncm_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bili_bvid: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bili_hires: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub amll_file: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub has_amll: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub clean_meta: Option<bool>,
}

impl TrackHints {
    pub fn parse(extra: Option<&str>) -> Self {
        let Some(s) = extra.map(str::trim).filter(|s| !s.is_empty()) else {
            return Self::default();
        };
        if s.starts_with('{') {
            if let Ok(parsed) = serde_json::from_str::<TrackHints>(s) {
                return parsed;
            }
        }
        Self {
            raw: Some(s.to_string()),
            ..Self::default()
        }
    }

    pub fn is_empty(&self) -> bool {
        self.raw.is_none()
            && self.qq_mid.is_none()
            && self.ncm_id.is_none()
            && self.bili_bvid.is_none()
            && self.bili_hires.is_none()
            && self.amll_file.is_none()
            && self.has_amll.is_none()
            && self.clean_meta.is_none()
    }

    pub fn encode(&self) -> Option<String> {
        if self.is_empty() {
            return None;
        }
        if self.qq_mid.is_none()
            && self.ncm_id.is_none()
            && self.bili_bvid.is_none()
            && self.bili_hires.is_none()
            && self.amll_file.is_none()
            && self.has_amll.is_none()
            && self.clean_meta.is_none()
        {
            return self.raw.clone();
        }
        serde_json::to_string(self).ok()
    }
}

/// Fold Unicode mathematical bold/italic/sans-serif/fullwidth ASCII characters
/// (e.g. `𝐇𝐢-𝐑𝐞𝐬`, `Ｈｉ－Ｒｅｓ`, `ＦＬＡＣ`, `４Ｋ`) into plain ASCII so quality
/// tags and noisy video titles parse consistently.
pub fn fold_styled_ascii(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        let cp = ch as u32;
        let mapped = match cp {
            // Fullwidth ASCII variants U+FF01..=U+FF5E
            0xFF01..=0xFF5E => char::from_u32(cp - 0xFF01 + 0x21),
            // Mathematical Alphanumeric Symbols (Bold / Italic / Sans / Mono, etc.)
            0x1D400..=0x1D419 => char::from_u32(cp - 0x1D400 + 'A' as u32),
            0x1D41A..=0x1D433 => char::from_u32(cp - 0x1D41A + 'a' as u32),
            0x1D434..=0x1D44D => char::from_u32(cp - 0x1D434 + 'A' as u32),
            0x1D44E..=0x1D467 => char::from_u32(cp - 0x1D44E + 'a' as u32),
            0x1D468..=0x1D481 => char::from_u32(cp - 0x1D468 + 'A' as u32),
            0x1D482..=0x1D49B => char::from_u32(cp - 0x1D482 + 'a' as u32),
            0x1D5A0..=0x1D5B9 => char::from_u32(cp - 0x1D5A0 + 'A' as u32),
            0x1D5BA..=0x1D5D3 => char::from_u32(cp - 0x1D5BA + 'a' as u32),
            0x1D5D4..=0x1D5ED => char::from_u32(cp - 0x1D5D4 + 'A' as u32),
            0x1D5EE..=0x1D607 => char::from_u32(cp - 0x1D5EE + 'a' as u32),
            0x1D608..=0x1D621 => char::from_u32(cp - 0x1D608 + 'A' as u32),
            0x1D622..=0x1D63B => char::from_u32(cp - 0x1D622 + 'a' as u32),
            0x1D63C..=0x1D655 => char::from_u32(cp - 0x1D63C + 'A' as u32),
            0x1D656..=0x1D66F => char::from_u32(cp - 0x1D656 + 'a' as u32),
            0x1D670..=0x1D689 => char::from_u32(cp - 0x1D670 + 'A' as u32),
            0x1D68A..=0x1D6A3 => char::from_u32(cp - 0x1D68A + 'a' as u32),
            0x1D7CE..=0x1D7D7 => char::from_u32(cp - 0x1D7CE + '0' as u32),
            0x1D7D8..=0x1D7E1 => char::from_u32(cp - 0x1D7D8 + '0' as u32),
            0x1D7E2..=0x1D7EB => char::from_u32(cp - 0x1D7E2 + '0' as u32),
            0x1D7EC..=0x1D7F5 => char::from_u32(cp - 0x1D7EC + '0' as u32),
            0x1D7F6..=0x1D7FF => char::from_u32(cp - 0x1D7F6 + '0' as u32),
            _ => None,
        };
        out.push(mapped.unwrap_or(ch));
    }
    out
}

/// Detect whether a title advertises Hi-Res / lossless / audiophile quality
/// (e.g. `【𝐇𝐢-𝐑𝐞𝐬无损音质】`, `[FLAC]`, `24bit/96kHz`, `无损母带`).
pub fn has_hires_or_lossless_tag(title: &str) -> bool {
    let lower = fold_styled_ascii(title).to_lowercase();
    const TAGS: &[&str] = &[
        "hi-res", "hires", "hi res", "无损", "flac", "母带", "24bit", "24-bit",
        "96khz", "48khz", "192khz", "dsd", "hifi", "hi-fi", "杜比", "全景声",
        "高音质", "cd音质", "sq音质", "hr音质", "alac", "wav",
    ];
    TAGS.iter().any(|t| lower.contains(t))
}

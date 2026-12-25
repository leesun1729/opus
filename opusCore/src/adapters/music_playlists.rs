//! Read-only playlist link adapters for mainstream Chinese music platforms
//! (网易云音乐 / QQ音乐 / 酷狗音乐).
//!
//! These adapters read the public metadata (name, cover, song list) of a
//! playlist link. Each song carries its platform-native playback id so the
//! importer can turn it into an LX-source track directly.

use std::collections::{HashMap, HashSet};

use reqwest::blocking::Client;
use serde_json::{json, Value};

use crate::cache::{now_millis, now_secs};
use crate::http::{
    browser_json_headers, build_client, decode_entities, header_map, strip_html, val_i64, val_str,
};
use crate::model::normalize_url;

/// Upper bound of songs read from one external playlist.
pub const MAX_EXTERNAL_TRACKS: usize = crate::model::MAX_IMPORT_TRACKS;

/// Public salt used by Kugou concept-version / public collection endpoints.
const KUGOU_PUBLIC_SALT: &str = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt";

const UA_MOBILE: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1";
const UA_KUGOU_ANDROID: &str = "Android712-AndroidPhone-11209-201-0-singer_song_stick-wifi";
const KUGOU_SALT: &str = "OIlwieks28dk2k092lksi2UIkp";
const KUGOU_MID: &str = "0123456789abcdef0123456789abcdef";

#[derive(Clone, Debug, PartialEq)]
pub struct ExternalSong {
    /// Platform-native playback id (NetEase song id, QQ songmid, Kugou hash).
    pub id: String,
    /// Optional playback hint (QQ `strMediaMid`, Kugou `album_id`).
    pub extra: Option<String>,
    pub cover_url: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: i64,
}

#[derive(Clone, Debug)]
pub struct ExternalPlaylist {
    /// `netease` / `qq` / `kugou`
    pub platform: &'static str,
    pub platform_label: &'static str,
    pub name: String,
    pub creator: String,
    pub cover_url: String,
    pub description: String,
    pub total: usize,
    pub songs: Vec<ExternalSong>,
    pub truncated: bool,
    /// Human-readable explanation of count differences (unavailable songs,
    /// failed pages, or platform limits) surfaced to the import UI.
    pub detail_note: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum NeteaseTarget {
    Playlist(String),
    Song(String),
}

// ───────────────────────────── URL detection / parsing ─────────────────────────────

/// Pull the first `http(s)://…` token out of raw input or share text.
pub fn extract_first_url(raw: &str) -> Option<String> {
    let re = regex::Regex::new(r"(?i)https?://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+").ok()?;
    let m = re.find(raw)?;
    let token = m.as_str();
    let trimmed = token.trim_end_matches(|c: char| {
        matches!(
            c,
            '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']' | '}' | '>' | '"' | '\'' | '，' | '。' | '；' | '：' | '！' | '？' | '）' | '】' | '》' | '」' | '』' | '”' | '’' | '、'
        )
    });
    if trimmed.len() > 8 {
        Some(trimmed.to_string())
    } else {
        None
    }
}

/// Which external music platform a URL belongs to.
pub fn platform_for_url(url: &str) -> Option<&'static str> {
    let u = url.to_lowercase();
    if u.contains("163cn.tv") || u.contains("music.163.com") {
        return Some("netease");
    }
    if u.contains("y.qq.com")
        || u.contains("i.y.qq.com")
        || u.contains("c6.y.qq.com")
        || (u.contains("qq.com") && (u.contains("taoge") || u.contains("disstid") || u.contains("/playlist")))
    {
        return Some("qq");
    }
    if u.contains("kugou.com") {
        return Some("kugou");
    }
    None
}

/// Known share-shortener hosts that must be resolved with a redirect first.
pub fn is_short_link(url: &str) -> bool {
    let u = url.to_lowercase();
    u.contains("163cn.tv")
        || u.contains("c6.y.qq.com")
        || u.contains("t1.kugou.com")
        || u.contains("m.kugou.com/share")
        || u.contains("url.cn")
        || u.contains("dwz.cn")
}

fn regex_capture(input: &str, pattern: &str) -> Option<String> {
    let re = regex::Regex::new(pattern).ok()?;
    re.captures(input).map(|c| c.get(1).unwrap().as_str().to_string())
}

pub fn parse_netease_link(url: &str) -> Option<NeteaseTarget> {
    let lower = url.to_lowercase();
    if !(lower.contains("music.163.com") || lower.contains("163cn.tv")) {
        return None;
    }
    if let Some(id) = regex_capture(url, r"/playlist/(\d+)") {
        return Some(NeteaseTarget::Playlist(id));
    }
    if let Some(id) = regex_capture(url, r"/song/(\d+)") {
        return Some(NeteaseTarget::Song(id));
    }
    if let Some(id) = regex_capture(url, r"[?&#]id=(\d+)") {
        let lower_path = lower.split('?').next().unwrap_or("").to_string();
        if lower_path.contains("/song") || lower.contains("type=song") {
            return Some(NeteaseTarget::Song(id));
        }
        return Some(NeteaseTarget::Playlist(id));
    }
    None
}

pub fn parse_qq_link(url: &str) -> Option<String> {
    let lower = url.to_lowercase();
    if !lower.contains("qq.com") {
        return None;
    }
    for pattern in [r"/playlist/(\d+)", r"[?&#]id=(\d+)", r"[?&#]disstid=(\d+)"] {
        if let Some(id) = regex_capture(url, pattern) {
            if (5..=16).contains(&id.len()) {
                return Some(id);
            }
        }
    }
    None
}

pub fn parse_kugou_link(url: &str) -> Option<String> {
    let lower = url.to_lowercase();
    if !lower.contains("kugou.com") {
        return None;
    }
    for pattern in [
        r"[?&#](?:global_specialid|global_collection_id)=(collection_\d+_\d+_\d+_\d+)",
        r"/songlist/(gcid_[0-9A-Za-z]+)",
        r"[?&#]src_cid=(gcid_[0-9A-Za-z]+)",
        r"[?&#]global_collection_id=(gcid_[0-9A-Za-z]+)",
        r"/special/single/([0-9A-Za-z]+)",
        r"/plist/list/([0-9A-Za-z]+)",
        r"[?&#]specialid=(\d+)",
    ] {
        if let Some(id) = regex_capture(url, pattern) {
            return Some(id);
        }
    }
    // Share texts often carry a bare `src_cid=3zu0...` without the `gcid_` prefix.
    if let Some(raw) = regex_capture(url, r"[?&#]src_cid=([0-9A-Za-z]+)") {
        if raw.starts_with("gcid_") {
            return Some(raw);
        }
        if raw.chars().all(|c| c.is_ascii_digit()) && raw.len() <= 12 {
            return Some(raw);
        }
        return Some(format!("gcid_{raw}"));
    }
    None
}

/// Kugou search results use `"歌手 - 歌名"`; return `(title, artist)`.
pub fn split_song_filename(filename: &str) -> (String, String) {
    let name = filename.trim();
    if let Some((artist, title)) = name.split_once(" - ") {
        let title = title.trim();
        if !title.is_empty() {
            return (title.to_string(), artist.trim().to_string());
        }
    }
    (name.to_string(), String::new())
}

/// Parse the first JSON value following `marker` inside embedded JS.
fn extract_json_value_after(text: &str, marker: &str) -> Option<Value> {
    let start = text.find(marker)?;
    let rest = text[start + marker.len()..].trim_start();
    serde_json::Deserializer::from_str(rest).into_iter::<Value>().next()?.ok()
}

fn clean_description(raw: &str) -> String {
    let expanded = decode_entities(raw);
    let stripped = strip_html(&expanded);
    let collapsed = stripped
        .chars()
        .map(|c| if c == '\n' || c == '\r' || c == '\t' { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    collapsed.chars().take(180).collect::<String>().trim().to_string()
}

// ───────────────────────────── HTTP adapter ─────────────────────────────

pub struct MusicPlaylists {
    client: Client,
}

impl MusicPlaylists {
    pub fn new() -> Self {
        MusicPlaylists {
            client: build_client(25, true),
        }
    }

    /// Read playlist / song metadata for a supported platform URL.
    pub fn fetch(&self, url: &str) -> Result<ExternalPlaylist, String> {
        let url = url.trim();
        let lower = url.to_lowercase();
        if let Some(target) = parse_netease_link(url) {
            return match target {
                NeteaseTarget::Playlist(id) => self.netease_playlist(&id),
                NeteaseTarget::Song(id) => self.netease_song(&id),
            };
        }
        if let Some(id) = parse_qq_link(url) {
            return self.qq_playlist(&id);
        }
        if let Some(id) = parse_kugou_link(url) {
            return self.kugou_playlist(&id, url);
        }
        if lower.contains("music.163.com") || lower.contains("163cn.tv") {
            return Err("无法从该网易云链接识别歌单或歌曲 ID".into());
        }
        if lower.contains("qq.com") {
            return Err("无法从该 QQ音乐链接识别歌单 ID（支持 https://y.qq.com/n/ryqq/playlist/<id>）".into());
        }
        if lower.contains("kugou.com") {
            return Err("无法从该酷狗链接识别歌单 ID（支持 www.kugou.com/yy/special/single/<id>.html、m.kugou.com/plist/list/<id> 或 m.kugou.com/songlist/gcid_xxx）".into());
        }
        Err("不支持的平台链接".into())
    }

    // ───────────── NetEase ─────────────

    fn netease_get(&self, url: &str) -> Result<Value, String> {
        let resp = self
            .client
            .get(url)
            .headers(browser_json_headers("https://music.163.com/", "https://music.163.com"))
            .send()
            .map_err(|e| format!("网易云音乐请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("网易云音乐响应读取失败: {e}"))?;
        serde_json::from_str(&text).map_err(|_| format!("网易云音乐返回异常（HTTP {}）", status.as_u16()))
    }

    /// Fetch song details in 100-id batches with bounded parallelism and
    /// per-batch retries. A failed batch never discards batches already
    /// fetched. Returns `(pairs, failed_batch_count)`.
    fn netease_song_details(&self, ids: &[String]) -> (Vec<(String, ExternalSong)>, usize) {
        if ids.is_empty() {
            return (Vec::new(), 0);
        }
        let chunks: Vec<&[String]> = ids.chunks(100).collect();
        let slots: Vec<std::sync::Mutex<Option<Vec<(String, ExternalSong)>>>> =
            (0..chunks.len()).map(|_| std::sync::Mutex::new(None)).collect();
        let next = std::sync::atomic::AtomicUsize::new(0);
        let worker_count = chunks.len().min(4).max(1);

        std::thread::scope(|scope| {
            for _ in 0..worker_count {
                scope.spawn(|| {
                    loop {
                        let idx = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        if idx >= chunks.len() {
                            break;
                        }
                        let chunk = chunks[idx];
                        let mut fetched: Option<Vec<(String, ExternalSong)>> = None;
                        for delay_ms in [0u64, 350, 900] {
                            if delay_ms > 0 {
                                std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                            }
                            if let Ok(list) = self.netease_song_detail_chunk(chunk) {
                                fetched = Some(list);
                                break;
                            }
                        }
                        std::thread::sleep(std::time::Duration::from_millis(80));
                        if let Some(list) = fetched {
                            *slots[idx].lock().unwrap() = Some(list);
                        }
                    }
                });
            }
        });

        let mut out = Vec::new();
        let mut missing_batches = 0usize;
        for slot in slots {
            match slot.into_inner().unwrap() {
                Some(list) => out.extend(list),
                None => missing_batches += 1,
            }
        }
        (out, missing_batches)
    }

    fn netease_song_detail_chunk(&self, chunk: &[String]) -> Result<Vec<(String, ExternalSong)>, String> {
        if chunk.is_empty() {
            return Ok(Vec::new());
        }
        let items: Vec<String> = chunk.iter().map(|id| json!({ "id": id }).to_string()).collect();
        let c = format!("[{}]", items.join(","));
        let resp = self
            .client
            .post("https://music.163.com/api/v3/song/detail")
            .headers(browser_json_headers("https://music.163.com/", "https://music.163.com"))
            .form(&[("c", c.as_str())])
            .send()
            .map_err(|e| format!("网易云音乐请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("网易云音乐响应读取失败: {e}"))?;
        let json: Value = serde_json::from_str(&text)
            .map_err(|_| format!("网易云音乐返回异常（HTTP {}）", status.as_u16()))?;
        netease_check(&json)?;
        let mut map: HashMap<String, ExternalSong> = HashMap::new();
        let mut positional: Vec<ExternalSong> = Vec::new();
        if let Some(arr) = json.get("songs").and_then(|v| v.as_array()) {
            for v in arr {
                if let Some(song) = netease_song_from_value(v) {
                    let sid = val_i64(v.get("id").unwrap_or(&Value::Null)).to_string();
                    if sid != "0" {
                        map.insert(sid, song.clone());
                    }
                    positional.push(song);
                }
            }
        }
        let mut out = Vec::new();
        if map.is_empty() {
            for (i, id) in chunk.iter().enumerate() {
                if let Some(song) = positional.get(i) {
                    out.push((id.clone(), song.clone()));
                }
            }
        } else {
            for id in chunk {
                if let Some(song) = map.get(id) {
                    out.push((id.clone(), song.clone()));
                }
            }
        }
        Ok(out)
    }

    fn netease_playlist(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let json = self.netease_get(&format!(
            "https://music.163.com/api/v6/playlist/detail?id={id}&n=1000&s=0"
        ))?;
        netease_check(&json)?;
        let pl = json
            .get("playlist")
            .filter(|v| !v.is_null())
            .ok_or("网易云歌单不存在或未公开")?;
        let name = {
            let s = val_str(pl.get("name").unwrap_or(&Value::Null)).trim().to_string();
            if s.is_empty() {
                format!("网易云歌单 {id}")
            } else {
                s
            }
        };
        let creator = pl
            .get("creator")
            .map(|c| val_str(c.get("nickname").unwrap_or(&Value::Null)))
            .unwrap_or_default();
        let description = clean_description(&val_str(pl.get("description").unwrap_or(&Value::Null)));
        let cover_url = normalize_url(&val_str(pl.get("coverImgUrl").unwrap_or(&Value::Null)));
        let raw_ids: Vec<String> = pl
            .get("trackIds")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|x| {
                        let raw = val_i64(x.get("id").unwrap_or(&Value::Null));
                        if raw > 0 {
                            Some(raw.to_string())
                        } else {
                            None
                        }
                    })
                    .collect()
            })
            .unwrap_or_default();
        // Deduplicate ids before spending the per-import budget on them.
        let mut seen_ids = HashSet::new();
        let unique_ids: Vec<String> = raw_ids
            .into_iter()
            .filter(|id| seen_ids.insert(id.clone()))
            .collect();
        let inline_tracks: Vec<ExternalSong> = pl
            .get("tracks")
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(netease_song_from_value).collect())
            .unwrap_or_default();
        let total = unique_ids
            .len()
            .max(inline_tracks.len())
            .max(val_i64(pl.get("trackCount").unwrap_or(&Value::Null)) as usize);

        let limited: Vec<String> = unique_ids.iter().take(MAX_EXTERNAL_TRACKS).cloned().collect();
        let (details, failed_batches) = self.netease_song_details(&limited);
        let mut map: HashMap<String, ExternalSong> = HashMap::with_capacity(details.len());
        for (_, song) in details {
            if !song.id.trim().is_empty() {
                map.insert(song.id.clone(), song);
            }
        }
        // Inline tracks cover the first ~10 songs even if their batch failed.
        for song in &inline_tracks {
            if !song.id.trim().is_empty() {
                map.entry(song.id.clone()).or_insert_with(|| song.clone());
            }
        }
        let mut songs: Vec<ExternalSong> = Vec::new();
        for id in &limited {
            if let Some(song) = map.get(id) {
                songs.push(song.clone());
            }
        }
        if songs.is_empty() && !unique_ids.is_empty() {
            // Last resort: keep inline songs that were not matched above.
            songs = inline_tracks;
        }
        if songs.is_empty() {
            if failed_batches > 0 {
                return Err("网易云歌曲详情请求多次失败，请稍后重试（已启用分批容错与重试）".into());
            }
            return Err("网易云歌单中没有可导入的歌曲".into());
        }
        let mut notes: Vec<String> = Vec::new();
        if unique_ids.len() > MAX_EXTERNAL_TRACKS {
            notes.push(format!(
                "去重后平台共有 {} 个曲目 ID，已达单次上限，仅读取前 {} 个",
                unique_ids.len(),
                MAX_EXTERNAL_TRACKS
            ));
        }
        let missing = limited.len().saturating_sub(songs.len());
        if missing > 0 {
            notes.push(format!(
                "前 {} 个曲目中 {missing} 首未返回详情（通常为平台下架/无版权）",
                limited.len()
            ));
        }
        if failed_batches > 0 {
            notes.push(format!("{failed_batches} 个批次重试后仍失败，可重新导入补齐"));
        }
        let detail_note = if notes.is_empty() { None } else { Some(notes.join("；")) };
        let truncated = unique_ids.len() > MAX_EXTERNAL_TRACKS;
        Ok(ExternalPlaylist {
            platform: "netease",
            platform_label: "网易云音乐",
            name,
            creator,
            cover_url,
            description,
            total: total.max(songs.len()),
            songs,
            truncated,
            detail_note,
        })
    }

    fn netease_song(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let (details, _) = self.netease_song_details(&[id.to_string()]);
        let song = details
            .into_iter()
            .next()
            .map(|(_, s)| s)
            .ok_or("网易云歌曲不存在或已下架")?;
        let name = if song.artist.is_empty() {
            song.title.clone()
        } else {
            format!("{} - {}", song.title, song.artist)
        };
        let total = 1;
        Ok(ExternalPlaylist {
            platform: "netease",
            platform_label: "网易云音乐",
            name,
            creator: String::new(),
            cover_url: String::new(),
            description: String::new(),
            total,
            songs: vec![song],
            truncated: false,
            detail_note: None,
        })
    }

    // ───────────── QQ Music ─────────────

    fn qq_playlist(&self, id: &str) -> Result<ExternalPlaylist, String> {
        match self.qq_playlist_cgi_diss(id) {
            Ok(p) if !p.songs.is_empty() => Ok(p),
            primary => self.qq_playlist_legacy(id).map_err(|legacy_err| {
                let primary_msg = match primary {
                    Err(e) => e,
                    Ok(_) => "主接口返回空歌单".into(),
                };
                format!("QQ音乐歌单读取失败：{primary_msg}；备用接口：{legacy_err}")
            }),
        }
    }

    /// Primary channel: `musicu.fcg` `music.srfDissInfo.DissInfo/CgiGetDiss`.
    /// Works anonymously without signature and paginates via `song_begin`.
    fn qq_playlist_cgi_diss(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let referer = format!("https://y.qq.com/n/ryqq/playlist/{id}");
        let disstid_val = id
            .parse::<u64>()
            .map(|n| json!(n))
            .unwrap_or_else(|_| json!(id));
        let page_size = 300usize;
        let max_pages = (MAX_EXTERNAL_TRACKS / page_size) + 10;

        let mut name = format!("QQ音乐歌单 {id}");
        let mut creator = String::new();
        let mut cover_url = String::new();
        let mut description = String::new();
        let mut total = 0usize;
        let mut songs: Vec<ExternalSong> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        let mut begin = 0usize;
        let mut page = 0usize;
        let mut partial_failure = false;

        while page < max_pages {
            let body = json!({
                "comm": {
                    "ct": "19", "cv": "1803", "format": "json",
                    "inCharset": "utf-8", "outCharset": "utf-8",
                    "platform": "yqq.json", "uin": "0"
                },
                "req_0": {
                    "module": "music.srfDissInfo.DissInfo",
                    "method": "CgiGetDiss",
                    "param": {
                        "disstid": disstid_val,
                        "dirid": 0,
                        "tag": false,
                        "song_begin": begin,
                        "song_num": page_size,
                        "userinfo": true,
                        "orderlist": true,
                        "onlysonglist": false
                    }
                }
            });
            let mut last_err = String::new();
            let mut page_json: Option<Value> = None;
            for delay_ms in [0u64, 400] {
                if delay_ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                }
                match self
                    .client
                    .post("https://u.y.qq.com/cgi-bin/musicu.fcg")
                    .headers(browser_json_headers(&referer, "https://y.qq.com"))
                    .json(&body)
                    .send()
                {
                    Ok(resp) => {
                        let status = resp.status();
                        match resp.text() {
                            Ok(text) => match serde_json::from_str::<Value>(&text) {
                                Ok(v) => {
                                    let req_code = val_i64(v.pointer("/req_0/code").unwrap_or(&Value::Null));
                                    if req_code == 0 && v.pointer("/req_0/data").map(|d| d.is_object()).unwrap_or(false) {
                                        page_json = Some(v);
                                        break;
                                    }
                                    last_err = format!("QQ音乐接口返回异常（req code {req_code} / HTTP {}）", status.as_u16());
                                }
                                Err(_) => last_err = format!("QQ音乐返回非 JSON（HTTP {}）", status.as_u16()),
                            },
                            Err(e) => last_err = format!("QQ音乐响应读取失败: {e}"),
                        }
                    }
                    Err(e) => last_err = format!("QQ音乐请求失败: {e}"),
                }
            }
            let Some(j) = page_json else {
                if songs.is_empty() {
                    return Err(last_err);
                }
                partial_failure = true;
                break;
            };

            let data = &j["req_0"]["data"];
            if page == 0 {
                if let Some(di) = data.get("dirinfo").filter(|d| d.is_object()) {
                    let n = val_str(di.get("title").or_else(|| di.get("dissname")).unwrap_or(&Value::Null))
                        .trim()
                        .to_string();
                    if !n.is_empty() {
                        name = n;
                    }
                    creator = val_str(di.pointer("/creator/nick").unwrap_or(&Value::Null)).trim().to_string();
                    let logo = val_str(di.get("logo").unwrap_or(&Value::Null));
                    let picurl = val_str(di.get("picurl").unwrap_or(&Value::Null));
                    let raw_cover = if logo.trim().is_empty() { picurl } else { logo };
                    cover_url = normalize_url(&raw_cover);
                    description = clean_description(&val_str(di.get("desc").unwrap_or(&Value::Null)));
                    total = total
                        .max(val_i64(di.get("songnum").unwrap_or(&Value::Null)) as usize);
                }
            }
            let api_total = val_i64(data.get("total_song_num").unwrap_or(&Value::Null)) as usize;
            if api_total > total {
                total = api_total;
            }
            let arr = data.get("songlist").and_then(|v| v.as_array());
            let page_len = arr.map(|a| a.len()).unwrap_or(0);
            if let Some(arr) = arr {
                for sv in arr {
                    if songs.len() >= MAX_EXTERNAL_TRACKS {
                        break;
                    }
                    if let Some(song) = qq_external_song(sv) {
                        if seen.insert(song.id.clone()) {
                            songs.push(song);
                        }
                    }
                }
            }
            page += 1;
            begin += page_size;
            let hasmore = val_i64(data.get("hasmore").unwrap_or(&Value::Null)) != 0;
            if songs.len() >= MAX_EXTERNAL_TRACKS || page_len == 0 || !hasmore || (total > 0 && begin >= total) {
                break;
            }
        }

        if songs.is_empty() {
            return Err("QQ音乐歌单中没有可导入的歌曲".into());
        }
        let mut notes: Vec<String> = Vec::new();
        if songs.len() >= MAX_EXTERNAL_TRACKS && total > songs.len() {
            notes.push(format!("已达单次上限，仅导入前 {} 首（原歌单 {total} 首）", MAX_EXTERNAL_TRACKS));
        } else if total > songs.len() {
            notes.push(format!(
                "平台标注 {total} 首，实际返回 {} 首（差额通常为平台隐藏/版权过滤或重复条目）",
                songs.len()
            ));
        }
        if partial_failure {
            notes.push("部分分页请求失败，已保留成功读取的曲目，可重新导入补齐".into());
        }
        let detail_note = if notes.is_empty() { None } else { Some(notes.join("；")) };
        let truncated = total > songs.len();
        Ok(ExternalPlaylist {
            platform: "qq",
            platform_label: "QQ音乐",
            name,
            creator,
            cover_url,
            description,
            total: total.max(songs.len()),
            songs,
            truncated,
            detail_note,
        })
    }

    /// Fallback: legacy QZone CGI with anonymous `g_tk` and `song_begin` paging.
    fn qq_playlist_legacy(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let referer = format!("https://y.qq.com/n/ryqq/playlist/{id}");
        let page_size = 200usize;
        let mut name = format!("QQ音乐歌单 {id}");
        let mut creator = String::new();
        let mut cover_url = String::new();
        let mut description = String::new();
        let mut total = 0usize;
        let mut songs: Vec<ExternalSong> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        let mut begin = 0usize;

        while songs.len() < MAX_EXTERNAL_TRACKS && begin < MAX_EXTERNAL_TRACKS {
            let url = format!(
                "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=1&disstid={id}&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq&needNewCode=0&song_begin={begin}&song_num={page_size}"
            );
            let resp = self
                .client
                .get(&url)
                .headers(browser_json_headers(&referer, "https://y.qq.com"))
                .send()
                .map_err(|e| format!("QQ音乐请求失败: {e}"))?;
            let text = resp.text().map_err(|e| format!("QQ音乐响应读取失败: {e}"))?;
            let json: Value = serde_json::from_str(&text).map_err(|_| "QQ音乐返回异常".to_string())?;
            let code = val_i64(json.get("code").unwrap_or(&Value::Null));
            if code != 0 {
                let msg = val_str(json.get("msg").unwrap_or(&Value::Null));
                return Err(format!("QQ音乐接口错误（code {code}）{msg}"));
            }
            if let Some(cd) = json.get("cdlist").and_then(|v| v.as_array()).and_then(|a| a.first()) {
                if begin == 0 {
                    let n = val_str(cd.get("dissname").unwrap_or(&Value::Null)).trim().to_string();
                    if !n.is_empty() {
                        name = n;
                    }
                    creator = val_str(cd.get("nickname").unwrap_or(&Value::Null));
                    cover_url = normalize_url(&val_str(cd.get("logo").unwrap_or(&Value::Null)));
                    description = clean_description(&val_str(cd.get("desc").unwrap_or(&Value::Null)));
                }
            }
            let root_total = val_i64(json.get("total_song_num").unwrap_or(&Value::Null)) as usize;
            let cd_total = json
                .pointer("/cdlist/0/total_song_num")
                .map(|v| val_i64(v) as usize)
                .unwrap_or(0);
            total = total.max(root_total).max(cd_total);

            let root_list = json.get("songlist").and_then(|v| v.as_array()).filter(|a| !a.is_empty());
            let cd_list = json.pointer("/cdlist/0/songlist").and_then(|v| v.as_array()).filter(|a| !a.is_empty());
            let arr = root_list.or(cd_list);
            let Some(arr) = arr else { break };
            let page_len = arr.len();
            if page_len == 0 {
                break;
            }
            for sv in arr {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                if let Some(song) = qq_external_song(sv) {
                    if seen.insert(song.id.clone()) {
                        songs.push(song);
                    }
                }
            }
            begin += page_size;
            if (total > 0 && begin >= total) || page_len == 0 {
                break;
            }
        }
        if songs.is_empty() {
            return Err("QQ音乐歌单不存在、未公开或需要登录".into());
        }
        let detail_note = if total > songs.len() && songs.len() >= MAX_EXTERNAL_TRACKS {
            Some(format!("已达单次上限，仅导入前 {} 首（原歌单 {total} 首）", MAX_EXTERNAL_TRACKS))
        } else {
            None
        };
        let truncated = total > songs.len();
        Ok(ExternalPlaylist {
            platform: "qq",
            platform_label: "QQ音乐",
            name,
            creator,
            cover_url,
            description,
            total: total.max(songs.len()),
            songs,
            truncated,
            detail_note,
        })
    }

    // ───────────── Kugou ─────────────

    fn kugou_playlist(&self, id_or_encoded: &str, original_url: &str) -> Result<ExternalPlaylist, String> {
        if id_or_encoded.starts_with("gcid_") {
            return self.kugou_gcid(id_or_encoded);
        }
        if id_or_encoded.starts_with("collection_") {
            return self.kugou_collection_v2(id_or_encoded, None);
        }
        if id_or_encoded.chars().all(|c| c.is_ascii_digit()) {
            return match self.kugou_mobile(id_or_encoded, None) {
                Ok(p) => Ok(p),
                Err(mobile_err) => match self.kugou_desktop(id_or_encoded) {
                    Ok(p) => Ok(p),
                    Err(_) => Err(mobile_err),
                },
            };
        }

        // Encoded share id: resolve to the numeric specialid via the mobile page JSON.
        let mobile = self
            .kugou_mobile_page(id_or_encoded)
            .map_err(|e| format!("酷狗音乐歌单解析失败: {e}"))?;
        let _ = original_url;
        let info = mobile
            .pointer("/info/list")
            .ok_or("酷狗音乐歌单不存在或已删除")?;
        let numeric = val_i64(info.get("specialid").unwrap_or(&Value::Null)).to_string();
        if numeric == "0" || numeric.is_empty() {
            return Err("酷狗音乐歌单不存在或已删除".into());
        }
        let meta = KugouMeta {
            name: val_str(info.get("specialname").unwrap_or(&Value::Null)),
            creator: val_str(info.get("nickname").unwrap_or(&Value::Null)),
            cover_url: kugou_cover(&val_str(info.get("imgurl").unwrap_or(&Value::Null))),
            description: clean_description(&val_str(info.get("intro").unwrap_or(&Value::Null))),
            total: val_i64(info.get("songcount").unwrap_or(&Value::Null)) as usize,
        };
        match self.kugou_mobile(&numeric, Some(meta.clone())) {
            Ok(p) => Ok(p),
            Err(mobile_err) => match self.kugou_desktop(&numeric) {
                Ok(p) => Ok(p),
                Err(_) => Err(mobile_err),
            },
        }
    }

    /// Fetch a Kugou "gcid" share playlist (`m.kugou.com/songlist/gcid_xxx/`).
    ///
    /// Resolution order (all anonymous):
    /// 1. `listinfo.specialid` from the H5 `window.$output` via mobile CDN pages
    ///    (returns the full list for regular shared playlists, not just 10).
    /// 2. Explicit `collection_...` ids embedded in the page via `pubsongscdn`.
    /// 3. Only when `specialid == 0` (e.g. default likes collection): probe user
    ///    collection slots with strict uid + name + embedded-hash overlap checks.
    /// 4. Embedded H5 preview (first 10 songs), with an explicit `detail_note`
    ///    explaining Kugou's unauthenticated preview limit.
    fn kugou_gcid(&self, gcid: &str) -> Result<ExternalPlaylist, String> {
        let page_url = format!("https://m.kugou.com/songlist/{gcid}/");
        let resp = self
            .client
            .get(&page_url)
            .headers(header_map(&[
                ("User-Agent", UA_MOBILE),
                ("Referer", "https://m.kugou.com/"),
                ("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"),
            ]))
            .send()
            .map_err(|e| format!("酷狗音乐歌单页面请求失败: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("酷狗音乐歌单不存在（HTTP {}）", resp.status().as_u16()));
        }
        let html = resp.text().map_err(|e| format!("酷狗音乐歌单页面读取失败: {e}"))?;
        let output = extract_json_value_after(&html, "window.$output =")
            .or_else(|| extract_json_value_after(&html, "window.$output="))
            .ok_or("酷狗音乐歌单页面解析失败（未找到歌单数据）")?;
        let info = output.get("info").ok_or("酷狗音乐歌单页面解析失败（缺少 info）")?;
        let listinfo = info
            .get("listinfo")
            .filter(|v| v.is_object())
            .ok_or("酷狗音乐歌单不存在或已删除")?;
        let page_name = val_str(listinfo.get("name").unwrap_or(&Value::Null)).trim().to_string();
        let creator = val_str(listinfo.get("list_create_username").unwrap_or(&Value::Null))
            .trim()
            .to_string();
        let uid = val_str(listinfo.get("list_create_userid").unwrap_or(&Value::Null))
            .trim()
            .to_string();
        let page_cover = kugou_cover(&val_str(listinfo.get("pic").unwrap_or(&Value::Null)));
        let description = clean_description(&val_str(listinfo.get("intro").unwrap_or(&Value::Null)));
        let page_count = val_i64(listinfo.get("count").unwrap_or(&Value::Null)).max(0) as usize;
        let specialid = val_i64(listinfo.get("specialid").unwrap_or(&Value::Null));

        let mut embedded: Vec<ExternalSong> = Vec::new();
        if let Some(arr) = info.get("songs").and_then(|v| v.as_array()) {
            for v in arr {
                if let Some(song) = kugou_gcid_song(v) {
                    embedded.push(song);
                }
            }
        }
        let embedded_hashes: HashSet<String> = embedded
            .iter()
            .filter(|s| !s.id.is_empty())
            .map(|s| s.id.to_uppercase())
            .collect();

        let meta = KugouMeta {
            name: page_name.clone(),
            creator: creator.clone(),
            cover_url: page_cover.clone(),
            description: description.clone(),
            total: page_count,
        };

        // 1) Numeric specialid embedded in the H5 page: full mobile CDN pages.
        if specialid > 0 {
            if let Ok(p) = self.kugou_mobile(&specialid.to_string(), Some(meta.clone())) {
                if !p.songs.is_empty() {
                    return Ok(p);
                }
            }
        }

        // 2) Explicit collection id embedded in `window.$output`.
        let explicit_collection = [
            val_str(output.get("global_collection_id").unwrap_or(&Value::Null)),
            val_str(listinfo.get("global_collection_id").unwrap_or(&Value::Null)),
            val_str(output.get("encode_gic").unwrap_or(&Value::Null)),
        ]
        .into_iter()
        .find(|s| s.starts_with("collection_"));
        if let Some(cid) = explicit_collection {
            if let Ok(p) = self.kugou_collection_v2(&cid, Some(meta.clone())) {
                if !p.songs.is_empty() {
                    return Ok(p);
                }
            }
        }

        // 3) `specialid == 0` fallback: probe user collections conservatively.
        let uid_ok = !uid.is_empty() && uid != "0";
        if specialid <= 0 && uid_ok {
            if let Some(p) = self.kugou_probe_user_collection(&uid, &page_name, &creator, &page_cover, &description, page_count, &embedded_hashes) {
                return Ok(p);
            }
        }

        // 4) Embedded H5 preview (first 10 songs).
        if embedded.is_empty() {
            return Err("酷狗音乐歌单中没有可导入的歌曲".into());
        }
        let total = page_count.max(embedded.len());
        let truncated = total > embedded.len() || embedded.len() >= 10;
        let name = if page_name.is_empty() {
            format!("酷狗音乐歌单 {gcid}")
        } else {
            page_name
        };
        Ok(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name,
            creator,
            cover_url: page_cover,
            description,
            total,
            songs: embedded,
            truncated,
            detail_note: Some(
                "酷狗平台对未登录的此类个人分享歌单仅开放前 10 首预览（接口限制，非本地丢失）；完整曲目可在酷狗内导出歌单文件后用「歌单文件」导入".into(),
            ),
        })
    }

    /// Probe `collection_3_<uid>_<idx>_0` slots in parallel, accepting only
    /// collections belonging to `uid` whose name and embedded hashes match.
    #[allow(clippy::too_many_arguments)]
    fn kugou_probe_user_collection(
        &self,
        uid: &str,
        page_name: &str,
        creator: &str,
        page_cover: &str,
        description: &str,
        page_count: usize,
        embedded_hashes: &HashSet<String>,
    ) -> Option<ExternalPlaylist> {
        let idxs: Vec<usize> = (1..=24).collect();
        let slots: Vec<std::sync::Mutex<Option<(i64, String, Value, usize)>>> =
            idxs.iter().map(|_| std::sync::Mutex::new(None)).collect();
        let next = std::sync::atomic::AtomicUsize::new(0);
        let page_l = page_name.to_lowercase();
        let is_likes_name = page_name == "喜欢" || page_name.contains("我喜欢的音乐");

        std::thread::scope(|scope| {
            for _ in 0..6usize.min(idxs.len()) {
                scope.spawn(|| {
                    loop {
                        let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        if i >= idxs.len() {
                            break;
                        }
                        let idx = idxs[i];
                        let gid = format!("collection_3_{uid}_{idx}_0");
                        let Ok(v) = self.kugou_collection_page(&gid, 0, 100) else {
                            continue;
                        };
                        let Some(li) = v.pointer("/data/list_info") else {
                            continue;
                        };
                        let api_uid = val_str(li.get("list_create_userid").unwrap_or(&Value::Null)).trim().to_string();
                        if api_uid != uid {
                            continue;
                        }
                        let api_name = val_str(li.get("name").unwrap_or(&Value::Null)).trim().to_string();
                        let api_l = api_name.to_lowercase();
                        let exact_name = !page_l.is_empty() && api_l == page_l;
                        let likes_match = is_likes_name && api_l.ends_with("喜欢的音乐");
                        if !(exact_name || likes_match) {
                            continue;
                        }
                        let overlap = v
                            .pointer("/data/songs")
                            .and_then(|s| s.as_array())
                            .map(|arr| {
                                arr.iter()
                                    .filter(|s| {
                                        let h = val_str(s.get("hash").unwrap_or(&Value::Null)).trim().to_uppercase();
                                        !h.is_empty() && embedded_hashes.contains(&h)
                                    })
                                    .count()
                            })
                            .unwrap_or(0);
                        // Require at least one overlapping song hash with the H5
                        // preview whenever preview hashes are available, so a
                        // same-named collection of someone else is never chosen.
                        if !embedded_hashes.is_empty() && overlap == 0 {
                            continue;
                        }
                        let count = val_i64(v.pointer("/data/count").unwrap_or(&Value::Null))
                            .max(val_i64(li.get("count").unwrap_or(&Value::Null)))
                            .max(0) as usize;
                        let diff = (count as i64 - page_count as i64).unsigned_abs() as i64;
                        let score = (overlap as i64) * 1_000_000_000
                            + if exact_name { 500_000_000 } else { 0 }
                            + if likes_match { 200_000_000 } else { 0 }
                            + (1_000_000 - diff.min(1_000_000));
                        *slots[i].lock().unwrap() = Some((score, gid, v, count));
                    }
                });
            }
        });

        let mut best: Option<(i64, String, Value)> = None;
        for slot in slots {
            if let Some((score, gid, v, _count)) = slot.into_inner().unwrap() {
                if best.as_ref().map(|(s, _, _)| score > *s).unwrap_or(true) {
                    best = Some((score, gid, v));
                }
            }
        }
        let (_, gid, first_page) = best?;

        let mut songs: Vec<ExternalSong> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        let mut shielded = 0usize;
        let mut api_total = val_i64(first_page.pointer("/data/count").unwrap_or(&Value::Null)).max(0) as usize;
        let push_page = |v: &Value,
                         songs: &mut Vec<ExternalSong>,
                         seen: &mut HashSet<String>,
                         shielded: &mut usize| {
            if let Some(arr) = v.pointer("/data/songs").and_then(|s| s.as_array()) {
                for sv in arr {
                    let Some(song) = kugou_gcid_song(sv) else {
                        if sv.get("shield").and_then(|x| x.as_i64()).unwrap_or(0) == 1
                            || val_str(sv.get("hash").unwrap_or(&Value::Null)).trim().is_empty()
                        {
                            *shielded += 1;
                        }
                        continue;
                    };
                    if songs.len() >= MAX_EXTERNAL_TRACKS {
                        break;
                    }
                    let key = if song.id.is_empty() {
                        format!("{}|{}", song.title, song.artist)
                    } else {
                        song.id.clone()
                    };
                    if seen.insert(key) {
                        songs.push(song);
                    }
                }
            }
        };
        push_page(&first_page, &mut songs, &mut seen, &mut shielded);

        let pagesize = 100usize;
        let mut begin = pagesize;
        let mut pages = 1usize;
        let max_pages = (MAX_EXTERNAL_TRACKS / pagesize) + 30;
        let mut partial_failure = false;
        while songs.len() < MAX_EXTERNAL_TRACKS
            && (api_total == 0 || begin < api_total)
            && pages < max_pages
        {
            let mut fetched: Option<Value> = None;
            for delay_ms in [0u64, 400] {
                if delay_ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                }
                if let Ok(page) = self.kugou_collection_page(&gid, begin, pagesize) {
                    fetched = Some(page);
                    break;
                }
            }
            let Some(page) = fetched else {
                partial_failure = true;
                break;
            };
            let arr_len = page.pointer("/data/songs").and_then(|s| s.as_array()).map(|a| a.len()).unwrap_or(0);
            if arr_len == 0 {
                break;
            }
            let before_seen = seen.len();
            push_page(&page, &mut songs, &mut seen, &mut shielded);
            let c = val_i64(page.pointer("/data/count").unwrap_or(&Value::Null)).max(0) as usize;
            if c > api_total {
                api_total = c;
            }
            pages += 1;
            begin += pagesize;
            if seen.len() == before_seen && songs.len() < api_total && arr_len < pagesize {
                break;
            }
        }

        if songs.is_empty() {
            return None;
        }
        let api_creator = val_str(first_page.pointer("/data/list_info/list_create_username").unwrap_or(&Value::Null)).trim().to_string();
        let cover = if page_cover.is_empty() {
            kugou_cover(&val_str(first_page.pointer("/data/list_info/pic").unwrap_or(&Value::Null)))
        } else {
            page_cover.to_string()
        };
        let name = if page_name.is_empty() {
            val_str(first_page.pointer("/data/list_info/name").unwrap_or(&Value::Null)).trim().to_string()
        } else {
            page_name.to_string()
        };
        let total = api_total.max(page_count).saturating_sub(shielded).max(songs.len());
        let mut notes: Vec<String> = Vec::new();
        if shielded > 0 {
            notes.push(format!("原始条目中含 {shielded} 个平台屏蔽/不可播项（已跳过）"));
        }
        if songs.len() >= MAX_EXTERNAL_TRACKS && api_total > songs.len() {
            notes.push(format!("已达单次上限，仅导入前 {} 首", MAX_EXTERNAL_TRACKS));
        } else if partial_failure {
            notes.push("部分分页请求失败，已保留成功读取的曲目，可重新导入补齐".into());
        } else if total > songs.len() {
            notes.push(format!("歌单标注 {} 首，去重后导入 {} 首", page_count.max(api_total), songs.len()));
        }
        let detail_note = if notes.is_empty() { None } else { Some(notes.join("；")) };
        let truncated = songs.len() < total;
        Some(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name,
            creator: if creator.is_empty() { api_creator } else { creator.to_string() },
            cover_url: cover,
            description: description.to_string(),
            total,
            songs,
            truncated,
            detail_note,
        })
    }

    /// Public collection API (`pubsongscdn`) for `collection_...` ids, no login.
    fn kugou_collection_v2(&self, collection_id: &str, meta: Option<KugouMeta>) -> Result<ExternalPlaylist, String> {
        let meta = match meta {
            Some(m) => m,
            None => {
                let mut m = KugouMeta {
                    name: format!("酷狗歌单 {collection_id}"),
                    creator: String::new(),
                    cover_url: String::new(),
                    description: String::new(),
                    total: 0,
                };
                if let Ok(d) = self.kugou_public_signed_get(
                    "https://mobiles.kugou.com/v5/special/info_v2",
                    &[
                        ("specialid".to_string(), "0".to_string()),
                        ("global_specialid".to_string(), collection_id.to_string()),
                        ("sign".to_string(), "h5".to_string()),
                    ],
                ) {
                    let name = val_str(d.get("specialname").unwrap_or(&Value::Null)).trim().to_string();
                    if !name.is_empty() {
                        m.name = name;
                    }
                    m.creator = val_str(d.get("nickname").unwrap_or(&Value::Null)).trim().to_string();
                    m.cover_url = kugou_cover(&val_str(d.get("imgurl").or_else(|| d.get("user_avatar")).unwrap_or(&Value::Null)));
                    m.description = clean_description(&val_str(d.get("intro").unwrap_or(&Value::Null)));
                    m.total = val_i64(d.get("songcount").or_else(|| d.get("count")).unwrap_or(&Value::Null)).max(0) as usize;
                }
                m
            }
        };

        let page_size = 100usize;
        let max_pages = (MAX_EXTERNAL_TRACKS / page_size) + 15;
        let mut page = 1usize;
        let mut raw_fetched = 0usize;
        let mut total_count = 0usize;
        let mut songs: Vec<ExternalSong> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        let mut prev_fp = String::new();
        let mut partial_failure = false;

        while songs.len() < MAX_EXTERNAL_TRACKS && page <= max_pages {
            let params = vec![
                ("page".to_string(), page.to_string()),
                ("pagesize".to_string(), page_size.to_string()),
                ("global_collection_id".to_string(), collection_id.to_string()),
            ];
            let mut fetched: Option<Value> = None;
            for delay_ms in [0u64, 400] {
                if delay_ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                }
                if let Ok(d) = self.kugou_public_signed_get(
                    "https://pubsongscdn.kugou.com/v2/get_other_list_file",
                    &params,
                ) {
                    fetched = Some(d);
                    break;
                }
            }
            let Some(d) = fetched else {
                if songs.is_empty() {
                    return Err("酷狗集合歌单接口请求失败".into());
                }
                partial_failure = true;
                break;
            };
            let c = val_i64(d.get("count").unwrap_or(&Value::Null)).max(0) as usize;
            if c > total_count {
                total_count = c;
            }
            let arr = d.get("info").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            if arr.is_empty() {
                break;
            }
            let fp: String = arr
                .iter()
                .map(|v| val_str(v.get("hash").unwrap_or(&Value::Null)))
                .collect::<Vec<_>>()
                .join(",");
            if !fp.is_empty() && fp == prev_fp {
                break;
            }
            prev_fp = fp;
            let batch_len = arr.len();
            for v in &arr {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                if let Some(song) = kugou_gcid_song(v) {
                    if song.title.is_empty() {
                        continue;
                    }
                    let key = if song.id.is_empty() {
                        format!("{}|{}", song.title, song.artist)
                    } else {
                        song.id.clone()
                    };
                    if seen.insert(key) {
                        songs.push(song);
                    }
                }
            }
            raw_fetched += batch_len;
            page += 1;
            if batch_len < page_size || (total_count > 0 && raw_fetched >= total_count) {
                break;
            }
        }
        if songs.is_empty() {
            return Err("酷狗集合歌单中没有可导入的歌曲".into());
        }
        let cover_url = if meta.cover_url.is_empty() {
            songs.iter().find(|s| !s.cover_url.is_empty()).map(|s| s.cover_url.clone()).unwrap_or_default()
        } else {
            meta.cover_url
        };
        let mut notes: Vec<String> = Vec::new();
        if songs.len() >= MAX_EXTERNAL_TRACKS {
            notes.push(format!("已达单次上限，仅导入前 {} 首", MAX_EXTERNAL_TRACKS));
        } else if partial_failure {
            notes.push("部分分页请求失败，已保留成功读取的曲目，可重新导入补齐".into());
        } else if meta.total > songs.len() {
            notes.push(format!("歌单页标注 {} 首，去重/过滤后导入 {} 首", meta.total, songs.len()));
        }
        let detail_note = if notes.is_empty() { None } else { Some(notes.join("；")) };
        let total = total_count.max(meta.total).max(songs.len());
        let truncated = total > songs.len();
        Ok(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name: meta.name,
            creator: meta.creator,
            cover_url,
            description: meta.description,
            total,
            songs,
            truncated,
            detail_note,
        })
    }

    fn kugou_public_signed_get(&self, base: &str, extra: &[(String, String)]) -> Result<Value, String> {
        let ms = now_millis().to_string();
        let mut params: Vec<(String, String)> = vec![
            ("srcappid".into(), "2919".into()),
            ("clientver".into(), "20000".into()),
            ("clienttime".into(), ms.clone()),
            ("mid".into(), ms.clone()),
            ("uuid".into(), ms),
            ("dfid".into(), "-".into()),
            ("uid".into(), "0".into()),
            ("appid".into(), "1058".into()),
            ("token".into(), String::new()),
            ("type".into(), "0".into()),
            ("module".into(), "playlist".into()),
        ];
        // Allow caller overrides (e.g. specialid for info_v2) without duplicates.
        for (k, v) in extra {
            if let Some(existing) = params.iter_mut().find(|(pk, _)| pk == k) {
                existing.1 = v.clone();
            } else {
                params.push((k.clone(), v.clone()));
            }
        }
        params.sort_by(|a, b| a.0.cmp(&b.0));
        let joined: String = params.iter().map(|(k, v)| format!("{k}={v}")).collect();
        let sig = format!("{:x}", md5::compute(format!("{KUGOU_PUBLIC_SALT}{joined}{KUGOU_PUBLIC_SALT}").as_bytes()));
        let mut ser = url::form_urlencoded::Serializer::new(String::new());
        for (k, v) in &params {
            ser.append_pair(k, v);
        }
        ser.append_pair("signature", &sig);
        let url = format!("{base}?{}", ser.finish());
        let resp = self
            .client
            .get(&url)
            .headers(header_map(&[
                ("User-Agent", UA_MOBILE),
                ("Referer", "https://activity.kugou.com/"),
                ("Accept", "application/json"),
            ]))
            .send()
            .map_err(|e| format!("酷狗集合接口请求失败: {e}"))?;
        let text = resp.text().map_err(|e| format!("酷狗集合接口读取失败: {e}"))?;
        let json: Value = serde_json::from_str(&text).map_err(|_| "酷狗集合接口返回非 JSON".to_string())?;
        let status = val_i64(json.get("status").unwrap_or(&Value::Null));
        let err_code = val_i64(json.get("error_code").unwrap_or(&Value::Null));
        if status != 1 && err_code != 0 {
            let msg = val_str(json.get("errmsg").or_else(|| json.get("error_msg")).unwrap_or(&Value::Null));
            return Err(format!("酷狗集合接口错误（status {status}, error_code {err_code}）{msg}"));
        }
        json.get("data").cloned().ok_or_else(|| "酷狗集合接口缺少 data".to_string())
    }

    fn kugou_collection_page(&self, gid: &str, begin_idx: usize, pagesize: usize) -> Result<Value, String> {
        let base = "https://gateway.kugou.com/pubsongs/v2/get_other_list_file_nofilt";
        let clienttime = now_secs().to_string();
        let mut params: Vec<(String, String)> = vec![
            ("dfid".into(), "-".into()),
            ("mid".into(), KUGOU_MID.into()),
            ("uuid".into(), "-".into()),
            ("appid".into(), "1005".into()),
            ("clientver".into(), "11209".into()),
            ("clienttime".into(), clienttime.clone()),
            ("area_code".into(), "1".into()),
            ("begin_idx".into(), begin_idx.to_string()),
            ("plat".into(), "1".into()),
            ("type".into(), "1".into()),
            ("mode".into(), "1".into()),
            ("personal_switch".into(), "1".into()),
            ("extend_fields".into(), "abtags,hot_cmt,popularization".into()),
            ("pagesize".into(), pagesize.to_string()),
            ("global_collection_id".into(), gid.to_string()),
        ];
        params.sort_by(|a, b| a.0.cmp(&b.0));
        let joined: String = params.iter().map(|(k, v)| format!("{k}={v}")).collect();
        let signature = format!(
            "{:x}",
            md5::compute(format!("{KUGOU_SALT}{joined}{KUGOU_SALT}").as_bytes())
        );
        let mut ser = url::form_urlencoded::Serializer::new(String::new());
        for (k, v) in &params {
            ser.append_pair(k, v);
        }
        ser.append_pair("signature", &signature);
        let url = format!("{base}?{}", ser.finish());
        let resp = self
            .client
            .get(&url)
            .headers(header_map(&[
                ("User-Agent", UA_KUGOU_ANDROID),
                ("dfid", "-"),
                ("clienttime", &clienttime),
                ("mid", KUGOU_MID),
                ("kg-rc", "1"),
            ]))
            .send()
            .map_err(|e| format!("酷狗音乐接口请求失败: {e}"))?;
        let text = resp.text().map_err(|e| format!("酷狗音乐接口响应读取失败: {e}"))?;
        let json: Value =
            serde_json::from_str(&text).map_err(|_| "酷狗音乐接口返回异常".to_string())?;
        let code = val_i64(json.get("error_code").unwrap_or(&Value::Null));
        if code != 0 {
            let msg = val_str(
                json.get("error_msg")
                    .or_else(|| json.get("errmsg"))
                    .unwrap_or(&Value::Null),
            );
            return Err(format!("酷狗音乐接口错误（error_code {code}）{msg}"));
        }
        Ok(json)
    }

    fn kugou_mobile_page(&self, encoded: &str) -> Result<Value, String> {
        let url = format!("https://m.kugou.com/plist/list/{encoded}/?json=true");
        let resp = self
            .client
            .get(&url)
            .headers(header_map(&[("User-Agent", UA_MOBILE), ("Accept", "application/json, text/plain, */*")]))
            .send()
            .map_err(|e| e.to_string())?;
        let text = resp.text().map_err(|e| e.to_string())?;
        serde_json::from_str(&text).map_err(|_| "返回内容不是有效 JSON".to_string())
    }

    /// Fetch playlist metadata (when not supplied) + songs from the Kugou mobile CDN API.
    fn kugou_mobile(&self, numeric_id: &str, known_meta: Option<KugouMeta>) -> Result<ExternalPlaylist, String> {
        let meta = match known_meta {
            Some(m) => m,
            None => {
                let info = self.kugou_json(&format!(
                    "http://mobilecdn.kugou.com/api/v3/special/info?specialid={numeric_id}&version=9108"
                ))?;
                let status = val_i64(info.get("status").unwrap_or(&Value::Null));
                if status != 1 {
                    let err = val_str(info.get("error").unwrap_or(&Value::Null));
                    return Err(format!(
                        "酷狗音乐接口错误（status {status}）{}",
                        if err.is_empty() { String::new() } else { format!("：{err}") }
                    ));
                }
                let data = info.get("data").filter(|v| !v.is_null()).ok_or("酷狗音乐歌单不存在或已删除")?;
                KugouMeta {
                    name: val_str(data.get("specialname").unwrap_or(&Value::Null)),
                    creator: val_str(data.get("nickname").unwrap_or(&Value::Null)),
                    cover_url: kugou_cover(&val_str(data.get("imgurl").unwrap_or(&Value::Null))),
                    description: clean_description(&val_str(data.get("intro").unwrap_or(&Value::Null))),
                    total: val_i64(data.get("songcount").unwrap_or(&Value::Null)) as usize,
                }
            }
        };

        let mut songs: Vec<ExternalSong> = Vec::new();
        let meta_total = meta.total;
        let mut api_total_max = 0usize;
        let mut raw_fetched = 0usize;
        let pagesize = 100usize;
        let max_pages = (MAX_EXTERNAL_TRACKS / pagesize) + 15;
        let mut page = 1usize;
        let mut seen: HashSet<String> = HashSet::new();
        let mut prev_fp = String::new();
        let mut partial_failure = false;

        while songs.len() < MAX_EXTERNAL_TRACKS && page <= max_pages {
            let mut fetched: Option<(usize, Vec<Value>)> = None;
            let mut last_err = String::new();
            for delay_ms in [0u64, 400] {
                if delay_ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                }
                match self.kugou_mobile_song_page(numeric_id, page, pagesize) {
                    Ok(res) => {
                        fetched = Some(res);
                        break;
                    }
                    Err(e) => last_err = e,
                }
            }
            let Some((api_total, info)) = fetched else {
                if songs.is_empty() {
                    return Err(last_err);
                }
                partial_failure = true;
                break;
            };
            if api_total > 0 {
                api_total_max = api_total;
            }
            if info.is_empty() {
                break;
            }
            let fp: String = info
                .iter()
                .map(|v| val_str(v.get("hash").unwrap_or(&Value::Null)))
                .collect::<Vec<_>>()
                .join(",");
            if !fp.is_empty() && fp == prev_fp {
                break;
            }
            prev_fp = fp;
            let batch_len = info.len();
            for v in &info {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                if let Some(song) = kugou_mobile_song(v) {
                    let key = if song.id.is_empty() {
                        format!("{}|{}", song.title, song.artist)
                    } else {
                        song.id.clone()
                    };
                    if seen.insert(key) {
                        songs.push(song);
                    }
                }
            }
            raw_fetched += batch_len;
            page += 1;
            if batch_len < pagesize || (api_total > 0 && raw_fetched >= api_total) {
                break;
            }
        }
        if songs.is_empty() {
            let fallback = self.kugou_desktop(numeric_id)?;
            return Ok(fallback);
        }
        let name = if meta.name.trim().is_empty() {
            format!("酷狗音乐歌单 {numeric_id}")
        } else {
            meta.name.trim().to_string()
        };
        let total = api_total_max.max(meta_total).max(songs.len());
        let mut notes: Vec<String> = Vec::new();
        if songs.len() >= MAX_EXTERNAL_TRACKS {
            notes.push(format!("已达单次导入上限 {MAX_EXTERNAL_TRACKS} 首"));
        }
        if partial_failure {
            notes.push(format!("部分分页请求失败，已保留成功读取的 {} 首，可重新导入补齐", songs.len()));
        } else if meta_total > songs.len() || raw_fetched > songs.len() {
            let mut s = format!("移动端接口返回 {raw_fetched} 个条目，去重后 {} 首", songs.len());
            if meta_total > raw_fetched {
                s.push_str(&format!("（歌单页标注 {meta_total} 首，差额通常为平台已下架/隐藏曲目）"));
            }
            notes.push(s);
        }
        let detail_note = if notes.is_empty() { None } else { Some(notes.join("；")) };
        let truncated = songs.len() < total;
        Ok(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name,
            creator: meta.creator,
            cover_url: meta.cover_url,
            description: meta.description,
            total,
            songs,
            truncated,
            detail_note,
        })
    }

    fn kugou_mobile_song_page(&self, numeric_id: &str, page: usize, pagesize: usize) -> Result<(usize, Vec<Value>), String> {
        let json = self.kugou_json(&format!(
            "http://mobilecdn.kugou.com/api/v3/special/song?specialid={numeric_id}&page={page}&pagesize={pagesize}&version=9108&area_code=1"
        ))?;
        let status = val_i64(json.get("status").unwrap_or(&Value::Null));
        if status != 1 {
            let err = val_str(json.get("error").unwrap_or(&Value::Null));
            return Err(format!(
                "酷狗音乐接口错误（status {status}）{}",
                if err.is_empty() { String::new() } else { format!("：{err}") }
            ));
        }
        let data = json.get("data").filter(|v| !v.is_null()).ok_or("酷狗音乐歌单为空")?;
        let api_total = val_i64(data.get("total").unwrap_or(&Value::Null)).max(0) as usize;
        let info = data.get("info").and_then(|v| v.as_array()).cloned().unwrap_or_default();
        Ok((api_total, info))
    }

    fn kugou_json(&self, url: &str) -> Result<Value, String> {
        let resp = self
            .client
            .get(url)
            .headers(header_map(&[("User-Agent", UA_MOBILE), ("Accept", "application/json, text/plain, */*")]))
            .send()
            .map_err(|e| format!("酷狗音乐请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("酷狗音乐响应读取失败: {e}"))?;
        serde_json::from_str(&text).map_err(|_| format!("酷狗音乐返回异常（HTTP {}）", status.as_u16()))
    }

    /// Fallback: parse the desktop playlist page (`var data=[…]`, `var specialInfo={…}`).
    fn kugou_desktop(&self, numeric_id: &str) -> Result<ExternalPlaylist, String> {
        let url = format!("https://www.kugou.com/yy/special/single/{numeric_id}.html");
        let resp = self
            .client
            .get(&url)
            .headers(header_map(&[(
                "Accept",
                "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            )]))
            .send()
            .map_err(|e| format!("酷狗音乐页面请求失败: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("酷狗音乐歌单不存在（HTTP {}）", resp.status().as_u16()));
        }
        let html = resp.text().map_err(|e| format!("酷狗音乐页面读取失败: {e}"))?;
        let meta = extract_json_value_after(&html, "var specialInfo =")
            .or_else(|| extract_json_value_after(&html, "var specialInfo="));
        let data = extract_json_value_after(&html, "var data=")
            .ok_or("酷狗音乐歌单页面中未找到歌曲列表")?;
        let mut songs: Vec<ExternalSong> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        if let Some(items) = data.as_array() {
            for v in items {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                let filename = val_str(v.get("filename").unwrap_or(&Value::Null));
                let songname = val_str(v.get("songname").unwrap_or(&Value::Null));
                let singername = val_str(v.get("singername").unwrap_or(&Value::Null));
                let (file_title, file_artist) = split_song_filename(&filename);
                let title = if songname.trim().is_empty() {
                    file_title.trim().to_string()
                } else {
                    songname.trim().to_string()
                };
                if title.is_empty() {
                    continue;
                }
                let artist = if singername.trim().is_empty() {
                    file_artist.trim().to_string()
                } else {
                    singername.trim().to_string()
                };
                let mut duration_ms = val_i64(v.get("duration").unwrap_or(&Value::Null));
                // Desktop data uses milliseconds, but guard against seconds.
                if duration_ms > 0 && duration_ms < 10_000 {
                    duration_ms *= 1000;
                }
                let album = val_str(v.get("album_name").unwrap_or(&Value::Null)).trim().to_string();
                let hash = val_str(v.get("hash").unwrap_or(&Value::Null)).trim().to_uppercase();
                let album_id = {
                    let a = val_str(v.get("album_id").unwrap_or(&Value::Null)).trim().to_string();
                    if a.is_empty() { val_str(v.get("albumid").unwrap_or(&Value::Null)).trim().to_string() } else { a }
                };
                let mut cover = val_str(v.get("cover").unwrap_or(&Value::Null));
                if cover.trim().is_empty() {
                    cover = val_str(v.get("album_img").unwrap_or(&Value::Null));
                }
                if cover.trim().is_empty() {
                    cover = val_str(v.get("imgurl").unwrap_or(&Value::Null));
                }
                let key = if hash.is_empty() { format!("{title}|{artist}") } else { hash.clone() };
                if !seen.insert(key) {
                    continue;
                }
                let cover_url = if cover.trim().is_empty() { String::new() } else { kugou_cover(&cover) };
                songs.push(ExternalSong {
                    id: hash,
                    extra: if album_id.is_empty() || album_id == "0" { None } else { Some(album_id) },
                    cover_url,
                    title,
                    artist,
                    album,
                    duration_ms,
                });
            }
        }
        if songs.is_empty() {
            return Err("酷狗音乐歌单中没有可导入的歌曲".into());
        }
        let sf = |keys: &[&str]| -> String {
            if let Some(m) = &meta {
                for k in keys {
                    let s = val_str(m.get(*k).unwrap_or(&Value::Null)).trim().to_string();
                    if !s.is_empty() {
                        return s;
                    }
                }
            }
            String::new()
        };
        let name = {
            let s = sf(&["specialname", "name", "title"]);
            if s.is_empty() {
                format!("酷狗音乐歌单 {numeric_id}")
            } else {
                s
            }
        };
        let creator = sf(&["nickname", "username", "singername"]);
        let cover_url = kugou_cover(&sf(&["imgurl", "image", "cover"]));
        let description = clean_description(&sf(&["intro", "description"]));
        let total = {
            let from_meta = meta
                .as_ref()
                .map(|m| val_i64(m.get("songcount").unwrap_or(&Value::Null)) as usize)
                .unwrap_or(0);
            from_meta.max(songs.len())
        };
        let truncated = total > songs.len();
        let detail_note = if songs.len() >= MAX_EXTERNAL_TRACKS {
            Some(format!("已达单次导入上限 {MAX_EXTERNAL_TRACKS} 首（来源：桌面页面回退）"))
        } else if total > songs.len() {
            Some(format!("来源为桌面页面回退（移动接口未返回数据），页面标注 {total} 首，本页导入 {} 首", songs.len()))
        } else {
            None
        };
        Ok(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name,
            creator,
            cover_url,
            description,
            total,
            songs,
            truncated,
            detail_note,
        })
    }
}

#[derive(Clone, Debug)]
struct KugouMeta {
    name: String,
    creator: String,
    cover_url: String,
    description: String,
    total: usize,
}

fn kugou_cover(url: &str) -> String {
    if url.trim().is_empty() {
        return String::new();
    }
    normalize_url(&url.trim().replace("{size}", "400"))
}

/// Map a song entry from the Kugou gcid page / signed collection API.
fn kugou_mobile_song(v: &Value) -> Option<ExternalSong> {
    let filename = val_str(v.get("filename").unwrap_or(&Value::Null));
    let (file_title, file_artist) = split_song_filename(&filename);
    let title = file_title.trim().to_string();
    let artist = file_artist.trim().to_string();
    if title.is_empty() {
        return None;
    }
    let duration_ms = val_i64(v.get("duration").unwrap_or(&Value::Null)) * 1000;
    let album = val_str(v.get("remark").unwrap_or(&Value::Null)).trim().to_string();
    let hash = {
        let a = val_str(v.get("hash").unwrap_or(&Value::Null));
        if a.trim().is_empty() { val_str(v.get("FileHash").unwrap_or(&Value::Null)) } else { a }
    };
    let hash = hash.trim().to_uppercase();
    let album_id = val_str(v.get("album_id").unwrap_or(&Value::Null)).trim().to_string();
    let mut cover = val_str(v.get("cover").unwrap_or(&Value::Null));
    if cover.trim().is_empty() {
        cover = val_str(v.get("album_img").unwrap_or(&Value::Null));
    }
    let cover_url = if cover.trim().is_empty() { String::new() } else { kugou_cover(&cover) };
    Some(ExternalSong {
        id: hash,
        extra: if album_id.is_empty() || album_id == "0" { None } else { Some(album_id) },
        cover_url,
        title,
        artist,
        album,
        duration_ms,
    })
}

/// Maps both the modern `CgiGetDiss` schema (`title`, `album.name`, `file.media_mid`)
/// and the legacy QZone schema (`songname`, `songmid`, `albummid`).
fn qq_external_song(sv: &Value) -> Option<ExternalSong> {
    let mid = {
        let a = val_str(sv.get("mid").unwrap_or(&Value::Null));
        if a.trim().is_empty() { val_str(sv.get("songmid").unwrap_or(&Value::Null)) } else { a }
    }
    .trim()
    .to_string();
    let title_raw = val_str(sv.get("name").or_else(|| sv.get("title")).unwrap_or(&Value::Null));
    let title = {
        let t = strip_html(&title_raw).trim().to_string();
        if t.is_empty() {
            val_str(sv.get("songname").unwrap_or(&Value::Null)).trim().to_string()
        } else {
            t
        }
    };
    if mid.is_empty() || title.is_empty() {
        return None;
    }
    let artist = sv
        .get("singer")
        .and_then(|v| v.as_array())
        .map(|a| {
            a.iter()
                .filter_map(|s| {
                    let n = val_str(s.get("name").unwrap_or(&Value::Null));
                    if n.trim().is_empty() { None } else { Some(n.trim().to_string()) }
                })
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default();
    let album = val_str(
        sv.get("album")
            .and_then(|a| a.get("name"))
            .or_else(|| sv.get("albumname"))
            .unwrap_or(&Value::Null),
    )
    .trim()
    .to_string();
    let interval = val_i64(sv.get("interval").unwrap_or(&Value::Null));
    let duration_ms = if interval > 10_000 { interval } else { interval * 1000 };
    let media_mid = [
        sv.pointer("/file/strMediaMid").cloned(),
        sv.pointer("/file/media_mid").cloned(),
        sv.get("strMediaMid").cloned(),
        sv.pointer("/file/str_media_mid").cloned(),
    ]
    .into_iter()
    .flatten()
    .map(|v| val_str(&v).trim().to_string())
    .find(|s| !s.is_empty())
    .unwrap_or_default();
    let extra = if media_mid.is_empty() || media_mid == mid { None } else { Some(media_mid) };
    let album_mid = val_str(
        sv.get("album")
            .and_then(|a| a.get("mid"))
            .or_else(|| sv.get("albummid"))
            .unwrap_or(&Value::Null),
    )
    .trim()
    .to_string();
    let cover_url = if album_mid.is_empty() {
        String::new()
    } else {
        format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{album_mid}.jpg")
    };
    Some(ExternalSong {
        id: mid,
        extra,
        cover_url,
        title,
        artist,
        album,
        duration_ms,
    })
}

fn kugou_gcid_song(v: &Value) -> Option<ExternalSong> {
    let raw_name = val_str(v.get("name").unwrap_or(&Value::Null)).trim().to_string();
    let singer_names: Vec<String> = v
        .get("singerinfo")
        .and_then(|s| s.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| {
                    let n = val_str(x.get("name").unwrap_or(&Value::Null)).trim().to_string();
                    if n.is_empty() {
                        None
                    } else {
                        Some(n)
                    }
                })
                .collect()
        })
        .unwrap_or_default();
    let (file_title, file_artist) = split_song_filename(&raw_name);
    let title = {
        let t = val_str(v.get("songname").unwrap_or(&Value::Null)).trim().to_string();
        if t.is_empty() {
            file_title
        } else {
            t
        }
    };
    if title.is_empty() {
        return None;
    }
    let artist = if singer_names.is_empty() {
        file_artist
    } else {
        singer_names.join(" / ")
    };
    let album = v
        .get("albuminfo")
        .and_then(|a| a.get("name"))
        .map(|x| val_str(x).trim().to_string())
        .unwrap_or_default();
    let mut duration_ms = val_i64(
        v.get("timelen")
            .or_else(|| v.get("duration"))
            .unwrap_or(&Value::Null),
    );
    if duration_ms > 0 && duration_ms < 10_000 {
        duration_ms *= 1000;
    }
    let hash = {
        let h = val_str(v.get("hash").unwrap_or(&Value::Null)).trim().to_uppercase();
        if h.is_empty() {
            val_str(v.get("FileHash").unwrap_or(&Value::Null)).trim().to_uppercase()
        } else {
            h
        }
    };
    let album_id = {
        let a = val_str(v.get("album_id").unwrap_or(&Value::Null)).trim().to_string();
        if a.is_empty() {
            val_str(v.get("albumid").unwrap_or(&Value::Null)).trim().to_string()
        } else {
            a
        }
    };
    let cover = {
        let c = val_str(v.get("cover").unwrap_or(&Value::Null));
        if c.trim().is_empty() {
            val_str(v.get("album_img").unwrap_or(&Value::Null))
        } else {
            c
        }
    };
    let cover_url = if cover.trim().is_empty() {
        String::new()
    } else {
        kugou_cover(&cover)
    };
    Some(ExternalSong {
        id: hash,
        extra: if album_id.is_empty() || album_id == "0" {
            None
        } else {
            Some(album_id)
        },
        cover_url,
        title,
        artist,
        album,
        duration_ms,
    })
}

fn netease_check(json: &Value) -> Result<(), String> {
    let code = val_i64(json.get("code").unwrap_or(&Value::Null));
    if code == 200 || code == 0 {
        return Ok(());
    }
    let msg = val_str(json.get("message").unwrap_or(&Value::Null));
    let msg = if msg.is_empty() {
        val_str(json.get("msg").unwrap_or(&Value::Null))
    } else {
        msg
    };
    Err(format!(
        "网易云音乐接口错误（code {code}）{}",
        if msg.is_empty() { String::new() } else { format!("：{msg}") }
    ))
}

fn netease_song_from_value(v: &Value) -> Option<ExternalSong> {
    let title = val_str(v.get("name").unwrap_or(&Value::Null)).trim().to_string();
    if title.is_empty() {
        return None;
    }
    let artist = v
        .get("ar")
        .and_then(|a| a.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| {
                    let n = val_str(x.get("name").unwrap_or(&Value::Null));
                    if n.trim().is_empty() {
                        None
                    } else {
                        Some(n)
                    }
                })
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default();
    let album = v
        .get("al")
        .and_then(|a| a.get("name"))
        .map(|x| val_str(x))
        .unwrap_or_default()
        .trim()
        .to_string();
    let duration_ms = val_i64(v.get("dt").unwrap_or(&Value::Null));
    let id = val_str(v.get("id").unwrap_or(&Value::Null)).trim().to_string();
    let cover_url = v
        .get("al")
        .and_then(|a| a.get("picUrl"))
        .map(|p| normalize_url(&val_str(p)))
        .unwrap_or_default();
    Some(ExternalSong {
        id,
        extra: None,
        cover_url,
        title,
        artist,
        album,
        duration_ms,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_url_from_share_text() {
        let text = "分享周杰伦的歌单《十一月的萧邦》https://music.163.com/playlist?id=123456，（来自@网易云音乐）";
        assert_eq!(
            extract_first_url(text).as_deref(),
            Some("https://music.163.com/playlist?id=123456")
        );
        let text2 = "我分享的酷狗歌单 https://www.kugou.com/yy/special/single/6409645.html 快听";
        assert_eq!(
            extract_first_url(text2).as_deref(),
            Some("https://www.kugou.com/yy/special/single/6409645.html")
        );
        assert_eq!(extract_first_url("BV1xx411c7mD"), None);
    }

    #[test]
    fn parses_netease_links() {
        assert_eq!(
            parse_netease_link("https://music.163.com/playlist?id=6946225463"),
            Some(NeteaseTarget::Playlist("6946225463".into()))
        );
        assert_eq!(
            parse_netease_link("https://music.163.com/#/playlist?id=3778678"),
            Some(NeteaseTarget::Playlist("3778678".into()))
        );
        assert_eq!(
            parse_netease_link("https://y.music.163.com/m/playlist?id=3778678&userid=1"),
            Some(NeteaseTarget::Playlist("3778678".into()))
        );
        assert_eq!(
            parse_netease_link("https://music.163.com/song?id=186016"),
            Some(NeteaseTarget::Song("186016".into()))
        );
        assert_eq!(
            parse_netease_link("https://music.163.com/#/song?id=186016"),
            Some(NeteaseTarget::Song("186016".into()))
        );
        assert_eq!(parse_netease_link("https://y.qq.com/n/ryqq/playlist/123"), None);
        assert_eq!(platform_for_url("https://163cn.tv/abc"), Some("netease"));
    }

    #[test]
    fn parses_qq_links() {
        assert_eq!(
            parse_qq_link("https://y.qq.com/n/ryqq/playlist/3805603854"),
            Some("3805603854".into())
        );
        assert_eq!(
            parse_qq_link("https://i.y.qq.com/n2/m/share/details/taoge.html?id=3805603854&ADTAG=wxfshare"),
            Some("3805603854".into())
        );
        assert_eq!(parse_qq_link("https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV"), None);
        assert_eq!(platform_for_url("https://c6.y.qq.com/base/fcgi-bin/u?__=abc"), Some("qq"));
    }

    #[test]
    fn parses_kugou_links() {
        assert_eq!(
            parse_kugou_link("https://www.kugou.com/yy/special/single/6409645.html"),
            Some("6409645".into())
        );
        assert_eq!(
            parse_kugou_link("https://m.kugou.com/plist/list/3tdppbc?json=true"),
            Some("3tdppbc".into())
        );
        assert_eq!(
            parse_kugou_link("https://m3ws.kugou.com/plist/list/6409645"),
            Some("6409645".into())
        );
        assert_eq!(
            parse_kugou_link("https://m.kugou.com/songlist/gcid_3zg9pt6xzoz0af/?src_cid=3zg9pt6xzoz0af&uid=854963268&chl=link&iszlist=1"),
            Some("gcid_3zg9pt6xzoz0af".into())
        );
        assert_eq!(
            parse_kugou_link("https://m.kugou.com/songlist/?src_cid=3zu0n60yz8z0f9&uid=123"),
            Some("gcid_3zu0n60yz8z0f9".into())
        );
        assert_eq!(
            parse_kugou_link("https://m.kugou.com/songlist/?global_specialid=collection_3_1863870844_4_0"),
            Some("collection_3_1863870844_4_0".into())
        );
        assert_eq!(platform_for_url("https://t1.kugou.com/abc"), Some("kugou"));
        assert_eq!(is_short_link("https://t1.kugou.com/abc"), true);
    }

    #[test]
    fn splits_kugou_filenames() {
        assert_eq!(split_song_filename("周杰伦 - 晴天"), ("晴天".into(), "周杰伦".into()));
        assert_eq!(
            split_song_filename("周杰伦、张惠妹 - 不该 (with aMEI)"),
            ("不该 (with aMEI)".into(), "周杰伦、张惠妹".into())
        );
        assert_eq!(split_song_filename("晴天"), ("晴天".into(), String::new()));
        assert_eq!(split_song_filename("A - B - C"), ("B - C".into(), "A".into()));
    }

    #[test]
    fn parses_embedded_kugou_json() {
        let html = r#"<script>var data=[{"filename":"周杰伦 - 晴天","duration":269000,"singername":"周杰伦","songname":"晴天","album_name":"叶惠美"}], specialData={"x":1}; var specialInfo = {"specialname":"测试歌单","nickname":"小明","imgurl":"http://imge.kugou.com/{size}/a.jpg","intro":"简介","songcount":1};</script>"#;
        let data = extract_json_value_after(html, "var data=").unwrap();
        assert_eq!(data.as_array().unwrap().len(), 1);
        let info = extract_json_value_after(html, "var specialInfo =").unwrap();
        assert_eq!(val_str(&info["specialname"]), "测试歌单");
        assert_eq!(kugou_cover("http://imge.kugou.com/soft/collection/{size}/a.jpg"), "https://imge.kugou.com/soft/collection/400/a.jpg");
    }

    #[test]
    fn cleans_descriptions() {
        assert_eq!(
            clean_description("第一行<br>第二行 &amp; 更多&nbsp;内容\n\n结束"),
            "第一行第二行 & 更多 内容 结束"
        );
        let long = "a".repeat(300);
        assert_eq!(clean_description(&long).chars().count(), 180);
    }

    #[test]
    fn maps_netease_song() {
        let v: Value = serde_json::from_str(
            r#"{"id":186016,"name":"晴天","ar":[{"name":"周杰伦"}],"al":{"name":"叶惠美","picUrl":"http://p1.music.126.net/a.jpg"},"dt":269000}"#,
        )
        .unwrap();
        let s = netease_song_from_value(&v).unwrap();
        assert_eq!(s.id, "186016");
        assert_eq!(s.extra, None);
        assert_eq!(s.cover_url, "https://p1.music.126.net/a.jpg");
        assert_eq!(s.title, "晴天");
        assert_eq!(s.artist, "周杰伦");
        assert_eq!(s.album, "叶惠美");
        assert_eq!(s.duration_ms, 269000);
        assert!(netease_song_from_value(&json!({"name": ""})).is_none());
    }

    #[test]
    fn maps_qq_song_modern_and_legacy() {
        let modern: Value = serde_json::from_str(
            r#"{"mid":"0039MnYb0qxYhV","name":"晴天","title":"晴天","singer":[{"name":"周杰伦"}],"album":{"name":"叶惠美","mid":"000MkMni19ClKG"},"interval":269,"file":{"media_mid":"0039MnYb0qxYhV","strMediaMid":"FLAC_MEDIA"}}"#,
        )
        .unwrap();
        let s = qq_external_song(&modern).unwrap();
        assert_eq!(s.id, "0039MnYb0qxYhV");
        assert_eq!(s.title, "晴天");
        assert_eq!(s.artist, "周杰伦");
        assert_eq!(s.album, "叶惠美");
        assert_eq!(s.duration_ms, 269000);
        assert_eq!(s.extra.as_deref(), Some("FLAC_MEDIA"));
        assert!(s.cover_url.contains("000MkMni19ClKG"));

        let legacy: Value = serde_json::from_str(
            r#"{"songmid":"003abc","songname":"江南","singer":[{"name":"林俊杰"}],"albumname":"第二天堂","albummid":"ALB1","interval":240,"strMediaMid":"003abc"}"#,
        )
        .unwrap();
        let s2 = qq_external_song(&legacy).unwrap();
        assert_eq!(s2.id, "003abc");
        assert_eq!(s2.title, "江南");
        assert_eq!(s2.album, "第二天堂");
        assert_eq!(s2.duration_ms, 240000);
        assert_eq!(s2.extra, None);
        assert!(qq_external_song(&json!({"title": "无mid"})).is_none());
    }

    #[test]
    fn maps_kugou_gcid_song() {
        let v: Value = serde_json::from_str(
            r#"{"hash":"b3a52a7a958bf0aed0ebfba2e9a818b7","name":"周杰伦 - 晴天","album_id":"966846","timelen":269000,"cover":"http://imge.kugou.com/stdmusic/{size}/a.jpg","singerinfo":[{"name":"周杰伦"}],"albuminfo":{"name":"叶惠美"}}"#,
        )
        .unwrap();
        let s = kugou_gcid_song(&v).unwrap();
        assert_eq!(s.id, "B3A52A7A958BF0AED0EBFBA2E9A818B7");
        assert_eq!(s.extra.as_deref(), Some("966846"));
        assert_eq!(s.title, "晴天");
        assert_eq!(s.artist, "周杰伦");
        assert_eq!(s.album, "叶惠美");
        assert_eq!(s.duration_ms, 269000);
        assert_eq!(s.cover_url, "https://imge.kugou.com/stdmusic/400/a.jpg");
    }
}

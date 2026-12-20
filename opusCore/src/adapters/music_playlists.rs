//! Read-only playlist link adapters for mainstream Chinese music platforms
//! (网易云音乐 / QQ音乐 / 酷狗音乐).
//!
//! These adapters read the public metadata (name, cover, song list) of a
//! playlist link. Each song carries its platform-native playback id so the
//! importer can turn it into an LX-source track directly.

use std::collections::{HashMap, HashSet};

use reqwest::blocking::Client;
use serde_json::{json, Value};

use crate::cache::now_secs;
use crate::http::{
    browser_json_headers, build_client, decode_entities, header_map, strip_html, val_i64, val_str,
};
use crate::model::normalize_url;

/// Upper bound of songs read from one external playlist.
pub const MAX_EXTERNAL_TRACKS: usize = 500;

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
            return self.kugou_playlist(&id);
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

    fn netease_song_details(&self, ids: &[String]) -> Result<Vec<(String, ExternalSong)>, String> {
        // `ids` are NetEase song ids; details carry the same id plus cover art.

        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut out: Vec<(String, ExternalSong)> = Vec::new();
        for chunk in ids.chunks(100) {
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
        let track_ids: Vec<String> = pl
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
        let inline_tracks: Vec<ExternalSong> = pl
            .get("tracks")
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(netease_song_from_value).collect())
            .unwrap_or_default();
        let total = track_ids
            .len()
            .max(inline_tracks.len())
            .max(val_i64(pl.get("trackCount").unwrap_or(&Value::Null)) as usize);

        let mut songs: Vec<ExternalSong> = Vec::new();
        if !track_ids.is_empty() {
            let limited: Vec<String> = track_ids.iter().take(MAX_EXTERNAL_TRACKS).cloned().collect();
            if let Ok(details) = self.netease_song_details(&limited) {
                for (_, song) in details {
                    songs.push(song);
                }
            }
            if songs.is_empty() {
                songs = inline_tracks;
            }
        } else {
            songs = inline_tracks;
        }
        if songs.is_empty() {
            return Err("网易云歌单中没有可导入的歌曲".into());
        }
        let truncated = total > songs.len();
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
        })
    }

    fn netease_song(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let details = self.netease_song_details(&[id.to_string()])?;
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
        })
    }

    // ───────────── QQ Music ─────────────

    fn qq_playlist(&self, id: &str) -> Result<ExternalPlaylist, String> {
        let referer = format!("https://y.qq.com/n/ryqq/playlist/{id}");
        let url = format!(
            "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid={id}&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        );
        let resp = self
            .client
            .get(&url)
            .headers(browser_json_headers(&referer, "https://y.qq.com"))
            .send()
            .map_err(|e| format!("QQ音乐请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("QQ音乐响应读取失败: {e}"))?;
        let json: Value =
            serde_json::from_str(&text).map_err(|_| format!("QQ音乐返回异常（HTTP {}）", status.as_u16()))?;
        let code = val_i64(json.get("code").unwrap_or(&Value::Null));
        if code != 0 {
            let mut detail = val_str(json.get("msg").unwrap_or(&Value::Null));
            if detail.trim().is_empty() {
                detail = val_str(json.get("message").unwrap_or(&Value::Null));
            }
            let detail = detail.trim();
            return Err(format!(
                "QQ音乐接口错误（code {code}）{}",
                if detail.is_empty() { String::new() } else { format!("：{detail}") }
            ));
        }
        let cd = json
            .get("cdlist")
            .and_then(|v| v.as_array())
            .and_then(|a| a.first())
            .ok_or("QQ音乐歌单不存在、未公开或需要登录")?;
        let name = {
            let s = val_str(cd.get("dissname").unwrap_or(&Value::Null)).trim().to_string();
            if s.is_empty() {
                format!("QQ音乐歌单 {id}")
            } else {
                s
            }
        };
        let creator = val_str(cd.get("nickname").unwrap_or(&Value::Null));
        let description = clean_description(&val_str(cd.get("desc").unwrap_or(&Value::Null)));
        let cover_url = normalize_url(&val_str(cd.get("logo").unwrap_or(&Value::Null)));
        let total = val_i64(cd.get("total_song_num").unwrap_or(&Value::Null))
            .max(val_i64(cd.get("songnum").unwrap_or(&Value::Null))) as usize;
        let mut songs: Vec<ExternalSong> = Vec::new();
        if let Some(arr) = cd.get("songlist").and_then(|v| v.as_array()) {
            for sv in arr {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                let title = val_str(sv.get("songname").unwrap_or(&Value::Null)).trim().to_string();
                if title.is_empty() {
                    continue;
                }
                let artist = sv
                    .get("singer")
                    .and_then(|v| v.as_array())
                    .map(|a| {
                        a.iter()
                            .filter_map(|s| {
                                let n = val_str(s.get("name").unwrap_or(&Value::Null));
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
                let album = val_str(sv.get("albumname").unwrap_or(&Value::Null)).trim().to_string();
                let duration_ms = val_i64(sv.get("interval").unwrap_or(&Value::Null)) * 1000;
                let mid = {
                    let a = val_str(sv.get("songmid").unwrap_or(&Value::Null));
                    if a.trim().is_empty() { val_str(sv.get("mid").unwrap_or(&Value::Null)) } else { a }
                };
                let mid = mid.trim().to_string();
                let media_mid = {
                    let a = val_str(sv.get("strMediaMid").unwrap_or(&Value::Null));
                    if a.trim().is_empty() { val_str(sv.pointer("/file/strMediaMid").unwrap_or(&Value::Null)) } else { a }
                };
                let media_mid = media_mid.trim().to_string();
                let extra = if media_mid.is_empty() || media_mid == mid { None } else { Some(media_mid) };
                let album_mid = val_str(sv.get("albummid").unwrap_or(&Value::Null)).trim().to_string();
                let cover_url = if album_mid.is_empty() {
                    String::new()
                } else {
                    format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{album_mid}.jpg")
                };
                songs.push(ExternalSong {
                    id: mid,
                    extra,
                    cover_url,
                    title,
                    artist,
                    album,
                    duration_ms,
                });
            }
        }
        if songs.is_empty() {
            return Err("QQ音乐歌单中没有可导入的歌曲".into());
        }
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
        })
    }

    // ───────────── Kugou ─────────────

    fn kugou_playlist(&self, id_or_encoded: &str) -> Result<ExternalPlaylist, String> {
        if id_or_encoded.starts_with("gcid_") {
            return self.kugou_gcid(id_or_encoded);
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
    /// The H5 page embeds `window.$output` with only the first 10 songs, the
    /// creator uid and the playlist name. The full list lives in the user's
    /// "喜欢的音乐" collection (`collection_3_<uid>_<n>_0`), so probe a handful
    /// of slots, validate uid + name (+ overlapping hashes), then paginate the
    /// signed gateway API.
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
            .map(|s| s.id.clone())
            .collect();

        let uid_ok = !uid.is_empty() && uid != "0";
        if uid_ok && !embedded.is_empty() {
            let page_l = page_name.to_lowercase();
            let mut best: Option<(i64, String, Value)> = None;
            for idx in 1..=5 {
                let gid = format!("collection_3_{uid}_{idx}_0");
                let Ok(v) = self.kugou_collection_page(&gid, 0, 100) else {
                    continue;
                };
                let Some(li) = v.pointer("/data/list_info") else {
                    continue;
                };
                let api_uid = val_str(li.get("list_create_userid").unwrap_or(&Value::Null))
                    .trim()
                    .to_string();
                if !api_uid.is_empty() && api_uid != uid {
                    continue;
                }
                let api_name = val_str(li.get("name").unwrap_or(&Value::Null)).trim().to_string();
                let api_l = api_name.to_lowercase();
                if page_l.is_empty() || api_l.is_empty() {
                    continue;
                }
                if !(api_l == page_l || api_l.contains(&page_l) || page_l.contains(&api_l)) {
                    continue;
                }
                let count = val_i64(v.pointer("/data/count").unwrap_or(&Value::Null))
                    .max(val_i64(li.get("count").unwrap_or(&Value::Null)))
                    .max(0) as usize;
                let overlap = v
                    .pointer("/data/songs")
                    .and_then(|s| s.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter(|s| {
                                let h = val_str(s.get("hash").unwrap_or(&Value::Null))
                                    .trim()
                                    .to_uppercase();
                                !h.is_empty() && embedded_hashes.contains(&h)
                            })
                            .count()
                    })
                    .unwrap_or(0);
                let mut score = count as i64;
                if api_l == page_l {
                    score += 1_000_000_000;
                }
                if overlap > 0 {
                    score += 500_000_000;
                }
                if best.as_ref().map(|(s, _, _)| score > *s).unwrap_or(true) {
                    best = Some((score, gid, v));
                }
            }
            if let Some((_, gid, first_page)) = best {
                let mut songs: Vec<ExternalSong> = Vec::new();
                let mut seen: HashSet<String> = HashSet::new();
                let mut shielded = 0usize;
                let mut total = val_i64(first_page.pointer("/data/count").unwrap_or(&Value::Null)).max(0) as usize;
                let push_page = |v: &Value,
                                     songs: &mut Vec<ExternalSong>,
                                     seen: &mut HashSet<String>,
                                     total: &mut usize,
                                     shielded: &mut usize| {
                    if let Some(arr) = v.pointer("/data/songs").and_then(|s| s.as_array()) {
                        for sv in arr {
                            let Some(song) = kugou_gcid_song(sv) else {
                                // Unplayable / region-locked entries only carry {fileid, shield:1}.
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
                    let c = val_i64(v.pointer("/data/count").unwrap_or(&Value::Null)).max(0) as usize;
                    if c > *total {
                        *total = c;
                    }
                };
                push_page(&first_page, &mut songs, &mut seen, &mut total, &mut shielded);
                let pagesize = 100usize;
                let mut begin = pagesize;
                while songs.len() < MAX_EXTERNAL_TRACKS
                    && (total == 0 || begin < total)
                    && begin < 5000
                {
                    let Ok(page) = self.kugou_collection_page(&gid, begin, pagesize) else {
                        break;
                    };
                    let before = songs.len();
                    push_page(&page, &mut songs, &mut seen, &mut total, &mut shielded);
                    if songs.len() == before {
                        break;
                    }
                    begin += pagesize;
                }
                if !songs.is_empty() {
                    let name = if page_name.is_empty() {
                        val_str(first_page.pointer("/data/list_info/name").unwrap_or(&Value::Null))
                            .trim()
                            .to_string()
                    } else {
                        page_name.clone()
                    };
                    let api_creator = val_str(
                        first_page
                            .pointer("/data/list_info/list_create_username")
                            .unwrap_or(&Value::Null),
                    )
                    .trim()
                    .to_string();
                    let cover = if page_cover.is_empty() {
                        kugou_cover(&val_str(
                            first_page.pointer("/data/list_info/pic").unwrap_or(&Value::Null),
                        ))
                    } else {
                        page_cover.clone()
                    };
                    let total = total
                        .max(page_count)
                        .saturating_sub(shielded)
                        .max(songs.len());
                    let truncated = total > songs.len();
                    return Ok(ExternalPlaylist {
                        platform: "kugou",
                        platform_label: "酷狗音乐",
                        name,
                        creator: if creator.is_empty() { api_creator } else { creator },
                        cover_url: cover,
                        description,
                        total,
                        songs,
                        truncated,
                    });
                }
            }
        }

        // Fallback: the H5 page embeds the first 10 songs when the collection
        // cannot be probed.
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
        })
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
        let mut total = meta.total;
        let pagesize = 100usize;
        let mut page = 1usize;
        while songs.len() < MAX_EXTERNAL_TRACKS && page <= 5 {
            let json = self.kugou_json(&format!(
                "http://mobilecdn.kugou.com/api/v3/special/song?specialid={numeric_id}&page={page}&pagesize={pagesize}&version=9108"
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
            let api_total = val_i64(data.get("total").unwrap_or(&Value::Null)) as usize;
            if api_total > 0 {
                total = total.max(api_total);
            }
            let info = data.get("info").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            if info.is_empty() {
                break;
            }
            for v in &info {
                if songs.len() >= MAX_EXTERNAL_TRACKS {
                    break;
                }
                let filename = val_str(v.get("filename").unwrap_or(&Value::Null));
                let (file_title, file_artist) = split_song_filename(&filename);
                let title = file_title.trim().to_string();
                let artist = file_artist.trim().to_string();
                if title.is_empty() {
                    continue;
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
            if info.len() < pagesize {
                break;
            }
            page += 1;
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
        let truncated = total > songs.len();
        Ok(ExternalPlaylist {
            platform: "kugou",
            platform_label: "酷狗音乐",
            name,
            creator: meta.creator,
            cover_url: meta.cover_url,
            description: meta.description,
            total: total.max(songs.len()),
            songs,
            truncated,
        })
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
        if let Some(items) = data.as_array() {
            for v in items.iter().take(MAX_EXTERNAL_TRACKS) {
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
        let truncated = total > songs.len() || songs.len() >= MAX_EXTERNAL_TRACKS;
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
    let album = {
        let a = v
            .get("albuminfo")
            .and_then(|a| a.get("name"))
            .map(|x| val_str(x).trim().to_string())
            .unwrap_or_default();
        if a.is_empty() {
            val_str(v.get("remark").unwrap_or(&Value::Null)).trim().to_string()
        } else {
            a
        }
    };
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

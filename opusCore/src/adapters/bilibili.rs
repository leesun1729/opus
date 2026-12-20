use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use reqwest::blocking::Client;
use reqwest::header::REFERER;
use serde_json::Value;

use crate::cache::now_secs;
use crate::http::{
    browser_json_headers, build_client, header_map, parse_clock_ms, strip_html, val_i64, val_str, UA_WEB,
};
use crate::model::{normalize_url, Track};

const WBI_TAB: [usize; 64] = [
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28,
    14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25,
    54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
];

const API_NAV: &str = "https://api.bilibili.com/x/web-interface/nav";
const API_SEARCH: &str = "https://api.bilibili.com/x/web-interface/search/all/v2";
const API_VIEW: &str = "https://api.bilibili.com/x/web-interface/view";
const API_PLAYURL: &str = "https://api.bilibili.com/x/player/playurl";
const API_FAV_LIST: &str = "https://api.bilibili.com/x/v3/fav/resource/list";

#[derive(Clone, Debug)]
pub struct PageInfo {
    pub cid: i64,
    pub page: i64,
    pub part: String,
    pub duration_ms: i64,
}

#[derive(Clone, Debug)]
pub struct VideoInfo {
    pub bvid: String,
    pub title: String,
    pub artist: String,
    pub cover_url: String,
    pub duration_ms: i64,
    pub cid: Option<i64>,
    pub desc: String,
    pub pages: Vec<PageInfo>,
}

#[derive(Clone, Debug)]
pub struct StreamInfo {
    pub url: String,
    pub backups: Vec<String>,
    pub quality: String,
    pub bitrate: Option<i64>,
    pub codec: String,
    pub duration_ms: i64,
    pub referer: String,
    pub info: VideoInfo,
}

pub struct Bilibili {
    client: Client,
    wbi: Mutex<Option<(String, Instant)>>,
    warmed: Mutex<bool>,
}

impl Bilibili {
    pub fn new() -> Self {
        Bilibili {
            client: build_client(25, true),
            wbi: Mutex::new(None),
            warmed: Mutex::new(false),
        }
    }

    fn warm_session(&self) {
        let mut warmed = self.warmed.lock().unwrap();
        if *warmed {
            return;
        }
        // Seed buvid3 / b_nut cookies. Ignore failures: the APIs below report
        // their own errors.
        let _ = self
            .client
            .get("https://www.bilibili.com/")
            .headers(header_map(&[("Accept", "text/html,application/xhtml+xml")]))
            .send();
        *warmed = true;
    }

    fn mixin_key(&self) -> Result<String, String> {
        if let Some((key, at)) = self.wbi.lock().unwrap().clone() {
            if at.elapsed() < Duration::from_secs(10 * 3600) {
                return Ok(key);
            }
        }
        self.warm_session();
        let nav: Value = self
            .client
            .get(API_NAV)
            .header(REFERER, "https://www.bilibili.com/")
            .send()
            .map_err(|e| format!("bilibili nav 请求失败: {e}"))?
            .json()
            .map_err(|e| format!("bilibili nav 响应解析失败: {e}"))?;
        let img = nav
            .pointer("/data/wbi_img/img_url")
            .and_then(|v| v.as_str())
            .ok_or("bilibili nav 未返回 wbi_img")?;
        let sub = nav
            .pointer("/data/wbi_img/sub_url")
            .and_then(|v| v.as_str())
            .ok_or("bilibili nav 未返回 wbi_img")?;
        let file_stem = |u: &str| -> String {
            u.rsplit('/')
                .next()
                .unwrap_or(u)
                .split('.')
                .next()
                .unwrap_or(u)
                .to_string()
        };
        let raw = format!("{}{}", file_stem(img), file_stem(sub));
        let mut mixin = String::with_capacity(32);
        for i in 0..32 {
            let idx = *WBI_TAB.get(i).unwrap_or(&0);
            if let Some(ch) = raw.chars().nth(idx) {
                mixin.push(ch);
            }
        }
        if mixin.len() < 32 {
            return Err("bilibili wbi key 长度异常".into());
        }
        *self.wbi.lock().unwrap() = Some((mixin.clone(), Instant::now()));
        Ok(mixin)
    }

    fn signed_params(&self, params: &[(&str, String)]) -> Result<Vec<(String, String)>, String> {
        let mixin = self.mixin_key()?;
        let mut map: HashMap<String, String> = HashMap::new();
        for (k, v) in params {
            let cleaned: String = v.chars().filter(|c| !matches!(c, '!' | '\'' | '(' | ')' | '*')).collect();
            map.insert((*k).to_string(), cleaned);
        }
        map.insert("wts".into(), now_secs().to_string());
        let mut pairs: Vec<(String, String)> = map.into_iter().collect();
        pairs.sort_by(|a, b| a.0.cmp(&b.0));
        let mut ser = url::form_urlencoded::Serializer::new(String::new());
        for (k, v) in &pairs {
            ser.append_pair(k, v);
        }
        let query = ser.finish();
        let w_rid = format!("{:x}", md5::compute(format!("{query}{mixin}").as_bytes()));
        pairs.push(("w_rid".into(), w_rid));
        Ok(pairs)
    }

    fn get_json(&self, url: &str, params: &[(&str, String)], referer: &str) -> Result<Value, String> {
        let signed = self.signed_params(params)?;
        let resp = self
            .client
            .get(url)
            .query(&signed)
            .headers(browser_json_headers(referer, "https://www.bilibili.com"))
            .send()
            .map_err(|e| format!("Bilibili 请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("Bilibili 读取响应失败: {e}"))?;
        if !status.is_success() {
            return Err(format!("Bilibili HTTP {}", status.as_u16()));
        }
        // Anti-bot pages are HTML; surface a clear message instead of a JSON error.
        if text.trim_start().starts_with('<') {
            return Err("Bilibili 返回了风控页面，请稍后重试".into());
        }
        let json: Value = serde_json::from_str(&text).map_err(|e| format!("Bilibili JSON 解析失败: {e}"))?;
        let code = json.get("code").and_then(|c| c.as_i64()).unwrap_or(0);
        if code != 0 {
            let msg = json.get("message").and_then(|m| m.as_str()).unwrap_or("unknown error");
            return Err(format!("Bilibili API 错误 {code}: {msg}"));
        }
        Ok(json)
    }

    pub fn warmup(&self) -> Result<(), String> {
        self.mixin_key().map(|_| ())
    }

    pub fn search(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let q = query.trim();
        if q.is_empty() {
            return Ok(Vec::new());
        }
        let limit = limit.clamp(1, 20);
        let params = vec![("keyword", q.to_string()), ("page", "1".to_string()), ("pagesize", "20".to_string())];
        let json = match self.get_json(API_SEARCH, &params, "https://search.bilibili.com/") {
            Ok(j) => j,
            Err(first_err) => {
                // Older unsigned endpoint occasionally succeeds when WBI search is rate limited.
                let unsigned = vec![("keyword", q.to_string()), ("page", "1".to_string())];
                let resp = self
                    .client
                    .get(API_SEARCH)
                    .query(&unsigned)
                    .headers(browser_json_headers("https://search.bilibili.com/", "https://www.bilibili.com"))
                    .send()
                    .map_err(|_| first_err.clone())?;
                let text = resp.text().map_err(|_| first_err.clone())?;
                if text.trim_start().starts_with('<') {
                    return Err(first_err);
                }
                let v: Value = serde_json::from_str(&text).map_err(|_| first_err.clone())?;
                if v.get("code").and_then(|c| c.as_i64()).unwrap_or(-1) != 0 {
                    return Err(first_err);
                }
                v
            }
        };
        let mut tracks = Vec::new();
        let sections = json.pointer("/data/result").and_then(|r| r.as_array()).cloned().unwrap_or_default();
        for section in sections {
            if section.get("result_type").and_then(|v| v.as_str()) != Some("video") {
                continue;
            }
            let items = section.get("data").and_then(|d| d.as_array()).cloned().unwrap_or_default();
            for item in items {
                if tracks.len() >= limit {
                    break;
                }
                if let Some(t) = parse_search_item(&item) {
                    tracks.push(t);
                }
            }
            if tracks.len() >= limit {
                break;
            }
        }
        Ok(tracks)
    }

    pub fn video_info(&self, bvid: &str) -> Result<VideoInfo, String> {
        let params = vec![("bvid", bvid.to_string())];
        let referer = format!("https://www.bilibili.com/video/{bvid}");
        let json = self.get_json(API_VIEW, &params, &referer)?;
        let data = json.get("data").ok_or("Bilibili view 无 data")?;
        let pages = data
            .get("pages")
            .and_then(|p| p.as_array())
            .map(|arr| {
                arr.iter()
                    .map(|p| PageInfo {
                        cid: val_i64(p.get("cid").unwrap_or(&Value::Null)),
                        page: val_i64(p.get("page").unwrap_or(&Value::Null)),
                        part: val_str(p.get("part").unwrap_or(&Value::Null)),
                        duration_ms: val_i64(p.get("duration").unwrap_or(&Value::Null)) * 1000,
                    })
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        let cid = data.get("cid").and_then(|c| c.as_i64()).or_else(|| pages.first().map(|p| p.cid));
        let cover = normalize_url(data.get("pic").and_then(|p| p.as_str()).unwrap_or(""));
        Ok(VideoInfo {
            bvid: data.get("bvid").and_then(|b| b.as_str()).unwrap_or(bvid).to_string(),
            title: data.get("title").and_then(|t| t.as_str()).unwrap_or(bvid).to_string(),
            artist: data.pointer("/owner/name").and_then(|n| n.as_str()).unwrap_or("").to_string(),
            cover_url: cover,
            duration_ms: data.get("duration").and_then(|d| d.as_i64()).unwrap_or(0) * 1000,
            cid,
            desc: data.get("desc").and_then(|d| d.as_str()).unwrap_or("").to_string(),
            pages,
        })
    }

    /// Build tracks for a video URL/BV: one per part when the video has multiple pages.
    pub fn video_tracks(&self, bvid: &str) -> Result<(VideoInfo, Vec<Track>), String> {
        let info = self.video_info(bvid)?;
        let multi = info.pages.len() > 1;
        let mut tracks = Vec::new();
        if info.pages.is_empty() {
            tracks.push(Track {
                id: info.bvid.clone(),
                source: "bilibili".into(),
                title: info.title.clone(),
                artist: info.artist.clone(),
                album: String::new(),
                duration_ms: info.duration_ms,
                cover_url: info.cover_url.clone(),
                local_path: None,
                artwork_path: None,
                preview: false,
                play_count: None,
                extra: None,
            });
        } else {
            for page in &info.pages {
                let title = if multi {
                    let part = page.part.trim();
                    if part.is_empty() || part == info.title.trim() {
                        format!("{} · P{}", info.title, page.page)
                    } else {
                        format!("{} · {}", info.title, part)
                    }
                } else {
                    info.title.clone()
                };
                tracks.push(Track {
                    id: if multi {
                        format!("{}:{}", info.bvid, page.cid)
                    } else {
                        info.bvid.clone()
                    },
                    source: "bilibili".into(),
                    title,
                    artist: info.artist.clone(),
                    album: if multi { format!("{} · P{}", info.bvid, page.page) } else { String::new() },
                    duration_ms: if page.duration_ms > 0 { page.duration_ms } else { info.duration_ms },
                    cover_url: info.cover_url.clone(),
                    local_path: None,
                    artwork_path: None,
                    preview: false,
                    play_count: None,
                    extra: None,
                });
            }
        }
        Ok((info, tracks))
    }

    pub fn resolve_stream(&self, raw_id: &str) -> Result<StreamInfo, String> {
        let (bvid, explicit_cid) = match raw_id.split_once(':') {
            Some((b, c)) => (b.to_string(), c.parse::<i64>().ok()),
            None => (raw_id.to_string(), None),
        };
        let info = self.video_info(&bvid)?;
        let cid = explicit_cid.or(info.cid).ok_or("Bilibili 视频缺少 cid")?;
        let referer = format!("https://www.bilibili.com/video/{bvid}");
        let params = vec![
            ("bvid", bvid.clone()),
            ("cid", cid.to_string()),
            ("fnval", "4048".to_string()),
            ("qn", "127".to_string()),
            ("fourk", "1".to_string()),
        ];
        let json = self.get_json(API_PLAYURL, &params, &referer)?;
        let data = json.get("data").ok_or("Bilibili playurl 无 data")?;
        let dash_duration_ms = data
            .get("dash")
            .and_then(|d| d.get("duration"))
            .and_then(|d| d.as_i64())
            .map(|s| s * 1000)
            .unwrap_or(info.duration_ms);

        let mut candidates: Vec<StreamInfo> = Vec::new();

        // 1) Hi-Res / FLAC stream, if offered.
        if let Some(audio) = data.pointer("/dash/flac/audio").filter(|a| a.is_object()) {
            if let Some(url) = pick_url(audio, &["baseUrl", "base_url", "url"]) {
                let bandwidth = audio.get("bandwidth").and_then(|b| b.as_i64());
                candidates.push(StreamInfo {
                    url,
                    backups: pick_backups(audio),
                    quality: "FLAC 无损".into(),
                    bitrate: bandwidth.map(|b| b / 1000),
                    codec: audio.get("codecs").and_then(|c| c.as_str()).unwrap_or("flac").to_string(),
                    duration_ms: dash_duration_ms,
                    referer: referer.clone(),
                    info: info.clone(),
                });
            }
        }
        // 2) Dolby audio, if offered.
        if let Some(audio) = data.pointer("/dash/dolby/audio").filter(|a| a.is_array()) {
            for a in audio.as_array().unwrap_or(&vec![]) {
                if let Some(url) = pick_url(a, &["baseUrl", "base_url", "url"]) {
                    let bandwidth = a.get("bandwidth").and_then(|b| b.as_i64());
                    candidates.push(StreamInfo {
                        url,
                        backups: pick_backups(a),
                        quality: "杜比全景声".into(),
                        bitrate: bandwidth.map(|b| b / 1000),
                        codec: a.get("codecs").and_then(|c| c.as_str()).unwrap_or("ec-3").to_string(),
                        duration_ms: dash_duration_ms,
                        referer: referer.clone(),
                        info: info.clone(),
                    });
                }
            }
        }
        // 3) Regular DASH audio streams, highest bandwidth first.
        let mut audios: Vec<Value> = data
            .pointer("/dash/audio")
            .and_then(|a| a.as_array())
            .cloned()
            .unwrap_or_default();
        audios.sort_by_key(|a| -a.get("bandwidth").and_then(|b| b.as_i64()).unwrap_or(0));
        for a in audios {
            if let Some(url) = pick_url(&a, &["baseUrl", "base_url", "url"]) {
                let id = a.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
                let bandwidth = a.get("bandwidth").and_then(|b| b.as_i64());
                let quality = match id {
                    30216 => "64 kbps".to_string(),
                    30232 => "128 kbps".to_string(),
                    30280 => "192 kbps".to_string(),
                    30250 => "杜比全景声".to_string(),
                    30251 => "Hi-Res".to_string(),
                    _ => match bandwidth {
                        Some(b) if b >= 500_000 => "Hi-Res".to_string(),
                        Some(b) => format!("{} kbps", b / 1000),
                        None => "标准".to_string(),
                    },
                };
                candidates.push(StreamInfo {
                    url,
                    backups: pick_backups(&a),
                    quality,
                    bitrate: bandwidth.map(|b| b / 1000),
                    codec: a.get("codecs").and_then(|c| c.as_str()).unwrap_or("aac").to_string(),
                    duration_ms: dash_duration_ms,
                    referer: referer.clone(),
                    info: info.clone(),
                });
                break; // highest bandwidth regular audio is enough
            }
        }
        // 4) Legacy durl fallback.
        if candidates.is_empty() {
            if let Some(durl) = data.get("durl").and_then(|d| d.as_array()) {
                if let Some(first) = durl.first() {
                    if let Some(url) = pick_url(first, &["url", "baseUrl", "base_url"]) {
                        candidates.push(StreamInfo {
                            url,
                            backups: pick_backups(first),
                            quality: "标准".into(),
                            bitrate: None,
                            codec: "aac".into(),
                            duration_ms: dash_duration_ms,
                            referer: referer.clone(),
                            info: info.clone(),
                        });
                    }
                }
            }
        }
        candidates.into_iter().next().ok_or_else(|| "Bilibili 未返回可用音频流".to_string())
    }

    pub fn download(&self, url: &str, backups: &[String], referer: &str) -> Result<Vec<u8>, String> {
        let mut urls = vec![url.to_string()];
        urls.extend(backups.iter().cloned());
        let mut last_err = String::from("没有可用的音频地址");
        for u in urls {
            let attempt = self
                .client
                .get(&u)
                .headers(header_map(&[
                    ("Referer", referer),
                    ("Origin", "https://www.bilibili.com"),
                    ("Accept", "*/*"),
                    ("Accept-Language", "zh-CN,zh;q=0.9"),
                ]))
                .send();
            match attempt {
                Ok(resp) if resp.status().is_success() => {
                    if let Some(len) = resp.content_length() {
                        if len > 300 * 1024 * 1024 {
                            last_err = "音频文件过大".into();
                            continue;
                        }
                    }
                    match resp.bytes() {
                        Ok(bytes) if bytes.len() > 2048 => return Ok(bytes.to_vec()),
                        Ok(_) => last_err = "音频流为空".into(),
                        Err(e) => last_err = format!("读取音频流失败: {e}"),
                    }
                }
                Ok(resp) => last_err = format!("音频流 HTTP {}", resp.status().as_u16()),
                Err(e) => last_err = format!("音频流下载失败: {e}"),
            }
        }
        Err(last_err)
    }

    pub fn favorites(&self, fid: &str) -> Result<(String, Vec<Track>, Option<String>), String> {
        let mut all_tracks: Vec<Track> = Vec::new();
        let mut folder_title = format!("B站收藏夹 {fid}");
        let mut upper = String::new();
        let mut note: Option<String> = None;
        let mut page = 1;
        while page <= 10 && all_tracks.len() < 300 {
            let params = vec![
                ("media_id", fid.to_string()),
                ("platform", "web".to_string()),
                ("pn", page.to_string()),
                ("ps", "100".to_string()),
                ("keyword", String::new()),
                ("order", "mtime".to_string()),
                ("type", "0".to_string()),
                ("tid", "0".to_string()),
            ];
            let json = self.get_json(API_FAV_LIST, &params, &format!("https://space.bilibili.com/"))?;
            let data = json.get("data").ok_or("Bilibili 收藏夹无数据")?;
            if page == 1 {
                if let Some(info) = data.get("info") {
                    if let Some(t) = info.get("title").and_then(|t| t.as_str()) {
                        if !t.trim().is_empty() {
                            folder_title = t.trim().to_string();
                        }
                    }
                    if let Some(name) = info.pointer("/upper/name").and_then(|n| n.as_str()) {
                        upper = name.to_string();
                    }
                }
            }
            let medias = data.get("medias").and_then(|m| m.as_array()).cloned().unwrap_or_default();
            if medias.is_empty() {
                if page == 1 && data.get("medias").map(|v| v.is_null()).unwrap_or(true) {
                    note = Some("收藏夹为空或不可见".into());
                }
                break;
            }
            for m in medias {
                let bvid = m.get("bvid").and_then(|b| b.as_str()).unwrap_or("").to_string();
                if bvid.is_empty() {
                    continue; // deleted videos
                }
                let mtype = m.get("type").and_then(|t| t.as_i64()).unwrap_or(2);
                if mtype != 2 {
                    continue; // only regular videos carry a DASH audio stream
                }
                let title = m.get("title").and_then(|t| t.as_str()).unwrap_or("").trim().to_string();
                if title.is_empty() || title == "已失效视频" {
                    continue;
                }
                let artist = m
                    .pointer("/upper/name")
                    .and_then(|n| n.as_str())
                    .unwrap_or("")
                    .to_string();
                let cover = normalize_url(m.get("cover").and_then(|c| c.as_str()).unwrap_or(""));
                let duration_ms = m
                    .get("duration")
                    .and_then(|d| d.as_i64())
                    .map(|d| if d > 100_000 { d } else { d * 1000 })
                    .unwrap_or(0);
                let play_count = m.pointer("/cnt_info/play").and_then(|p| p.as_i64());
                all_tracks.push(Track {
                    id: bvid,
                    source: "bilibili".into(),
                    title,
                    artist,
                    album: String::new(),
                    duration_ms,
                    cover_url: cover,
                    local_path: None,
                    artwork_path: None,
                    preview: false,
                    play_count,
                    extra: None,
                });
            }
            let has_more = data.get("has_more").and_then(|h| h.as_bool()).unwrap_or(false);
            if !has_more || all_tracks.len() >= 300 {
                break;
            }
            page += 1;
        }
        if all_tracks.is_empty() {
            return Err(note.unwrap_or_else(|| "该收藏夹没有可导入的视频".into()));
        }
        Ok((folder_title, all_tracks, upper.into()))
    }
}

fn parse_search_item(item: &Value) -> Option<Track> {
    let bvid = item.get("bvid").and_then(|b| b.as_str()).unwrap_or("").to_string();
    if bvid.is_empty() {
        return None;
    }
    let title = strip_html(item.get("title").and_then(|t| t.as_str()).unwrap_or("")).trim().to_string();
    let artist = item.get("author").and_then(|a| a.as_str()).unwrap_or("").trim().to_string();
    let duration_ms = item
        .get("duration")
        .and_then(|d| d.as_str())
        .map(parse_clock_ms)
        .unwrap_or(0);
    let cover_url = normalize_url(item.get("pic").and_then(|p| p.as_str()).unwrap_or(""));
    let play_count = item.get("play").and_then(|p| {
        p.as_i64()
            .or_else(|| p.as_str().and_then(|s| s.trim().parse::<i64>().ok()))
    });
    Some(Track {
        id: bvid,
        source: "bilibili".into(),
        title,
        artist,
        album: item.get("typename").and_then(|t| t.as_str()).unwrap_or("").to_string(),
        duration_ms,
        cover_url,
        local_path: None,
        artwork_path: None,
        preview: false,
        play_count,
        extra: None,
    })
}

fn pick_url(obj: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(s) = obj.get(*key).and_then(|v| v.as_str()) {
            if !s.trim().is_empty() {
                return Some(normalize_url(s));
            }
        }
    }
    None
}

fn pick_backups(obj: &Value) -> Vec<String> {
    let mut out = Vec::new();
    for key in ["backupUrl", "backup_url"] {
        if let Some(arr) = obj.get(key).and_then(|v| v.as_array()) {
            for v in arr {
                if let Some(s) = v.as_str() {
                    let u = normalize_url(s);
                    if !u.is_empty() {
                        out.push(u);
                    }
                }
            }
        }
    }
    out
}

// Silence unused import warning if UA_WEB is not referenced directly here.
#[allow(dead_code)]
fn _ua() -> &'static str {
    UA_WEB
}

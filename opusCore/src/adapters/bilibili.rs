use std::collections::{HashMap, HashSet};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use reqwest::blocking::Client;
use reqwest::header::REFERER;
use serde_json::Value;

use crate::cache::{looks_like_audio, now_secs, sniff_audio_ext};
use crate::http::{
    browser_json_headers, build_client, header_map, parse_clock_ms, strip_html, val_i64, val_str, UA_WEB,
};
use crate::metadata::probe_bytes_duration_ms;
use crate::model::{fold_styled_ascii, has_hires_or_lossless_tag, normalize_url, Track};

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

#[derive(Clone, Debug)]
pub struct FallbackAudio {
    pub bytes: Vec<u8>,
    pub ext: String,
    pub duration_ms: i64,
    pub quality: String,
    pub bitrate: Option<i64>,
    pub matched_bvid: String,
    pub matched_title: String,
}

#[derive(Clone, Debug)]
pub struct BilibiliFavorites {
    pub title: String,
    pub tracks: Vec<Track>,
    pub upper: String,
    pub skipped_items: usize,
    pub total_media_count: usize,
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
        let mut warmed = self.warmed.lock().unwrap_or_else(|e| e.into_inner());
        if *warmed {
            return;
        }
        // Seed buvid3 / b_nut cookies. Ignore failures: the APIs below report
        // their own errors.
        let _ = self
            .client
            .get("https://www.bilibili.com/")
            .headers(header_map(&[("Accept", "text/html,application/xhtml+xml")]))
            .timeout(Duration::from_secs(5))
            .send();
        *warmed = true;
    }

    fn mixin_key(&self) -> Result<String, String> {
        if let Some((key, at)) = self.wbi.lock().unwrap_or_else(|e| e.into_inner()).clone() {
            if at.elapsed() < Duration::from_secs(10 * 3600) {
                return Ok(key);
            }
        }
        self.warm_session();
        let nav: Value = self
            .client
            .get(API_NAV)
            .header(REFERER, "https://www.bilibili.com/")
            .timeout(Duration::from_secs(6))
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
        *self.wbi.lock().unwrap_or_else(|e| e.into_inner()) = Some((mixin.clone(), Instant::now()));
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
            .timeout(Duration::from_secs(8))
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
                    .timeout(Duration::from_secs(8))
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
        self.download_bounded(url, backups, referer, Duration::from_secs(25))
    }

    pub fn download_bounded(
        &self,
        url: &str,
        backups: &[String],
        referer: &str,
        timeout: Duration,
    ) -> Result<Vec<u8>, String> {
        let mut urls = vec![url.to_string()];
        urls.extend(backups.iter().cloned());
        let mut last_err = String::from("没有可用的音频地址");
        let per_request = timeout.clamp(Duration::from_secs(4), Duration::from_secs(25));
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
                .timeout(per_request)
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
                        Ok(bytes) if bytes.len() > 2048 && looks_like_audio(&bytes) => return Ok(bytes.to_vec()),
                        Ok(bytes) if bytes.len() > 2048 => last_err = "返回内容不是有效音频".into(),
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

    /// Download and verify a specific Bilibili video (e.g. a Hi-Res / 无损
    /// upload already matched during aggregated search) directly without an
    /// extra search round-trip.
    pub fn resolve_direct_fallback(
        &self,
        bvid: &str,
        target: &Track,
        budget: Duration,
    ) -> Result<FallbackAudio, String> {
        let deadline = Instant::now() + budget;
        let stream = self.resolve_stream(bvid)?;
        if stream.duration_ms > 0 && !duration_acceptable(target.duration_ms, stream.duration_ms) {
            return Err(format!("候选音频时长不匹配（{}s）", stream.duration_ms / 1000));
        }
        let download_budget = deadline.saturating_duration_since(Instant::now());
        if download_budget < Duration::from_secs(2) {
            return Err("音频下载超时".into());
        }
        let bytes = self.download_bounded(&stream.url, &stream.backups, &stream.referer, download_budget)?;
        let ext = sniff_audio_ext(&bytes).to_string();
        let probed_ms = probe_bytes_duration_ms(&bytes, &ext).unwrap_or(0);
        if probed_ms > 0 {
            if !duration_acceptable(target.duration_ms, probed_ms)
                || (target.duration_ms >= 100_000 && probed_ms <= 60_000)
            {
                return Err(format!("下载音频时长异常（{}s）", probed_ms / 1000));
            }
        }
        let duration_ms = if probed_ms > 0 {
            probed_ms
        } else if stream.duration_ms > 0 {
            stream.duration_ms
        } else {
            target.duration_ms
        };
        let bitrate = stream.bitrate.map(|b| if b > 0 && b < 10_000 { b * 1000 } else { b });
        Ok(FallbackAudio {
            bytes,
            ext,
            duration_ms,
            quality: stream.quality,
            bitrate,
            matched_bvid: bvid.to_string(),
            matched_title: stream.info.title,
        })
    }

    /// Search Bilibili for a matching full-length audio upload when primary
    /// sources fail or only return a preview clip. Rejects unrelated uploads,
    /// short snippets, hour-long loops, karaoke/accompaniment tracks, and
    /// corrupted audio streams.
    pub fn resolve_fallback(
        &self,
        target: &Track,
        exclude_bvid: Option<&str>,
        budget: Duration,
    ) -> Result<FallbackAudio, String> {
        let queries = fallback_queries(target);
        if queries.is_empty() {
            return Err("缺少歌名，无法在 B站搜索音源".into());
        }
        let deadline = Instant::now() + budget;
        let mut seen_bvids: HashSet<String> = HashSet::new();
        let mut attempts = 0usize;
        let mut last_err: Option<String> = None;

        for (query, includes_artist) in queries {
            if attempts >= 3 {
                break;
            }
            if deadline.saturating_duration_since(Instant::now()) < Duration::from_secs(2) {
                last_err = Some("B站音源搜索超时".into());
                break;
            }
            let found = match self.search(&query, 15) {
                Ok(list) => list,
                Err(e) => {
                    let rate_limited = e.contains("风控");
                    last_err = Some(e);
                    if rate_limited {
                        break;
                    }
                    continue;
                }
            };
            let ranked = rank_fallback_candidates(target, found, exclude_bvid, includes_artist);
            for cand in ranked {
                if attempts >= 3 {
                    break;
                }
                if !seen_bvids.insert(cand.id.clone()) {
                    continue;
                }
                let remaining = deadline.saturating_duration_since(Instant::now());
                if remaining < Duration::from_secs(2) {
                    last_err = Some("B站音源解析超时".into());
                    break;
                }
                attempts += 1;
                let stream = match self.resolve_stream(&cand.id) {
                    Ok(s) => s,
                    Err(e) => {
                        last_err = Some(e);
                        continue;
                    }
                };
                if stream.duration_ms > 0 && !duration_acceptable(target.duration_ms, stream.duration_ms) {
                    last_err = Some(format!("候选视频时长不匹配（{}s）", stream.duration_ms / 1000));
                    continue;
                }
                let download_budget = deadline.saturating_duration_since(Instant::now());
                if download_budget < Duration::from_secs(2) {
                    last_err = Some("B站音频下载超时".into());
                    break;
                }
                let bytes = match self.download_bounded(&stream.url, &stream.backups, &stream.referer, download_budget) {
                    Ok(b) => b,
                    Err(e) => {
                        last_err = Some(e);
                        continue;
                    }
                };
                let ext = sniff_audio_ext(&bytes).to_string();
                let probed_ms = probe_bytes_duration_ms(&bytes, &ext).unwrap_or(0);
                if probed_ms > 0 {
                    if !duration_acceptable(target.duration_ms, probed_ms)
                        || (target.duration_ms >= 100_000 && probed_ms <= 60_000)
                    {
                        last_err = Some(format!("下载音频时长异常（{}s）", probed_ms / 1000));
                        continue;
                    }
                }
                let duration_ms = if probed_ms > 0 {
                    probed_ms
                } else if stream.duration_ms > 0 {
                    stream.duration_ms
                } else {
                    cand.duration_ms
                };
                let bitrate = stream.bitrate.map(|b| if b > 0 && b < 10_000 { b * 1000 } else { b });
                return Ok(FallbackAudio {
                    bytes,
                    ext,
                    duration_ms,
                    quality: stream.quality,
                    bitrate,
                    matched_bvid: cand.id,
                    matched_title: cand.title,
                });
            }
        }
        Err(last_err.unwrap_or_else(|| format!("未在 B站找到与「{}」匹配的完整音源", target.title.trim())))
    }

    pub fn favorites(&self, fid: &str) -> Result<BilibiliFavorites, String> {
        let limit = crate::model::MAX_IMPORT_TRACKS;
        // Bilibili rejects `ps > 20` on `fav/resource/list` with code -400.
        let page_size = 20usize;
        let fetch_page = |pn: usize| -> Result<Value, String> {
            let params = vec![
                ("media_id", fid.to_string()),
                ("platform", "web".to_string()),
                ("pn", pn.to_string()),
                ("ps", page_size.to_string()),
                ("keyword", String::new()),
                ("order", "mtime".to_string()),
                ("type", "0".to_string()),
                ("tid", "0".to_string()),
            ];
            self.get_json(API_FAV_LIST, &params, "https://space.bilibili.com/")
        };

        let parse_media = |m: &Value| -> Option<Track> {
            let bvid = m.get("bvid").and_then(|b| b.as_str()).unwrap_or("").to_string();
            if bvid.is_empty() {
                return None; // deleted videos
            }
            let mtype = m.get("type").and_then(|t| t.as_i64()).unwrap_or(2);
            if mtype != 2 {
                return None; // only regular videos carry a DASH audio stream
            }
            let title = m.get("title").and_then(|t| t.as_str()).unwrap_or("").trim().to_string();
            if title.is_empty() || title == "已失效视频" {
                return None;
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
            Some(Track {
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
            })
        };

        let first = fetch_page(1)?;
        let first_data = first.get("data").ok_or("Bilibili 收藏夹无数据")?;
        let mut folder_title = format!("B站收藏夹 {fid}");
        let mut upper = String::new();
        if let Some(info) = first_data.get("info") {
            if let Some(t) = info.get("title").and_then(|t| t.as_str()) {
                if !t.trim().is_empty() {
                    folder_title = t.trim().to_string();
                }
            }
            if let Some(name) = info.pointer("/upper/name").and_then(|n| n.as_str()) {
                upper = name.to_string();
            }
        }
        let media_count = first_data
            .pointer("/info/media_count")
            .and_then(|v| v.as_i64())
            .unwrap_or(0)
            .max(0) as usize;
        let first_has_more = first_data.get("has_more").and_then(|h| h.as_bool()).unwrap_or(false);

        let mut page_results: Vec<Option<(Vec<Track>, usize, bool)>> = Vec::new();
        let parse_page = |data: &Value| -> (Vec<Track>, usize, bool, bool) {
            let medias = data.get("medias").and_then(|m| m.as_array()).cloned().unwrap_or_default();
            let raw_len = medias.len();
            let mut tracks = Vec::new();
            let mut skipped = 0usize;
            for m in &medias {
                match parse_media(m) {
                    Some(t) => tracks.push(t),
                    None => skipped += 1,
                }
            }
            let has_more = data.get("has_more").and_then(|h| h.as_bool()).unwrap_or(false);
            (tracks, skipped, has_more, raw_len == 0)
        };

        let (t1, s1, hm1, empty1) = parse_page(first_data);
        page_results.push(Some((t1, s1, hm1)));

        if first_has_more && !empty1 {
            let desired_raw = if media_count > 0 {
                media_count.min(limit + 400)
            } else {
                limit + 400
            };
            let max_last_page = (limit / page_size) + 30;
            let last_page = ((desired_raw + page_size - 1) / page_size).clamp(2, max_last_page);
            let page_ceiling = std::sync::atomic::AtomicUsize::new(last_page);
            let next_page = std::sync::atomic::AtomicUsize::new(2);
            let slots: Vec<std::sync::Mutex<Option<(Vec<Track>, usize, bool)>>> =
                (2..=last_page).map(|_| std::sync::Mutex::new(None)).collect();

            std::thread::scope(|scope| {
                for _ in 0..4usize {
                    scope.spawn(|| {
                        loop {
                            let pn = next_page.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                            if pn > page_ceiling.load(std::sync::atomic::Ordering::Relaxed) || pn > last_page {
                                break;
                            }
                            let mut fetched: Option<Value> = None;
                            for delay_ms in [0u64, 500] {
                                if delay_ms > 0 {
                                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                                }
                                if let Ok(v) = fetch_page(pn) {
                                    fetched = Some(v);
                                    break;
                                }
                            }
                            if let Some(json) = fetched {
                                if let Some(data) = json.get("data") {
                                    let (tracks, skipped, has_more, raw_empty) = parse_page(data);
                                    if !has_more || raw_empty {
                                        page_ceiling.fetch_min(pn + 1, std::sync::atomic::Ordering::Relaxed);
                                    }
                                    *slots[pn - 2].lock().unwrap() = Some((tracks, skipped, has_more));
                                }
                            }
                        }
                    });
                }
            });

            for slot in slots {
                page_results.push(slot.into_inner().unwrap());
            }
        }

        let mut all_tracks: Vec<Track> = Vec::new();
        let mut seen_bv = std::collections::HashSet::new();
        let mut skipped_items = 0usize;
        for page in page_results.into_iter().flatten() {
            skipped_items += page.1;
            for t in page.0 {
                if all_tracks.len() >= limit {
                    break;
                }
                // Avoid duplicate BV ids across pages.
                if seen_bv.insert(t.id.clone()) {
                    all_tracks.push(t);
                }
            }
        }
        if all_tracks.is_empty() {
            return Err(if media_count == 0 {
                "收藏夹为空或不可见".into()
            } else {
                "该收藏夹没有可导入的视频".into()
            });
        }
        Ok(BilibiliFavorites {
            title: folder_title,
            tracks: all_tracks,
            upper,
            skipped_items,
            total_media_count: media_count,
        })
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

// ───────────────────────────── cross-source fallback matching ─────────────────────────────

const HARD_REJECT_KEYWORDS: &[&str] = &[
    "伴奏", "纯伴奏", "消音", "伴唱", "karaoke", "ktv", "卡拉ok",
    "合集", "串烧", "medley", "单曲循环", "循环播放", "循环歌曲", "循环歌单", "无限循环",
    "一小时", "1小时", "小时循环", "30分钟", "催眠",
    "教学", "教程", "乐谱", "总谱", "鼓谱", "吉他谱", "钢琴谱", "简谱", "指弹教学",
    "reaction", "打法详解", "攻略", "平民版", "首领挑战",
];

const SOFT_PENALTY_KEYWORDS: &[&str] = &[
    "翻唱", "cover", "钢琴", "piano", "吉他", "guitar", "非洲鼓", "古筝", "二胡",
    "笛子", "唢呐", "口琴", "八音盒", "尤克里里", "纯音乐", "演奏", "独奏",
    "instrumental", "live", "现场", "演唱会", "升调", "降调", "倍速",
    "0.8x", "0.9x", "1.2x", "1.5x", "sped up", "slowed", "高潮版", "片段", "音高测量", "rap",
];

const EDITION_KEYWORDS: &[&str] = &[
    "live", "现场", "演唱会", "戏腔", "空灵", "dj", "remix", "翻唱", "cover",
    "伴奏", "纯音乐", "钢琴", "吉他", "acoustic", "降调", "升调", "加速", "慢速",
    "倍速", "sped up", "slowed", "合唱", "女声", "男声", "粤语", "国语", "日语",
];

const QUALITY_KEYWORDS: &[&str] = &[
    "无损", "hi-res", "hires", "flac", "高音质", "原版", "原曲", "官方", "完整版", "纯享", "歌词", "mv",
];

const MEDIA_SUFFIXES: &[&str] = &[
    "mv", "live", "dj", "版", "无损", "高清", "完整", "原版", "原曲", "纯享",
    "歌词", "现场", "音频", "修复", "高音质", "hires", "hi-res", "flac", "4k", "动态", "官方", "超清",
];

fn is_cjk(c: char) -> bool {
    matches!(
        c as u32,
        0x3040..=0x30FF | 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xAC00..=0xD7AF | 0xF900..=0xFAFF
    )
}

fn collapse_spaces(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn normalize_key(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(|c| c.to_lowercase())
        .collect()
}

pub(crate) fn extract_core_title(raw: &str) -> String {
    let trimmed = collapse_spaces(raw.trim());
    if trimmed.is_empty() {
        return String::new();
    }
    for (idx, ch) in trimmed.char_indices() {
        if idx == 0 {
            continue;
        }
        if matches!(ch, '(' | '（' | '[' | '【' | '「') {
            let prefix = trimmed[..idx]
                .trim()
                .trim_end_matches(|c: char| matches!(c, '-' | '–' | '—' | ':' | '：' | '|' | '｜'))
                .trim();
            let cjk = prefix.chars().filter(|c| is_cjk(*c)).count();
            if prefix.chars().count() >= 2 || cjk >= 1 {
                return prefix.to_string();
            }
            break;
        }
    }
    trimmed
}

pub(crate) fn split_artists(raw: &str) -> Vec<String> {
    let mut raw_parts: Vec<String> = Vec::new();
    // Pull out parenthetical artist aliases such as "周杰伦 (Jay Chou)" as separate hints.
    let mut buf = String::new();
    for ch in raw.chars() {
        if matches!(ch, '(' | '（' | ')' | '）' | '[' | ']' | '【' | '】') {
            if !buf.trim().is_empty() {
                raw_parts.push(std::mem::take(&mut buf));
            }
        } else {
            buf.push(ch);
        }
    }
    if !buf.trim().is_empty() {
        raw_parts.push(buf);
    }

    let mut out: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for chunk in raw_parts {
        // Normalize common collaboration words to a uniform delimiter.
        let lowered_delims = chunk
            .replace(" feat. ", "/")
            .replace(" Feat. ", "/")
            .replace(" FEAT. ", "/")
            .replace(" ft. ", "/")
            .replace(" Ft. ", "/")
            .replace(" FT. ", "/")
            .replace(" with ", "/")
            .replace(" With ", "/");
        for part in lowered_delims.split(|c: char| {
            matches!(c, '/' | '、' | ',' | '，' | '&' | ';' | '；' | '+' | '|' | '｜')
        }) {
            let clean = collapse_spaces(part.trim());
            let lower = clean.to_lowercase();
            if clean.is_empty()
                || matches!(lower.as_str(), "群星" | "未知艺人" | "unknown" | "various artists" | "va")
            {
                continue;
            }
            let has_cjk = clean.chars().any(is_cjk);
            if !has_cjk && clean.chars().filter(|c| c.is_alphanumeric()).count() < 2 {
                continue;
            }
            let key = normalize_key(&clean);
            if !key.is_empty() && seen.insert(key) {
                out.push(clean);
            }
        }
    }
    out
}

/// Build ordered `(query, includes_artist)` search attempts for Bilibili fallback.
pub fn fallback_queries(track: &Track) -> Vec<(String, bool)> {
    let title = collapse_spaces(track.title.trim());
    if title.is_empty() {
        return Vec::new();
    }
    let core = extract_core_title(&title);
    let artists = split_artists(&track.artist);
    let clean_artist = artists.iter().take(2).cloned().collect::<Vec<_>>().join(" ");
    let first_artist_norm = artists.first().map(|a| normalize_key(a)).unwrap_or_default();
    let title_norm = normalize_key(&title);
    let core_norm = normalize_key(&core);

    let mut queries: Vec<(String, bool)> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut push = |q: String, with_artist: bool| {
        let q = collapse_spaces(q.trim());
        let k = q.to_lowercase();
        if !q.is_empty() && seen.insert(k) {
            queries.push((q, with_artist));
        }
    };

    if !clean_artist.is_empty() && (first_artist_norm.is_empty() || !title_norm.contains(&first_artist_norm)) {
        push(format!("{title} {clean_artist}"), true);
    }
    if core != title && !clean_artist.is_empty() && (first_artist_norm.is_empty() || !core_norm.contains(&first_artist_norm)) {
        push(format!("{core} {clean_artist}"), true);
    }
    push(title.clone(), clean_artist.is_empty());
    if core != title {
        push(core, clean_artist.is_empty());
    }
    queries.truncate(3);
    queries
}

pub fn duration_acceptable(target_ms: i64, cand_ms: i64) -> bool {
    if cand_ms <= 0 {
        return true;
    }
    if target_ms >= 90_000 {
        cand_ms >= 60_000
            && cand_ms * 100 >= target_ms * 55
            && cand_ms <= (target_ms * 2).max(600_000)
    } else if target_ms > 0 {
        let floor = (target_ms * 50 / 100).max(15_000).min(target_ms);
        cand_ms >= floor && cand_ms <= (target_ms * 3).max(480_000)
    } else {
        (45_000..=600_000).contains(&cand_ms)
    }
}

fn contains_with_boundaries(hay: &str, needle: &str, artist_lowers: &[String]) -> bool {
    let hay_clean = collapse_spaces(hay).to_lowercase();
    let needle_clean = collapse_spaces(needle).to_lowercase();
    if contains_with_boundaries_inner(&hay_clean, &needle_clean, artist_lowers) {
        return true;
    }
    if needle_clean.contains('\'') || needle_clean.contains('’') {
        let h2 = hay_clean.replace(['\'', '’'], "");
        let n2 = needle_clean.replace(['\'', '’'], "");
        return contains_with_boundaries_inner(&h2, &n2, artist_lowers);
    }
    false
}

fn contains_with_boundaries_inner(hay: &str, needle: &str, artist_lowers: &[String]) -> bool {
    if needle.is_empty() || hay.is_empty() {
        return false;
    }
    let Some(first_ch) = needle.chars().next() else {
        return false;
    };
    let Some(last_ch) = needle.chars().next_back() else {
        return false;
    };
    for (idx, _) in hay.match_indices(needle) {
        let end = idx + needle.len();
        let before = &hay[..idx];
        let after = &hay[end..];
        let prev = before.chars().next_back();
        let next = after.chars().next();

        let left_ok = match prev {
            None => true,
            Some(c) if !c.is_alphanumeric() => true,
            Some(c) if is_cjk(c) != is_cjk(first_ch) => true,
            Some(_) => artist_lowers.iter().any(|a| !a.is_empty() && before.ends_with(a.as_str())),
        };
        if !left_ok {
            continue;
        }
        let right_ok = match next {
            None => true,
            Some(c) if !c.is_alphanumeric() => true,
            Some(c) if is_cjk(c) != is_cjk(last_ch) => true,
            Some(_) => {
                artist_lowers.iter().any(|a| !a.is_empty() && after.starts_with(a.as_str()))
                    || MEDIA_SUFFIXES.iter().any(|s| after.starts_with(s))
            }
        };
        if right_ok {
            return true;
        }
    }
    false
}

fn is_quoted_title(hay_lower: &str, needle_lower: &str) -> bool {
    if needle_lower.is_empty() {
        return false;
    }
    for (open, close) in [('《', '》'), ('「', '」'), ('『', '』')] {
        let exact = format!("{open}{needle_lower}{close}");
        if hay_lower.contains(&exact) {
            return true;
        }
        for sep in ['-', '—', '–', ' ', '(', '（', '·'] {
            let prefixed = format!("{open}{needle_lower}{sep}");
            if hay_lower.contains(&prefixed) {
                return true;
            }
        }
    }
    false
}

fn artist_hit(hay_lower: &str, artist_lower: &str) -> bool {
    if artist_lower.is_empty() {
        return false;
    }
    if artist_lower.chars().any(is_cjk) {
        return hay_lower.contains(artist_lower);
    }
    contains_with_boundaries_inner(hay_lower, artist_lower, &[])
}

/// Filter and rank Bilibili search results for audio fallback.
pub fn rank_fallback_candidates(
    target: &Track,
    candidates: Vec<Track>,
    exclude_bvid: Option<&str>,
    query_included_artist: bool,
) -> Vec<Track> {
    let full_title = collapse_spaces(target.title.trim());
    if full_title.is_empty() {
        return Vec::new();
    }
    let core_title = extract_core_title(&full_title);
    let target_title_lower = full_title.to_lowercase();
    let core_lower = core_title.to_lowercase();
    let artists = split_artists(&target.artist);
    let artist_lowers: Vec<String> = artists.iter().map(|a| a.to_lowercase()).collect();
    let exclude = exclude_bvid.map(|b| b.split(':').next().unwrap_or(b).to_lowercase());

    let core_cjk = core_title.chars().filter(|c| is_cjk(*c)).count();
    let core_alnum = core_title.chars().filter(|c| c.is_alphanumeric()).count();
    let is_short_ambiguous = core_cjk <= 2 && core_alnum <= 4;

    let requested_editions: Vec<&str> = EDITION_KEYWORDS
        .iter()
        .copied()
        .filter(|kw| target_title_lower.contains(kw))
        .collect();

    let mut scored: Vec<(i32, i64, usize, Track)> = Vec::new();
    for (idx, cand) in candidates.into_iter().enumerate() {
        if cand.id.trim().is_empty() {
            continue;
        }
        if let Some(ex) = &exclude {
            if cand.id.split(':').next().unwrap_or(&cand.id).to_lowercase() == *ex {
                continue;
            }
        }
        if !duration_acceptable(target.duration_ms, cand.duration_ms) {
            continue;
        }
        let cand_title_clean = collapse_spaces(&fold_styled_ascii(&cand.title));
        let cand_title_lower = cand_title_clean.to_lowercase();
        let cand_author_lower = collapse_spaces(&cand.artist).to_lowercase();

        // Reject obvious non-song uploads (backing tracks, loops, tutorials, etc.)
        // unless the requested title itself asks for that keyword.
        if HARD_REJECT_KEYWORDS
            .iter()
            .any(|kw| cand_title_lower.contains(kw) && !target_title_lower.contains(kw))
        {
            continue;
        }

        let full_match = contains_with_boundaries(&cand_title_clean, &full_title, &artist_lowers);
        let core_match = if core_title != full_title {
            contains_with_boundaries(&cand_title_clean, &core_title, &artist_lowers)
        } else {
            full_match
        };
        if !full_match && !core_match {
            continue;
        }

        let matched_artists = artist_lowers
            .iter()
            .filter(|a| artist_hit(&cand_title_lower, a) || artist_hit(&cand_author_lower, a))
            .count();

        let quoted = is_quoted_title(&cand_title_lower, &core_lower)
            || (full_title != core_title && is_quoted_title(&cand_title_lower, &target_title_lower));
        let is_music_zone = matches!(
            cand.album.trim(),
            "音乐综合" | "MV" | "原创音乐" | "音乐现场" | "音频" | "音乐"
        );

        // Guard against wrong-song collisions when the artist did not match.
        if !artist_lowers.is_empty() && matched_artists == 0 {
            if !query_included_artist {
                if is_short_ambiguous {
                    continue;
                }
                if target.duration_ms > 0 && cand.duration_ms > 0 {
                    let max_diff = (target.duration_ms * 35 / 100).max(45_000);
                    if (cand.duration_ms - target.duration_ms).abs() > max_diff {
                        continue;
                    }
                }
            } else if is_short_ambiguous {
                let close_duration = target.duration_ms > 0
                    && cand.duration_ms > 0
                    && (cand.duration_ms - target.duration_ms).abs() <= 25_000;
                if !close_duration && !(quoted && is_music_zone) {
                    continue;
                }
            }
        }

        let mut score = if full_match { 14i32 } else { 10i32 };
        if quoted {
            score += 4;
        }
        if !artist_lowers.is_empty() {
            if matched_artists == artist_lowers.len() {
                score += 18;
            } else if matched_artists > 0 {
                score += 12;
            }
        }
        for kw in &requested_editions {
            if cand_title_lower.contains(kw) {
                score += 6;
            }
        }

        let mut dur_diff = i64::MAX;
        if target.duration_ms > 0 && cand.duration_ms > 0 {
            dur_diff = (cand.duration_ms - target.duration_ms).abs();
            if dur_diff <= 4_000 {
                score += 12;
            } else if dur_diff <= 10_000 {
                score += 8;
            } else if dur_diff <= 25_000 {
                score += 4;
            } else if dur_diff <= 45_000 {
                score += 1;
            } else if dur_diff > 75_000 {
                score -= 8;
            }
        }

        if has_hires_or_lossless_tag(&cand.title) {
            score += 14;
        } else if QUALITY_KEYWORDS.iter().any(|kw| cand_title_lower.contains(kw)) {
            score += 4;
        }
        if is_music_zone {
            score += 3;
        } else if matches!(cand.album.trim(), "翻唱" | "演奏")
            && !target_title_lower.contains("翻唱")
            && !target_title_lower.contains("演奏")
        {
            score -= 5;
        }

        let mut penalty = 0i32;
        for kw in SOFT_PENALTY_KEYWORDS {
            if cand_title_lower.contains(kw) && !target_title_lower.contains(kw) {
                penalty += 6;
                if penalty >= 18 {
                    break;
                }
            }
        }
        score -= penalty;
        for kw in ["dj", "remix"] {
            if cand_title_lower.contains(kw) && !target_title_lower.contains(kw) {
                score -= 4;
                break;
            }
        }

        if let Some(plays) = cand.play_count {
            if plays >= 100_000 {
                score += 2;
            } else if plays >= 10_000 {
                score += 1;
            }
        }

        if score >= 6 {
            scored.push((score, dur_diff, idx, cand));
        }
    }

    scored.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then_with(|| a.1.cmp(&b.1))
            .then_with(|| a.2.cmp(&b.2))
    });
    scored.into_iter().map(|(_, _, _, t)| t).collect()
}

// Silence unused import warning if UA_WEB is not referenced directly here.
#[allow(dead_code)]
fn _ua() -> &'static str {
    UA_WEB
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mk_track(source: &str, id: &str, title: &str, artist: &str, duration_ms: i64) -> Track {
        Track {
            id: id.into(),
            source: source.into(),
            title: title.into(),
            artist: artist.into(),
            album: String::new(),
            duration_ms,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        }
    }

    fn bili_cand(id: &str, title: &str, author: &str, duration_ms: i64, typename: &str) -> Track {
        let mut t = mk_track("bilibili", id, title, author, duration_ms);
        t.album = typename.into();
        t
    }

    #[test]
    fn builds_fallback_queries_with_and_without_artist() {
        let t = mk_track("kugou", "H1", "所谓有求而不得", "音乐文件夹", 149_000);
        let q = fallback_queries(&t);
        assert_eq!(
            q,
            vec![
                ("所谓有求而不得 音乐文件夹".into(), true),
                ("所谓有求而不得".into(), false),
            ]
        );

        let live = mk_track("qq", "M1", "倒带 (Live)", "周杰伦", 276_000);
        let q2 = fallback_queries(&live);
        assert_eq!(
            q2,
            vec![
                ("倒带 (Live) 周杰伦".into(), true),
                ("倒带 周杰伦".into(), true),
                ("倒带 (Live)".into(), false),
            ]
        );
    }

    #[test]
    fn rejects_prefix_collisions_and_noise_for_short_titles() {
        let target = mk_track("netease", "186016", "晴天", "Jay Chou", 269_000);
        let cands = vec![
            bili_cand("BV1", "闪耀吧噜咪 晴天娃娃BOSS平民版2413W教程", "铃源美子", 53_000, "游戏"),
            bili_cand("BV2", "日推歌单|\"校服与晴天\"|《晴天-周杰伦》|动态歌词", "心刚音乐库", 268_000, "音乐综合"),
            bili_cand("BV3", "《闪耀吧！噜咪》纯平民阵容晴天娃娃首领挑战", "雪融不由春", 149_000, "游戏"),
            bili_cand("BV4", "【Furry】晴 天 翘 臀", "筱狳", 52_000, "动画"),
            bili_cand("BV5", "耍会晴天队", "凡凡", 386_000, "游戏"),
        ];
        let ranked = rank_fallback_candidates(&target, cands, None, true);
        assert_eq!(ranked.len(), 1);
        assert_eq!(ranked[0].id, "BV2");
    }

    #[test]
    fn rescues_kugou_song_on_title_only_fallback_and_filters_clips_and_loops() {
        let target = mk_track("kugou", "F369", "所谓有求而不得", "音乐文件夹", 149_000);
        // Query 1 with uploader artist returned unrelated videos + 25s clip -> none accepted.
        let q1_cands = vec![
            bili_cand("BVa", "【今日歌曲】《心如止水》", "箜篌", 185_000, "音乐综合"),
            bili_cand("BVb", "所谓有求而不得", "音喵_", 25_000, "日常"),
        ];
        assert!(rank_fallback_candidates(&target, q1_cands, None, true).is_empty());

        // Query 2 with title only -> picks full songs, drops 25s clips & 1-hour loops.
        let q2_cands = vec![
            bili_cand("BV1", "《精卫dj》“所谓有求而不得 人心欲壑 可填沧海”", "念谂", 177_000, "音乐综合"),
            bili_cand("BV2", "所谓有求而不得", "音喵_", 25_000, "音乐综合"),
            bili_cand("BV3", "“所谓有求而不得 人心欲壑 可填沧海”", "芋见你音乐", 1_822_000, "音乐综合"),
            bili_cand("BV4", "【单曲循环】所谓有求而不得", "雾岛听琴", 3_812_000, "音乐综合"),
            bili_cand("BV5", "“所谓有求而不得，人心欲壑”《精卫》", "滿穗穂", 186_000, "音乐综合"),
        ];
        let ranked = rank_fallback_candidates(&target, q2_cands, None, false);
        assert_eq!(ranked.len(), 2);
        assert_eq!(ranked[0].id, "BV5");
        assert_eq!(ranked[1].id, "BV1");
    }

    #[test]
    fn prefers_studio_and_rejects_karaoke_loops_and_compilations() {
        let target = mk_track("kugou", "62C4", "舍得", "王唯旖", 262_321);
        let cands = vec![
            bili_cand("BV1", "【循环歌曲】《舍得》无损音质", "蜗牛", 3_408_000, "音乐综合"),
            bili_cand("BV2", "舍得（王唯旖）歌曲伴奏视频", "叮当", 262_000, "音乐综合"),
            bili_cand("BV3", "精选王唯旖最好听的10首歌曲《舍得》《无情画》", "怀旧", 2_421_000, "音乐综合"),
            bili_cand("BV4", "王唯旖《舍得（《双世宠妃》片尾曲）》百万豪装录音棚", "LeoFM", 266_000, "音乐综合"),
        ];
        let ranked = rank_fallback_candidates(&target, cands, None, true);
        assert_eq!(ranked.len(), 1);
        assert_eq!(ranked[0].id, "BV4");
    }

    #[test]
    fn preserves_live_edition_and_ranks_lossless_first() {
        let target = mk_track("qq", "0023", "倒带 (Live)", "周杰伦", 276_000);
        let cands = vec![
            bili_cand("BV1", "【周杰伦嘉年华Live】吉他串烧《倒带》《星晴》", "JAN", 614_000, "演奏"),
            bili_cand("BV2", "Jason老湿唱周杰伦的《倒带》。", "Jason", 255_000, "翻唱"),
            bili_cand("BV3", "【4K60P无损】周杰伦-《倒带》丨「2004无与伦比」演唱会live", "料理房", 278_000, "音乐现场"),
        ];
        let ranked = rank_fallback_candidates(&target, cands, None, true);
        assert_eq!(ranked.first().map(|t| t.id.as_str()), Some("BV3"));
        assert!(!ranked.iter().any(|t| t.id == "BV1"));
    }

    #[test]
    fn rejects_unrelated_results_for_nonexistent_track_and_short_title_wrong_artist() {
        let fake = mk_track("kugou", "X1", "不存在的测试歌曲xyz999888", "未知", 200_000);
        let cands = vec![
            bili_cand("BV1", "一道根本不存在最小值的最值题", "Light", 313_000, "知识"),
            bili_cand("BV2", "潘韵淇 - 我不存在的世界", "好歌", 260_000, "音乐综合"),
        ];
        assert!(rank_fallback_candidates(&fake, cands, None, false).is_empty());

        // Short 2-char title on title-only fallback must NOT grab a different artist's song.
        let wrong_artist = mk_track("qq", "X2", "红豆", "不存在的歌手XYZ", 230_000);
        let red_bean = vec![
            bili_cand("BV9", "【无损】王菲《红豆》官方MV", "音乐馆", 255_000, "音乐综合"),
        ];
        assert!(rank_fallback_candidates(&wrong_artist, red_bean, None, false).is_empty());
    }

    #[test]
    fn excludes_broken_bvid_when_searching_replacement() {
        let target = mk_track("bilibili", "BVdead", "你的答案", "阿冗", 219_000);
        let cands = vec![
            bili_cand("BVdead", "【无损音乐】《你的答案》—阿冗", "KKang", 219_000, "音乐综合"),
            bili_cand("BValive", "【Hi-Res无损】阿冗-你的答案", "索性", 221_000, "音乐综合"),
            bili_cand("BVscore", "【乐队总谱】你的答案（阿冗）", "乐谱", 228_000, "演奏"),
            bili_cand("BVkara", "【自制台版KARAOKE】阿冗 - 你的答案", "小陈", 452_000, "音乐综合"),
        ];
        let ranked = rank_fallback_candidates(&target, cands, Some("BVdead"), true);
        assert_eq!(ranked.len(), 1);
        assert_eq!(ranked[0].id, "BValive");
    }
}

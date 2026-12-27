//! LX Music source adapter (compatible with `pdone/lx-music-source`).
//!
//! The LX Music custom-source scripts expose a `musicUrl` action keyed by
//! platform (`wy` / `tx` / `kg` / `kw` / `mg`). Instead of executing third-party
//! JavaScript, this adapter talks to the same public upstreams natively:
//!
//! * search: NetEase / QQ Music / Kugou / Kuwo / Migu public web APIs
//! * resolve: the `hyw` aggregated resolver (`/api/music/url`) used by the
//!   repository's `hyw` script, with platform-specific fallbacks
//!   (vkeys / xunhuisi for QQ, Kuwo mobile `convert_url_with_sign`, …)
//!
//! Audio URLs are verified by the core (magic bytes + decoded duration) so
//! 30s/60s trial clips are detected and skipped whenever a full source exists.

use std::sync::{mpsc, Arc, Mutex};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use base64::Engine as _;
use sha1::{Digest, Sha1};

use reqwest::blocking::Client;
use serde_json::Value;

use crate::http::{
    browser_json_headers, build_client, decode_entities, header_map, strip_html, val_i64, val_str, UA_WEB,
};
use crate::model::{normalize_url, Track};

/// Platforms served by the LX Music adapter (and the Swift search picker).
pub const LX_PLATFORMS: &[&str] = &["netease", "qq", "kugou", "kuwo", "migu"];

pub fn is_lx_platform(source: &str) -> bool {
    LX_PLATFORMS.contains(&source)
}

/// Aggregated resolver used by the `hyw` source script in lx-music-source.
const HYW_BASE: &str = "https://23.254.145.153";
const HYW_KEY: &str = "6C1F-53W0-GRKI-EVFG";
const HYW_UA: &str = "lx-music-desktop/2.6.0";

const UA_MOBILE_IPHONE: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

/// One candidate audio stream returned by a resolver.
#[derive(Clone, Debug)]
pub struct LxStream {
    pub url: String,
    pub quality: String,
    pub bitrate: Option<i64>,
    pub format_hint: String,
    pub source_name: String,
    pub preview_hint: bool,
}

/// One resolver's contribution to a streaming resolve. Providers complete in
/// any order; the core consumes this channel while they are still running.
pub struct ProviderOutcome {
    pub source: &'static str,
    pub candidates: Vec<LxStream>,
    pub errors: Vec<String>,
}

/// Events consumed by the core. URL resolution and audio validation run in
/// parallel so one slow or stale provider cannot hold up a healthy source.
pub enum ResolveEvent {
    Provider(ProviderOutcome),
    Downloaded { stream: LxStream, bytes: Vec<u8>, duration_ms: i64, ext: String },
    DownloadFailed { stream: LxStream, error: String },
}

pub struct LxMusic {
    client: Client,
    download_client: Client,
    /// Serializes NetEase requests so bursts (bootstrap, fast typing) stay
    /// below the public API's "操作频繁" (code 405) rate limit.
    netease_gate: Mutex<Instant>,
}

impl LxMusic {
    pub fn new() -> Self {
        LxMusic {
            client: build_client(20, false),
            download_client: build_client(45, false),
            netease_gate: Mutex::new(Instant::now() - Duration::from_secs(2)),
        }
    }

    fn netease_pace(&self) {
        let mut last = self
            .netease_gate
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let elapsed = last.elapsed();
        let min_gap = Duration::from_millis(450);
        if elapsed < min_gap {
            std::thread::sleep(min_gap - elapsed);
        }
        *last = Instant::now();
    }

    /// LX endpoints are stateless; nothing to pre-warm.
    pub fn warmup(&self) -> Result<(), String> {
        Ok(())
    }

    // ───────────────────────────── search ─────────────────────────────

    pub fn search(&self, platform: &str, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let limit = limit.clamp(1, 30);
        match platform {
            "netease" => self.search_netease(query, limit),
            "qq" => self.search_qq(query, limit),
            "kugou" => self.search_kugou(query, limit),
            "kuwo" => self.search_kuwo(query, limit),
            "migu" => self.search_migu(query, limit),
            other => Err(format!("不支持的平台: {other}")),
        }
    }

    fn search_netease(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        // NetEase's public search ranks cover versions above originals for many
        // queries (e.g. "周杰伦 晴天" pushes the original to ~#60). Fetch a
        // larger pool (up to 3 pages of 100) and re-rank locally by relevance.
        let tokens = query_tokens(query);
        let pool = if tokens.len() >= 2 {
            (limit * 4).max(100).min(200)
        } else {
            300
        };
        let mut tracks: Vec<Track> = Vec::new();
        let mut offset = 0usize;
        let mut errors: Vec<String> = Vec::new();
        while tracks.len() < pool && offset < 300 {
            let want = (pool - tracks.len()).min(100);
            match self.netease_search_page(query, want, offset) {
                Ok(items) => {
                    let got = items.len();
                    for item in items {
                        if let Some(t) = netease_search_track(&item) {
                            tracks.push(t);
                        }
                    }
                    if got < want {
                        break;
                    }
                    offset += want;
                }
                Err(e) => {
                    errors.push(e);
                    break;
                }
            }
        }
        if tracks.is_empty() && !errors.is_empty() {
            return Err(errors.join("；"));
        }
        tracks.sort_by_key(|t| std::cmp::Reverse(score_search_track(t, &tokens)));
        let mut tracks: Vec<Track> = tracks.into_iter().take(limit).collect();
        if !tracks.is_empty() {
            self.fill_netease_details(&mut tracks);
        }
        Ok(tracks)
    }

    fn netease_search_page(&self, query: &str, limit: usize, offset: usize) -> Result<Vec<Value>, String> {
        let limit_s = limit.to_string();
        let offset_s = offset.to_string();
        let mut last_err = String::new();
        // `search/get/web` is heavily throttled (code 405); `cloudsearch/pc`
        // POST returns the same song objects plus covers/durations and stays
        // usable with modest pacing. `search/get` POST is a final fallback.
        let endpoints = [
            "https://music.163.com/api/cloudsearch/pc",
            "https://music.163.com/api/cloudsearch/pc",
            "https://music.163.com/api/cloudsearch/pc",
            "https://music.163.com/api/search/get",
        ];
        for (attempt, url) in endpoints.iter().enumerate() {
            if attempt > 0 {
                std::thread::sleep(Duration::from_millis(600 * attempt as u64));
            }
            self.netease_pace();
            let resp = match self
                .client
                .post(*url)
                .headers(browser_json_headers("https://music.163.com/", "https://music.163.com"))
                .form(&[
                    ("s", query),
                    ("type", "1"),
                    ("limit", limit_s.as_str()),
                    ("offset", offset_s.as_str()),
                ])
                .send()
            {
                Ok(r) => r,
                Err(e) => {
                    last_err = format!("网易云音乐搜索失败: {e}");
                    continue;
                }
            };
            let status = resp.status();
            if !status.is_success() {
                last_err = format!("网易云音乐搜索 HTTP {}", status.as_u16());
                continue;
            }
            let json: Value = match resp.json() {
                Ok(v) => v,
                Err(e) => {
                    last_err = format!("网易云音乐搜索解析失败: {e}");
                    continue;
                }
            };
            let code = val_i64(json.get("code").unwrap_or(&Value::Null));
            if code == 200 {
                return Ok(json
                    .pointer("/result/songs")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default());
            }
            let msg = val_str(json.get("message").or_else(|| json.get("msg")).unwrap_or(&Value::Null));
            last_err = format!(
                "网易云音乐搜索错误（code {code}）{}",
                if msg.trim().is_empty() { String::new() } else { format!("：{msg}") }
            );
        }
        Err(last_err)
    }

    /// Search results only carry `album.picId`; one batched detail call fills in
    /// the real album cover URLs.
    fn fill_netease_details(&self, tracks: &mut [Track]) {
        if tracks.is_empty() {
            return;
        }
        let ids: Vec<String> = tracks.iter().take(30).map(|t| format!("{{\"id\":\"{}\"}}", t.id)).collect();
        let c = format!("[{}]", ids.join(","));
        self.netease_pace();
        let Ok(resp) = self
            .client
            .post("https://music.163.com/api/v3/song/detail")
            .headers(browser_json_headers("https://music.163.com/", "https://music.163.com"))
            .form(&[("c", c.as_str())])
            .send()
        else {
            return;
        };
        let Ok(json) = resp.json::<Value>() else {
            return;
        };
        let Some(songs) = json.get("songs").and_then(|v| v.as_array()) else {
            return;
        };
        for sv in songs {
            let id = val_str(sv.get("id").unwrap_or(&Value::Null));
            let Some(track) = tracks.iter_mut().find(|t| t.id == id) else {
                continue;
            };
            if let Some(al) = sv.get("al") {
                let pic = normalize_url(&val_str(al.get("picUrl").unwrap_or(&Value::Null)));
                if !pic.is_empty() {
                    track.cover_url = pic;
                }
                let album = val_str(al.get("name").unwrap_or(&Value::Null)).trim().to_string();
                if !album.is_empty() {
                    track.album = album;
                }
            }
            let dt = val_i64(sv.get("dt").unwrap_or(&Value::Null));
            if dt > 0 {
                track.duration_ms = dt;
            }
            let ar = join_names(sv.get("ar"), "name");
            if !ar.is_empty() {
                track.artist = ar;
            }
        }
    }

    fn search_qq(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        // Plain unsigned requests share a tiny anonymous quota (code 2001).
        // Use the signed desktop protocol with a fresh search session instead.
        match self.search_qq_desktop(query, limit) {
            Ok(list) if !list.is_empty() => Ok(list),
            Ok(_) => self.search_qq_legacy(query, limit),
            Err(primary_err) => match self.search_qq_legacy(query, limit) {
                Ok(list) if !list.is_empty() => Ok(list),
                Ok(_) => Err(primary_err),
                Err(fallback_err) => Err(format!("{primary_err}；旧版接口: {fallback_err}")),
            },
        }
    }

    fn search_qq_desktop(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let search_id = format!("{:016X}{:05}", next_qq_id(), next_qq_id() % 100_000);
        let body = serde_json::json!({
            "comm": {
                "_channelid": "0", "_os_version": "6.2.9200-2", "ct": "19", "cv": "2151",
                "guid": format!("{:016X}{:016X}", next_qq_id(), next_qq_id()),
                "patch": "118", "psrf_access_token_expiresAt": 0, "psrf_qqaccess_token": "",
                "psrf_qqopenid": "", "psrf_qqunionid": "", "tmeAppID": "qqmusic",
                "tmeLoginType": 0, "uin": "0", "wid": "7223299733393904640"
            },
            "music.search.SearchCgiService": {
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicDesktop",
                "param": {
                    "grp": 1,
                    "num_per_page": limit,
                    "page_num": 1,
                    "query": query,
                    "remoteplace": "txt.newclient.top",
                    "search_type": 0,
                    "searchid": search_id
                }
            }
        });
        let raw = serde_json::to_string(&body).map_err(|e| format!("QQ音乐搜索编码失败: {e}"))?;
        let sign = qq_zzc_sign(&raw);
        let resp = self
            .client
            .post(format!("https://u.y.qq.com/cgi-bin/musics.fcg?sign={sign}"))
            .header(reqwest::header::USER_AGENT, "QQMusic 14090508(android 12)")
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .timeout(Duration::from_secs(5))
            .body(raw)
            .send()
            .map_err(|e| format!("QQ音乐搜索失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("QQ音乐搜索 HTTP {}", status.as_u16()));
        }
        let json: Value = resp.json().map_err(|e| format!("QQ音乐搜索解析失败: {e}"))?;
        let top_code = val_i64(json.get("code").unwrap_or(&Value::Null));
        let result = json.get("music.search.SearchCgiService").or_else(|| json.get("req"));
        let code = val_i64(result.and_then(|r| r.get("code")).unwrap_or(&Value::Null));
        if code != 0 {
            return Err(format!("QQ音乐搜索错误（code {top_code}/{code}）"));
        }
        let pending = result
            .and_then(|r| r.pointer("/data/body/item_song"))
            .or_else(|| result.and_then(|r| r.pointer("/data/body/song/list")));
        let list = pending
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut tracks = Vec::new();
        for item in list.iter().take(limit) {
            if let Some(track) = qq_song_track(item) {
                if !tracks.iter().any(|t: &Track| t.id == track.id) {
                    tracks.push(track);
                }
            }
        }
        Ok(tracks)
    }

    fn search_qq_legacy(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let limit_s = limit.to_string();
        let resp = self
            .client
            .get("https://c.y.qq.com/soso/fcgi-bin/client_search_cp")
            .query(&[
                ("w", query),
                ("format", "json"),
                ("p", "1"),
                ("n", limit_s.as_str()),
                ("cr", "1"),
                ("new_json", "1"),
            ])
            .headers(browser_json_headers("https://y.qq.com/", "https://y.qq.com"))
            .timeout(Duration::from_secs(4))
            .send()
            .map_err(|e| format!("QQ音乐搜索失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("QQ音乐搜索 HTTP {}", status.as_u16()));
        }
        let json: Value = resp.json().map_err(|e| format!("QQ音乐搜索解析失败: {e}"))?;
        let code = val_i64(json.get("code").unwrap_or(&Value::Null));
        if code != 0 {
            return Err(format!("QQ音乐搜索错误（code {code}）"));
        }
        let mut tracks = Vec::new();
        if let Some(list) = json.pointer("/data/song/list").and_then(|v| v.as_array()) {
            for item in list.iter().take(limit) {
                if let Some(track) = qq_song_track(item) {
                    if !tracks.iter().any(|t: &Track| t.id == track.id) {
                        tracks.push(track);
                    }
                }
            }
        }
        Ok(tracks)
    }

    fn search_kugou(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let pagesize = limit.to_string();
        let resp = self
            .client
            .get("https://songsearch.kugou.com/song_search_v2")
            .query(&[
                ("keyword", query),
                ("page", "1"),
                ("pagesize", pagesize.as_str()),
                ("platform", "WebFilter"),
                ("tag", "em"),
                ("filter", "2"),
                ("iscorrection", "1"),
                ("privilege_filter", "0"),
            ])
            .headers(browser_json_headers("https://www.kugou.com/", "https://www.kugou.com"))
            .send()
            .map_err(|e| format!("酷狗音乐搜索失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("酷狗音乐搜索 HTTP {}", status.as_u16()));
        }
        let json: Value = resp.json().map_err(|e| format!("酷狗音乐搜索解析失败: {e}"))?;
        let errcode = val_i64(json.get("errcode").unwrap_or(&Value::Null));
        if errcode != 0 {
            let err = val_str(json.get("error").unwrap_or(&Value::Null));
            return Err(format!(
                "酷狗音乐搜索错误（errcode {errcode}）{}",
                if err.trim().is_empty() { String::new() } else { format!("：{err}") }
            ));
        }
        let mut tracks = Vec::new();
        if let Some(list) = json.pointer("/data/lists").and_then(|v| v.as_array()) {
            for item in list {
                if tracks.len() >= limit {
                    break;
                }
                let hash = val_str(item.get("FileHash").unwrap_or(&Value::Null)).trim().to_uppercase();
                let title = strip_html(&val_str(item.get("SongName").unwrap_or(&Value::Null)))
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                if hash.is_empty() || title.is_empty() {
                    continue;
                }
                if tracks.iter().any(|t: &Track| t.id == hash) {
                    continue;
                }
                let artist = strip_html(&val_str(item.get("SingerName").unwrap_or(&Value::Null)))
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                let album = strip_html(&val_str(item.get("AlbumName").unwrap_or(&Value::Null)))
                    .trim()
                    .to_string();
                let duration_ms = val_i64(item.get("Duration").unwrap_or(&Value::Null)) * 1000;
                let mut cover = val_str(item.get("Image").unwrap_or(&Value::Null));
                if cover.trim().is_empty() {
                    cover = val_str(item.get("AlbumImage").unwrap_or(&Value::Null));
                }
                let cover_url = if cover.trim().is_empty() {
                    String::new()
                } else {
                    normalize_url(&cover.trim().replace("{size}", "400"))
                };
                let album_id = val_str(item.get("AlbumID").unwrap_or(&Value::Null)).trim().to_string();
                tracks.push(Track {
                    id: hash,
                    source: "kugou".into(),
                    title,
                    artist,
                    album,
                    duration_ms,
                    cover_url,
                    local_path: None,
                    artwork_path: None,
                    preview: false,
                    play_count: None,
                    extra: if album_id.is_empty() || album_id == "0" { None } else { Some(album_id) },
                });
            }
        }
        Ok(tracks)
    }

    fn search_kuwo(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        // Fetch a few extra rows and re-rank: Kuwo often puts KTV / medley
        // clips ahead of the real song for exact queries.
        let fetch_n = (limit * 2).clamp(10, 30);
        let rn = fetch_n.to_string();
        let resp = self
            .client
            .get("http://search.kuwo.cn/r.s")
            .query(&[
                ("all", query),
                ("ft", "music"),
                ("itemset", "web_2013"),
                ("client", "kt"),
                ("pn", "0"),
                ("rn", rn.as_str()),
                ("rformat", "json"),
                ("encoding", "utf8"),
            ])
            .headers(header_map(&[
                ("Referer", "http://www.kuwo.cn/"),
                ("User-Agent", UA_WEB),
                ("Accept", "*/*"),
            ]))
            .send()
            .map_err(|e| format!("酷我音乐搜索失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("酷我音乐搜索 HTTP {}", status.as_u16()));
        }
        let text = resp.text().map_err(|e| format!("酷我音乐响应读取失败: {e}"))?;
        let json = parse_relaxed_json(&text).map_err(|e| format!("酷我音乐搜索解析失败: {e}"))?;
        let mut tracks: Vec<Track> = Vec::new();
        if let Some(list) = json.get("abslist").and_then(|v| v.as_array()) {
            for item in list {
                let raw_id = val_str(item.get("MUSICRID").unwrap_or(&Value::Null));
                let id = raw_id
                    .rsplit_once('_')
                    .map(|(_, r)| r.to_string())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| val_str(item.get("DC_TARGETID").unwrap_or(&Value::Null)));
                let title = kuwo_clean(&val_str(item.get("NAME").unwrap_or(&Value::Null)));
                if id.is_empty() || title.is_empty() {
                    continue;
                }
                let mut artist = kuwo_clean(&val_str(item.get("ARTIST").unwrap_or(&Value::Null)));
                if artist.is_empty() {
                    artist = kuwo_clean(&val_str(item.get("AARTIST").unwrap_or(&Value::Null)));
                }
                let album = kuwo_clean(&val_str(item.get("ALBUM").unwrap_or(&Value::Null)));
                let duration_ms = val_i64(item.get("DURATION").unwrap_or(&Value::Null)) * 1000;
                tracks.push(Track {
                    id,
                    source: "kuwo".into(),
                    title,
                    artist,
                    album,
                    duration_ms,
                    cover_url: String::new(),
                    local_path: None,
                    artwork_path: None,
                    preview: false,
                    play_count: None,
                    extra: None,
                });
            }
        }
        let tokens = query_tokens(query);
        tracks.sort_by_key(|t| std::cmp::Reverse(score_search_track(t, &tokens)));
        tracks.truncate(limit);
        Ok(tracks)
    }

    fn search_migu(&self, query: &str, limit: usize) -> Result<Vec<Track>, String> {
        let page_size = limit.to_string();
        let resp = self
            .client
            .get("https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do")
            .query(&[
                ("text", query),
                ("pageNo", "1"),
                ("pageSize", page_size.as_str()),
                ("isCorrect", "1"),
                ("sort", "1"),
                ("searchSwitch", "{\"song\":1,\"album\":0,\"singer\":0,\"tagSong\":0,\"mv\":0}"),
            ])
            .headers(header_map(&[
                ("User-Agent", UA_MOBILE_IPHONE),
                ("Referer", "https://m.music.migu.cn/music-web/"),
                ("Accept", "application/json, text/plain, */*"),
            ]))
            .send()
            .map_err(|e| format!("咪咕音乐搜索失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("咪咕音乐搜索 HTTP {}", status.as_u16()));
        }
        let json: Value = resp.json().map_err(|e| format!("咪咕音乐搜索解析失败: {e}"))?;
        let code = val_str(json.get("code").unwrap_or(&Value::Null));
        if !code.is_empty() && code != "000000" {
            let info = val_str(json.get("info").unwrap_or(&Value::Null));
            return Err(format!("咪咕音乐搜索错误（code {code}）{info}"));
        }
        let mut tracks = Vec::new();
        if let Some(list) = json.pointer("/songResultData/result").and_then(|v| v.as_array()) {
            for item in list {
                if tracks.len() >= limit {
                    break;
                }
                let copyright = val_str(item.get("copyrightId").unwrap_or(&Value::Null));
                let raw_id = val_str(item.get("id").unwrap_or(&Value::Null));
                let id = if !copyright.trim().is_empty() { copyright } else { raw_id };
                let title = strip_html(&val_str(item.get("name").unwrap_or(&Value::Null)))
                    .trim()
                    .to_string();
                if id.is_empty() || title.is_empty() {
                    continue;
                }
                let artist = join_names(item.get("singers"), "name");
                let album = item
                    .get("albums")
                    .and_then(|v| v.as_array())
                    .and_then(|a| a.first())
                    .map(|a| val_str(a.get("name").unwrap_or(&Value::Null)).trim().to_string())
                    .unwrap_or_default();
                let cover_url = item
                    .get("imgItems")
                    .and_then(|v| v.as_array())
                    .and_then(|arr| {
                        arr.iter()
                            .find(|x| val_str(x.get("imgSizeType").unwrap_or(&Value::Null)) == "02")
                            .or_else(|| arr.first())
                    })
                    .map(|x| normalize_url(&val_str(x.get("img").unwrap_or(&Value::Null))))
                    .unwrap_or_default();
                tracks.push(Track {
                    id,
                    source: "migu".into(),
                    title,
                    artist,
                    album,
                    duration_ms: 0,
                    cover_url,
                    local_path: None,
                    artwork_path: None,
                    preview: false,
                    play_count: None,
                    extra: None,
                });
            }
        }
        Ok(tracks)
    }

    // ───────────────────────────── resolve ─────────────────────────────

    /// Starts independent provider workers and forwards outcomes as they arrive.
    /// The core owns the deadline and validates downloaded bytes before caching;
    /// a slow or stale stream therefore never blocks a healthy provider.
    pub fn start_resolution(self: &Arc<Self>, track: &Track, tx: mpsc::Sender<ResolveEvent>) -> Result<usize, String> {
        let platform = track.source.trim().to_lowercase();
        if !is_lx_platform(&platform) {
            return Err(format!("不支持的平台: {}", track.source));
        }
        if track.id.trim().is_empty() {
            return Err("曲目缺少平台 ID".into());
        }
        let mut pending = 0usize;

        // HYW stays opportunistic: request lossless FLAC first with a bounded timeout.
        {
            let lx = Arc::clone(self);
            let tr = track.clone();
            let plat = platform.clone();
            spawn_provider(tx.clone(), "HYW", move || {
                let params = hyw_params(&tr, &plat, "flac");
                match lx.hyw_once(&params, Duration::from_secs(4)) {
                    Ok(stream) => (vec![stream], Vec::new()),
                    Err(error) => (Vec::new(), vec![format!("HYW: {error}")]),
                }
            });
            pending += 1;
        }

        match platform.as_str() {
            "qq" => {
                let lx = Arc::clone(self);
                let mid = track.id.trim().to_string();
                spawn_provider(tx.clone(), "QQ音乐", move || lx.resolve_qq_fast(&mid));
                pending += 1;
            }
            "kugou" => {
                let lx = Arc::clone(self);
                let hash = track.id.trim().to_string();
                spawn_provider(tx.clone(), "酷狗直链", move || lx.kugou_mobile_candidates(&hash));
                pending += 1;
                let lx = Arc::clone(self);
                let hash = track.id.trim().to_string();
                spawn_provider(tx.clone(), "酷狗备用", move || lx.kugou_tracker_candidates(&hash));
                pending += 1;
            }
            "netease" => {
                let id = track.id.trim().to_string();
                spawn_provider(tx.clone(), "网易云外链", move || (netease_outer_candidate(&id), Vec::new()));
                pending += 1;
            }
            _ => {}
        }

        // Cross-source recovery uses metadata already in the queue. When
        // aggregated search already fused a direct QQ songmid hint, resolve it
        // directly (unlocking Hi-Res / FLAC without an extra search hop).
        let hints = crate::model::TrackHints::parse(track.extra.as_deref());
        if platform != "qq" {
            if let Some(mid) = hints.qq_mid.filter(|m| !m.trim().is_empty()) {
                let lx = Arc::clone(self);
                spawn_provider(tx.clone(), "QQ跨源", move || lx.resolve_qq_fast(&mid));
                pending += 1;
            } else if !track.title.trim().is_empty() {
                let lx = Arc::clone(self);
                let tr = track.clone();
                spawn_provider(tx.clone(), "QQ跨源", move || lx.qq_cross_source_candidates(&tr));
                pending += 1;
            }
        }

        // Last-resort keyword relay for platforms whose own direct links are
        // gated. It is not raced against the higher-bitrate QQ path for
        // NetEase/QQ, where it would otherwise win with a low-bitrate stream.
        if matches!(platform.as_str(), "kugou" | "kuwo" | "migu") && !track.title.trim().is_empty() {
            let lx = Arc::clone(self);
            let tr = track.clone();
            spawn_provider(tx.clone(), "酷我备用", move || match lx.kuwo_relay_candidate(&tr) {
                Ok(stream) => (vec![stream], Vec::new()),
                Err(error) => (Vec::new(), vec![error]),
            });
            pending += 1;
        }
        Ok(pending)
    }

    /// Download and inspect audio off the calling thread. Only the core writes
    /// the winning stream into the cache, so concurrent workers cannot collide.
    pub fn download_async(self: &Arc<Self>, tx: mpsc::Sender<ResolveEvent>, stream: LxStream) {
        let lx = Arc::clone(self);
        std::thread::spawn(move || match lx.download(&stream.url) {
            Ok(bytes) => {
                let ext = crate::cache::sniff_audio_ext(&bytes).to_string();
                let duration_ms = crate::metadata::probe_bytes_duration_ms(&bytes, &ext).unwrap_or(0);
                let _ = tx.send(ResolveEvent::Downloaded { stream, bytes, duration_ms, ext });
            }
            Err(error) => {
                let _ = tx.send(ResolveEvent::DownloadFailed { stream, error });
            }
        });
    }

    fn hyw_once(&self, params: &[(&str, String)], timeout: Duration) -> Result<LxStream, String> {
        let resp = self
            .client
            .get(format!("{HYW_BASE}/api/music/url"))
            .query(params)
            .header("User-Agent", HYW_UA)
            .header("X-Card-Key", HYW_KEY)
            .header("Accept", "application/json, text/plain, */*")
            .timeout(timeout)
            .send()
            .map_err(|e| format!("请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("响应读取失败: {e}"))?;
        if !status.is_success() {
            return Err(format!("HTTP {} {}", status.as_u16(), preview_text(&text)));
        }
        let v: Value = serde_json::from_str(&text)
            .map_err(|_| format!("返回异常: {}", preview_text(&text)))?;
        let code = val_i64(v.get("code").unwrap_or(&Value::Null));
        if code != 200 {
            let msg = val_str(v.get("msg").or_else(|| v.get("message")).unwrap_or(&Value::Null));
            return Err(format!("code {code}{}", if msg.trim().is_empty() { String::new() } else { format!(": {}", msg.trim()) }));
        }
        let mut url = val_str(v.get("url").unwrap_or(&Value::Null));
        if url.trim().is_empty() {
            url = val_str(v.pointer("/data/url").unwrap_or(&Value::Null));
        }
        let url = url.trim().to_string();
        if !url.starts_with("http") {
            return Err("未返回音频地址".into());
        }
        let actual = {
            let a = val_str(v.get("actualQuality").unwrap_or(&Value::Null));
            let q = val_str(v.get("quality").unwrap_or(&Value::Null));
            let r = val_str(v.get("requestedQuality").unwrap_or(&Value::Null));
            if !a.trim().is_empty() { a } else if !q.trim().is_empty() { q } else { r }
        };
        let quality = if actual.trim().is_empty() { "320k".to_string() } else { actual.trim().to_lowercase() };
        let mut source_name = val_str(v.get("sourceName").unwrap_or(&Value::Null));
        if source_name.trim().is_empty() {
            source_name = val_str(v.get("source").unwrap_or(&Value::Null));
        }
        let preview_hint = v.get("preview").and_then(|x| x.as_bool()).unwrap_or(false);
        Ok(LxStream {
            format_hint: format_from_url(&url),
            bitrate: bitrate_from_quality(&quality),
            url,
            quality,
            source_name: if source_name.trim().is_empty() { "HYW 聚合".into() } else { source_name.trim().to_string() },
            preview_hint,
        })
    }

    /// Race `vkeys` (Hi-Res / Lossless FLAC + 320k) and `xunhuisi` (320k backup).
    /// Returns immediately when a lossless/Hi-Res stream arrives; if `xunhuisi`'s
    /// 320k finishes slightly earlier, waits briefly for `vkeys` so Hi-Res / FLAC
    /// is never discarded by a 30ms API race.
    fn resolve_qq_fast(self: &Arc<Self>, mid: &str) -> (Vec<LxStream>, Vec<String>) {
        let (tx, rx) = mpsc::channel();
        {
            let lx = Arc::clone(self);
            let id = mid.to_string();
            spawn_provider(tx.clone(), "vkeys", move || lx.vkeys_candidates(&id));
        }
        {
            let lx = Arc::clone(self);
            let id = mid.to_string();
            spawn_provider(tx.clone(), "xunhuisi", move || lx.xunhuisi_candidates(&id));
        }
        drop(tx);
        let mut errors = Vec::new();
        let mut lossy_candidates: Vec<LxStream> = Vec::new();
        for i in 0..2 {
            let wait = if !lossy_candidates.is_empty() {
                Duration::from_secs(3)
            } else {
                Duration::from_secs(8)
            };
            match rx.recv_timeout(wait) {
                Ok(ResolveEvent::Provider(outcome)) => {
                    let ProviderOutcome { candidates, errors: worker_errors, .. } = outcome;
                    errors.extend(worker_errors);
                    if candidates.iter().any(is_lossless_stream) {
                        return (candidates, errors);
                    }
                    if !candidates.is_empty() && lossy_candidates.is_empty() {
                        lossy_candidates = candidates;
                        if i == 1 {
                            break;
                        }
                    }
                }
                Ok(_) => {}
                Err(_) => {
                    if lossy_candidates.is_empty() {
                        errors.push("QQ 音乐备用源响应超时".into());
                    }
                    break;
                }
            }
        }
        (lossy_candidates, errors)
    }

    /// Query vkeys for Hi-Res / Lossless FLAC and 320k fallback in parallel so
    /// lossless tiers are discovered in ~0.35s without sequential round-trips.
    fn vkeys_candidates(&self, mid: &str) -> (Vec<LxStream>, Vec<String>) {
        // Quality codes on api.vkeys.cn/music/tencent/song/link:
        //   10 = SQ Lossless / Hi-Res FLAC (25–53 MB, broadest availability & fast download),
        //   11 = Hi-Res 24-bit FLAC, 13 = Spatial/Lossless FLAC, 8 = 320k MP3, 6 = 128k MP3.
        let tiers: [(&str, &str); 4] = [
            ("10", "FLAC 无损"),
            ("11", "Hi-Res"),
            ("13", "FLAC 无损"),
            ("8", "320k"),
        ];
        let results: Vec<Result<LxStream, String>> = std::thread::scope(|s| {
            let handles: Vec<_> = tiers
                .iter()
                .map(|&(code_q, label)| {
                    s.spawn(move || self.vkeys_once(mid, code_q, label))
                })
                .collect();
            handles
                .into_iter()
                .map(|h| h.join().unwrap_or_else(|_| Err("vkeys worker panic".into())))
                .collect()
        });

        let mut out = Vec::new();
        let mut errs = Vec::new();
        let mut lossy_fallback: Option<LxStream> = None;
        for (idx, res) in results.into_iter().enumerate() {
            match res {
                Ok(stream) => {
                    if idx < 3 {
                        // Emit only the single best lossless/Hi-Res stream so it gets
                        // 100% of download bandwidth without competing against a 320k download.
                        if out.is_empty() {
                            out.push(stream);
                        }
                    } else {
                        lossy_fallback = Some(stream);
                    }
                }
                Err(e) => errs.push(e),
            }
        }
        if out.is_empty() {
            if let Some(s) = lossy_fallback {
                out.push(s);
            } else {
                match self.vkeys_once(mid, "6", "128k") {
                    Ok(stream) => out.push(stream),
                    Err(e) => errs.push(e),
                }
            }
        }
        (out, errs)
    }

    fn vkeys_once(&self, mid: &str, code_q: &str, fallback_label: &str) -> Result<LxStream, String> {
        let v: Value = self
            .client
            .get("https://api.vkeys.cn/music/tencent/song/link")
            .query(&[("mid", mid), ("quality", code_q)])
            .header("User-Agent", UA_WEB)
            .header("Accept", "application/json")
            .timeout(Duration::from_secs(4))
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.json::<Value>())
            .map_err(|e| format!("vkeys(q={code_q}): {e}"))?;

        let api_code = val_i64(v.get("code").unwrap_or(&Value::Null));
        if api_code != 0 {
            let msg = val_str(v.get("message").unwrap_or(&Value::Null));
            return Err(format!("vkeys(q={code_q}): code {api_code} {msg}"));
        }
        let data = v.get("data").cloned().unwrap_or(Value::Null);
        let mut url = val_str(data.get("url").unwrap_or(&Value::Null));
        if url.trim().is_empty() {
            url = val_str(data.get("link").unwrap_or(&Value::Null));
        }
        let url = url.trim().to_string();
        if !url.starts_with("http") {
            return Err(format!("vkeys(q={code_q}): 未返回音频地址"));
        }
        let kbps_str = val_str(data.get("kbps").unwrap_or(&Value::Null)).trim().to_lowercase();
        let bitrate = bitrate_from_quality(&kbps_str);
        // When a track lacks a requested Hi-Res/FLAC master, vkeys returns `kbps: "0kbps"`
        // with a dead 404 URL; reject those immediately so the next valid tier wins.
        if (code_q == "11" || code_q == "10" || code_q == "13")
            && (kbps_str == "0kbps" || kbps_str == "0k" || bitrate == Some(0))
        {
            return Err(format!("vkeys(q={code_q}): 无此母带文件"));
        }
        let kbps_num = bitrate.map(|b| if b > 10_000 { b / 1000 } else { b }).unwrap_or(0);
        let fmt = format_from_url(&url);
        let quality = if code_q == "11" || kbps_num >= 1411 {
            "Hi-Res".to_string()
        } else if fmt == "flac" || code_q == "10" || code_q == "13" || kbps_num >= 700 {
            "FLAC 无损".to_string()
        } else if !kbps_str.is_empty() {
            kbps_str
        } else {
            fallback_label.to_string()
        };
        Ok(LxStream {
            format_hint: fmt,
            bitrate,
            url,
            quality,
            source_name: "vkeys".into(),
            preview_hint: false,
        })
    }

    fn xunhuisi_candidates(&self, mid: &str) -> (Vec<LxStream>, Vec<String>) {
        let attempt = self
            .client
            .get("https://api.xunhuisi.store/API/QQMusic/Song.php")
            .query(&[("mid", mid), ("type", "json")])
            .header("User-Agent", UA_WEB)
            .header("Accept", "application/json")
            .timeout(Duration::from_secs(7))
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.json::<Value>());
        match attempt {
            Ok(v) => {
                let api_code = val_i64(v.get("code").unwrap_or(&Value::Null));
                let url = val_str(v.get("music_url").unwrap_or(&Value::Null)).trim().to_string();
                if api_code == 200 && url.starts_with("http") {
                    let raw_quality = val_str(v.get("quality").unwrap_or(&Value::Null));
                    let quality = if raw_quality.trim().is_empty() { "320k".to_string() } else { raw_quality.trim().to_string() };
                    let bitrate = bitrate_from_quality(&raw_quality).or(Some(320_000));
                    (vec![LxStream {
                        format_hint: format_from_url(&url),
                        bitrate,
                        url,
                        quality,
                        source_name: "xunhuisi".into(),
                        preview_hint: false,
                    }], Vec::new())
                } else {
                    (Vec::new(), vec![format!("xunhuisi: code {api_code}")])
                }
            }
            Err(e) => (Vec::new(), vec![format!("xunhuisi: {e}")]),
        }
    }

    fn kugou_mobile_candidates(&self, hash: &str) -> (Vec<LxStream>, Vec<String>) {
        let attempt = self
            .client
            .get("https://m.kugou.com/app/i/getSongInfo.php")
            .query(&[("cmd", "playInfo"), ("hash", hash)])
            .headers(header_map(&[("User-Agent", UA_MOBILE_IPHONE), ("Referer", "https://m.kugou.com/")]))
            .timeout(Duration::from_secs(4))
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.json::<Value>());
        match attempt {
            Ok(v) => {
                let mut urls: Vec<String> = Vec::new();
                let primary = val_str(v.get("url").unwrap_or(&Value::Null)).trim().to_string();
                if primary.starts_with("http") { urls.push(primary); }
                if let Some(backups) = v.get("backup_url").and_then(|x| x.as_array()) {
                    for backup in backups {
                        let url = val_str(backup).trim().to_string();
                        if url.starts_with("http") && !urls.contains(&url) { urls.push(url); }
                    }
                }
                if urls.is_empty() {
                    return (Vec::new(), vec![format!("酷狗直链未返回地址（status {}）", val_i64(v.get("status").unwrap_or(&Value::Null)))]);
                }
                let raw_rate = val_i64(v.get("bitRate").unwrap_or(&Value::Null));
                let (quality, bitrate) = kugou_rate(raw_rate);
                let mut format = val_str(v.get("extName").unwrap_or(&Value::Null)).trim().to_lowercase();
                let out = urls.into_iter().map(|url| {
                    if format.is_empty() { format = format_from_url(&url); }
                    LxStream {
                        format_hint: format.clone(), bitrate, url, quality: quality.clone(), source_name: "酷狗直链".into(), preview_hint: false,
                    }
                }).collect();
                (out, Vec::new())
            }
            Err(e) => (Vec::new(), vec![format!("酷狗直链: {e}")]),
        }
    }

    fn kugou_tracker_candidates(&self, hash: &str) -> (Vec<LxStream>, Vec<String>) {
        let key = format!("{:x}", md5::compute(format!("{hash}kgcloudv2")));
        let attempt = self
            .client
            .get("https://trackercdn.kugou.com/i/v2/")
            .query(&[("hash", hash), ("key", key.as_str()), ("cmd", "25"), ("behavior", "play"), ("pid", "1")])
            .headers(header_map(&[("User-Agent", UA_MOBILE_IPHONE), ("Referer", "https://m.kugou.com/")]))
            .timeout(Duration::from_secs(4))
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.json::<Value>());
        match attempt {
            Ok(v) => {
                let status = val_i64(v.get("status").unwrap_or(&Value::Null));
                let urls: Vec<String> = v.get("url").and_then(|x| x.as_array()).map(|items| {
                    items.iter().map(|x| val_str(x).trim().to_string()).filter(|x| x.starts_with("http")).collect()
                }).unwrap_or_default();
                if status != 1 || urls.is_empty() {
                    return (Vec::new(), Vec::new());
                }
                let (quality, bitrate) = kugou_rate(val_i64(v.get("bitRate").unwrap_or(&Value::Null)));
                let ext = val_str(v.get("extName").unwrap_or(&Value::Null)).trim().to_lowercase();
                let out = urls.into_iter().map(|url| LxStream {
                    format_hint: if ext.is_empty() { format_from_url(&url) } else { ext.clone() },
                    bitrate, url, quality: quality.clone(), source_name: "酷狗备用".into(), preview_hint: false,
                }).collect();
                (out, Vec::new())
            }
            Err(e) => (Vec::new(), vec![format!("酷狗备用: {e}")]),
        }
    }

    fn qq_cross_source_candidates(self: &Arc<Self>, track: &Track) -> (Vec<LxStream>, Vec<String>) {
        let mut query = track.title.trim().to_string();
        if !track.artist.trim().is_empty() { query.push(' '); query.push_str(track.artist.trim()); }
        let found = match self.search_qq(&query, 8) {
            Ok(list) => list,
            Err(error) => return (Vec::new(), vec![format!("QQ 跨源搜索失败: {error}")]),
        };
        let best = found.into_iter()
            .filter(|candidate| names_match(&track.title, &candidate.title) && artists_match(&track.artist, &candidate.artist))
            .min_by_key(|candidate| if track.duration_ms > 0 { (candidate.duration_ms - track.duration_ms).abs() } else { 0 });
        let Some(candidate) = best else {
            return (Vec::new(), vec![format!("QQ 跨源: 未找到与「{}」同名同歌手的录音", track.title.trim())]);
        };
        let (mut candidates, errors) = self.resolve_qq_fast(&candidate.id);
        for stream in &mut candidates { stream.source_name = format!("QQ跨源·{}", stream.source_name); }
        (candidates, errors)
    }

    fn kuwo_relay_candidate(&self, track: &Track) -> Result<LxStream, String> {
        let mut query = track.title.trim().to_string();
        if !track.artist.trim().is_empty() { query.push(' '); query.push_str(track.artist.trim()); }
        if query.is_empty() { return Err("缺少歌名，无法查询备用音源".into()); }
        let v: Value = self
            .client
            .get("https://oiapi.net/api/Kuwo")
            .query(&[("msg", query.as_str()), ("n", "1"), ("br", "5")])
            .header("User-Agent", UA_WEB)
            .header("Accept", "application/json")
            .timeout(Duration::from_secs(4))
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.json())
            .map_err(|e| format!("备用查询失败: {e}"))?;
        let code = val_i64(v.get("code").unwrap_or(&Value::Null));
        if code != 1 {
            let message = val_str(v.get("message").unwrap_or(&Value::Null));
            return Err(format!("没有可用结果（code {code}）{}", if message.is_empty() { String::new() } else { format!(": {}", preview_text(&message)) }));
        }
        let data = v.get("data").filter(|d| d.is_object()).ok_or_else(|| "未返回曲目信息".to_string())?;
        let returned_title = val_str(data.get("song").unwrap_or(&Value::Null));
        let returned_artist = val_str(data.get("singer").unwrap_or(&Value::Null));
        if !names_match(&track.title, &returned_title) || !artists_match(&track.artist, &returned_artist) {
            return Err(format!("返回曲目不匹配: {returned_title} / {returned_artist}"));
        }
        let url = val_str(data.get("url").unwrap_or(&Value::Null)).trim().to_string();
        if !url.starts_with("http") { return Err("未返回音频地址".into()); }
        let bitrate_kbps = val_i64(data.get("bitrate").unwrap_or(&Value::Null));
        let mut format = val_str(data.get("format").unwrap_or(&Value::Null)).trim().to_lowercase();
        if format.is_empty() { format = format_from_url(&url); }
        Ok(LxStream {
            url,
            quality: if bitrate_kbps > 0 { format!("{bitrate_kbps}k") } else { "标准".into() },
            bitrate: if bitrate_kbps > 0 { Some(bitrate_kbps * 1000) } else { None },
            format_hint: format,
            source_name: "酷我备用".into(),
            preview_hint: false,
        })
    }


    // ───────────────────────────── download ─────────────────────────────

    /// Download an audio URL with appropriate browser / platform headers.
    pub fn download(&self, url: &str) -> Result<Vec<u8>, String> {
        let mut headers = header_map(&[
            ("User-Agent", UA_WEB),
            ("Accept", "*/*"),
            ("Accept-Language", "zh-CN,zh;q=0.9"),
        ]);
        if let Some(referer) = crate::adapters::referer_for_url(url) {
            if let Ok(v) = reqwest::header::HeaderValue::from_str(referer) {
                headers.insert(reqwest::header::REFERER, v);
            }
        }
        if url.contains("23.254.145.153") {
            headers.insert("User-Agent", reqwest::header::HeaderValue::from_static(HYW_UA));
            headers.insert("X-Card-Key", reqwest::header::HeaderValue::from_static(HYW_KEY));
        }
        let resp = self
            .download_client
            .get(url)
            .headers(headers)
            .send()
            .map_err(|e| format!("音频下载失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("音频下载 HTTP {}", status.as_u16()));
        }
        if let Some(len) = resp.content_length() {
            if len > 400 * 1024 * 1024 {
                return Err("音频文件过大".into());
            }
        }
        let bytes = resp.bytes().map_err(|e| format!("音频读取失败: {e}"))?;
        if bytes.len() < 2048 {
            return Err("返回内容过小，不是有效音频".into());
        }
        if !looks_like_audio(&bytes) {
            return Err("返回内容不是有效音频".into());
        }
        Ok(bytes.to_vec())
    }
}

/// Returns true if a stream candidate represents Lossless FLAC or Hi-Res audio.
pub fn is_lossless_stream(stream: &LxStream) -> bool {
    let fmt = stream.format_hint.to_lowercase();
    let q = stream.quality.to_lowercase();
    let kbps = stream
        .bitrate
        .map(|b| if b > 10_000 { b / 1000 } else { b })
        .unwrap_or(0);
    fmt == "flac"
        || fmt == "wav"
        || fmt == "alac"
        || q.contains("hi-res")
        || q.contains("hires")
        || q.contains("无损")
        || q.contains("lossless")
        || q.contains("flac")
        || kbps >= 700
}

/// Run one provider on a detached thread. Sends are best-effort because the
/// core may already have selected a winner and dropped its receiver.
fn spawn_provider<F>(tx: mpsc::Sender<ResolveEvent>, source: &'static str, work: F)
where
    F: FnOnce() -> (Vec<LxStream>, Vec<String>) + Send + 'static,
{
    std::thread::spawn(move || {
        let (candidates, errors) = work();
        let _ = tx.send(ResolveEvent::Provider(ProviderOutcome { source, candidates, errors }));
    });
}

fn netease_outer_candidate(id: &str) -> Vec<LxStream> {
    if id.trim().is_empty() { return Vec::new(); }
    vec![LxStream {
        url: format!("https://music.163.com/song/media/outer/url?id={}.mp3", id.trim()),
        quality: "128k".into(), bitrate: Some(128_000), format_hint: "mp3".into(),
        source_name: "网易云外链".into(), preview_hint: false,
    }]
}

/// Kugou reports kbps as 128 on mobile and bps as 128000 on the tracker.
fn kugou_rate(raw: i64) -> (String, Option<i64>) {
    if raw <= 0 { return ("标准".into(), None); }
    let kbps = if raw > 1_000 { raw / 1_000 } else { raw };
    (format!("{kbps}k"), Some(kbps * 1_000))
}

fn normalized_name(text: &str) -> String {
    text.chars().filter(|c| c.is_alphanumeric()).flat_map(|c| c.to_lowercase()).collect()
}

/// Exact names or an annotated edition of the same title are accepted. Missing,
/// unrelated, or merely prefix-sharing titles (e.g. 晴天 vs 晴天娃娃) are not.
/// This is used only for cross-source lookup.
fn names_match(requested: &str, candidate: &str) -> bool {
    let wanted = normalized_name(requested);
    let got = normalized_name(candidate);
    if wanted.is_empty() || got.is_empty() {
        return false;
    }
    if got == wanted {
        return true;
    }
    if !got.starts_with(&wanted) {
        return false;
    }
    // Find where the requested title ends in the raw spelling so punctuation
    // can separate an edition annotation without treating it as part of a name.
    let mut acc = String::new();
    let mut chars = candidate.chars().peekable();
    while let Some(c) = chars.next() {
        for lower in c.to_lowercase().filter(|c| c.is_alphanumeric()) {
            acc.push(lower);
            if acc == wanted {
                return chars.peek().is_some_and(|next| {
                    !next.is_alphanumeric()
                        && matches!(next, ' ' | '\t' | '-' | '—' | '–' | '－' | ':' | '：' | '(' | '（' | '[' | '【' | '{' | '｛' | '《' | '<' | '〈' | ')' | '）' | ']' | '】' | '}' | '｝' | '》' | '>' | '〉' | '·' | '・' | '～' | '~' | '/' | '／' | '|' | '｜' | '•')
                });
            }
            if !wanted.starts_with(&acc) {
                return false;
            }
        }
    }
    false
}

fn artists_match(requested: &str, candidate: &str) -> bool {
    let wanted = normalized_name(requested);
    if wanted.is_empty() { return true; }
    let got = normalized_name(candidate);
    !got.is_empty() && (got == wanted || got.contains(&wanted) || wanted.contains(&got))
}


// ───────────────────────────── helpers ─────────────────────────────

fn hyw_params(track: &Track, platform: &str, quality: &str) -> Vec<(&'static str, String)> {
    let id = track.id.trim();
    let name = track.title.trim();
    let singer = track.artist.trim();
    let mut p: Vec<(&'static str, String)> = vec![
        ("platform", platform.to_string()),
        ("songId", id.to_string()),
        ("quality", quality.to_string()),
        ("key", HYW_KEY.to_string()),
    ];
    if !name.is_empty() {
        p.push(("name", name.to_string()));
    }
    if !singer.is_empty() {
        p.push(("singer", singer.to_string()));
    }
    match platform {
        "wy" => p.push(("songmid", id.to_string())),
        "tx" => {
            p.push(("songmid", id.to_string()));
            let hints = crate::model::TrackHints::parse(track.extra.as_deref());
            let media = hints
                .raw
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or(id);
            p.push(("strMediaMid", media.to_string()));
        }
        "kg" => {
            p.push(("hash", id.to_string()));
            let hints = crate::model::TrackHints::parse(track.extra.as_deref());
            if let Some(album_id) = hints.raw.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                p.push(("albumId", album_id.to_string()));
            }
        }
        "kw" => p.push(("rid", id.to_string())),
        "mg" => p.push(("copyrightId", id.to_string())),
        _ => {}
    }
    p
}

fn query_tokens(query: &str) -> Vec<String> {
    query
        .to_lowercase()
        .split(|c: char| c.is_whitespace() || matches!(c, ',' | '，' | '、' | '/' | '|' | '·'))
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect()
}

/// Relevance score for a search result against the query tokens. Used to
/// re-rank platforms whose raw results are noisy (covers, KTV clips, medleys).
fn score_search_track(t: &Track, tokens: &[String]) -> i32 {
    let name = t.title.to_lowercase();
    let artist = t.artist.to_lowercase();
    let album = t.album.to_lowercase();
    let joined = format!("{name} {artist} {album}");
    let q_lower = tokens.join(" ");
    let mut score = 0i32;
    for tok in tokens {
        if name.contains(tok.as_str()) {
            score += 8;
        }
        if artist.contains(tok.as_str()) {
            score += 10;
        }
        if album.contains(tok.as_str()) {
            score += 4;
        }
    }
    if !tokens.is_empty() && tokens.iter().all(|tok| joined.contains(tok.as_str())) {
        score += 12;
    }
    for tok in tokens {
        if artist
            .split(|c: char| c.is_whitespace() || matches!(c, ',' | '，' | '、' | '/' | '&' | '·'))
            .any(|part| part.trim() == tok.as_str())
        {
            score += 10;
        }
    }
    if tokens.iter().any(|tok| tok == &name) {
        score += 12;
    }
    for bad in [
        "原唱", "翻唱", "伴奏", "伴唱", "ktv", "dj", "铃声", "钢琴", "吉他", "尤克里里", "口琴", "八音盒",
        "女声版", "男声版", "纯音乐", "片段", "remix", "cover", "beat", "live", "现场", "演唱会", "歌友会",
        "巡回", "音乐会", "演奏", "乐器", "instrumental", "karaoke", "升调", "降调", "改编", "串烧", "medley",
        "mashup", "sped up", "slowed",
    ] {
        if name.contains(bad) && !q_lower.contains(bad) {
            score -= 25;
        }
    }
    if name.contains('+') && !q_lower.contains('+') {
        score -= 12;
    }
    if t.duration_ms > 0 && t.duration_ms < 45_000 {
        score -= 15;
    }
    if t.duration_ms > 600_000 {
        score -= 10;
    }
    score
}

fn netease_search_track(item: &Value) -> Option<Track> {
    let id = val_str(item.get("id").unwrap_or(&Value::Null));
    let raw_title = val_str(item.get("name").unwrap_or(&Value::Null));
    // NetEase search occasionally returns spam entries with multi-line prompts
    // as titles; drop those.
    if raw_title.contains('\n') || raw_title.contains('\r') {
        return None;
    }
    let title = raw_title.split_whitespace().collect::<Vec<_>>().join(" ");
    if id.is_empty() || id == "0" || title.is_empty() || title.chars().count() > 100 {
        return None;
    }
    // `cloudsearch/pc` uses ar/al/dt/picUrl; the legacy `search/get` shape uses
    // artists/album/duration. Accept both.
    let artist = {
        let a = join_names(item.get("ar"), "name");
        if a.is_empty() {
            join_names(item.get("artists"), "name")
        } else {
            a
        }
    };
    let album_obj = item
        .get("al")
        .filter(|v| !v.is_null())
        .or_else(|| item.get("album"));
    let album = album_obj
        .and_then(|a| a.get("name"))
        .map(|v| val_str(v).trim().to_string())
        .unwrap_or_default();
    let cover_url = album_obj
        .and_then(|a| a.get("picUrl"))
        .map(|v| normalize_url(&val_str(v)))
        .unwrap_or_default();
    let duration_ms = {
        let dt = val_i64(item.get("dt").unwrap_or(&Value::Null));
        if dt > 0 {
            dt
        } else {
            val_i64(item.get("duration").unwrap_or(&Value::Null))
        }
    };
    Some(Track {
        id,
        source: "netease".into(),
        title,
        artist,
        album,
        duration_ms,
        cover_url,
        local_path: None,
        artwork_path: None,
        preview: false,
        play_count: None,
        extra: None,
    })
}

/// Map a QQ Music song object (mobile musicu item or legacy search item).
fn qq_song_track(item: &Value) -> Option<Track> {
    let mid = {
        let a = val_str(item.get("mid").unwrap_or(&Value::Null));
        if a.trim().is_empty() {
            val_str(item.get("songmid").unwrap_or(&Value::Null))
        } else {
            a
        }
    };
    let mid = mid.trim().to_string();
    let mut title = strip_html(&val_str(item.get("name").or_else(|| item.get("title")).unwrap_or(&Value::Null))).trim().to_string();
    if title.is_empty() {
        title = strip_html(&val_str(item.get("songname").unwrap_or(&Value::Null))).trim().to_string();
    }
    if mid.is_empty() || title.is_empty() {
        return None;
    }
    let artist = join_names(item.get("singer"), "name");
    let album_obj = item.get("album");
    let album = album_obj
        .map(|a| val_str(a.get("name").unwrap_or(&Value::Null)).trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| val_str(item.get("albumname").unwrap_or(&Value::Null)).trim().to_string());
    let album_mid = album_obj
        .map(|a| val_str(a.get("mid").unwrap_or(&Value::Null)).trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| val_str(item.get("albummid").unwrap_or(&Value::Null)).trim().to_string());
    let cover_url = if album_mid.is_empty() {
        String::new()
    } else {
        format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{album_mid}.jpg")
    };
    let interval = val_i64(item.get("interval").unwrap_or(&Value::Null));
    let duration_ms = if interval > 10_000 { interval } else { interval * 1000 };
    let media_mid = [
        item.pointer("/file/strMediaMid").cloned(),
        item.pointer("/file/media_mid").cloned(),
        item.get("strMediaMid").cloned(),
        item.pointer("/file/str_media_mid").cloned(),
    ]
    .into_iter()
    .flatten()
    .map(|v| val_str(&v).trim().to_string())
    .find(|s| !s.is_empty())
    .unwrap_or_default();
    let extra = if media_mid.is_empty() || media_mid == mid {
        None
    } else {
        Some(media_mid)
    };
    Some(Track {
        id: mid,
        source: "qq".into(),
        title,
        artist,
        album,
        duration_ms,
        cover_url,
        local_path: None,
        artwork_path: None,
        preview: false,
        play_count: None,
        extra,
    })
}

fn join_names(value: Option<&Value>, key: &str) -> String {
    value
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| {
                    let n = val_str(x.get(key).unwrap_or(&Value::Null));
                    let n = n.trim();
                    if n.is_empty() {
                        None
                    } else {
                        Some(n.to_string())
                    }
                })
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default()
}

fn preview_text(s: &str) -> String {
    s.chars().take(100).collect::<String>().replace('\n', " ")
}

fn bitrate_from_quality(q: &str) -> Option<i64> {
    let lower = q.to_lowercase();
    let idx = lower.find('k')?;
    let digits: String = lower[..idx]
        .chars()
        .rev()
        .take_while(|c| c.is_ascii_digit())
        .collect::<String>()
        .chars()
        .rev()
        .collect();
    let kbps = digits.parse::<i64>().ok()?;
    if kbps > 0 {
        Some(kbps * 1000)
    } else {
        None
    }
}

fn format_from_url(url: &str) -> String {
    let path = url.split('?').next().unwrap_or(url).to_lowercase();
    for ext in ["flac", "m4a", "mp3", "aac", "ogg", "wav"] {
        if path.ends_with(&format!(".{ext}")) {
            return ext.to_string();
        }
    }
    "mp3".to_string()
}

fn looks_like_audio(bytes: &[u8]) -> bool {
    crate::cache::looks_like_audio(bytes)
}

fn kuwo_clean(raw: &str) -> String {
    let mut s = raw
        .replace("\\\\u0026", "&")
        .replace("\\u0026", "&")
        .replace("\\/", "/");
    s = decode_entities(&strip_html(&s));
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

// ───────────────────────────── relaxed JSON (Kuwo) ─────────────────────────────

/// Kuwo's search endpoint returns a Python-style object literal with single
/// quotes and unquoted numbers. Parse it into a `serde_json::Value`.
pub(crate) fn parse_relaxed_json(input: &str) -> Result<Value, String> {
    let mut p = RelaxedParser {
        chars: input.chars().collect(),
        pos: 0,
    };
    p.skip_ws();
    let v = p.value()?;
    Ok(v)
}

struct RelaxedParser {
    chars: Vec<char>,
    pos: usize,
}

impl RelaxedParser {
    fn peek(&self) -> Option<char> {
        self.chars.get(self.pos).copied()
    }

    fn bump(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.pos += 1;
        Some(c)
    }

    fn skip_ws(&mut self) {
        while let Some(c) = self.peek() {
            if c.is_whitespace() {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn value(&mut self) -> Result<Value, String> {
        self.skip_ws();
        match self.peek() {
            Some('{') => self.object(),
            Some('[') => self.array(),
            Some('\'') | Some('"') => Ok(Value::String(self.string()?)),
            Some(_) => self.literal_or_number(),
            None => Err("unexpected end of input".into()),
        }
    }

    fn object(&mut self) -> Result<Value, String> {
        self.bump(); // {
        let mut map = serde_json::Map::new();
        loop {
            self.skip_ws();
            match self.peek() {
                Some('}') => {
                    self.bump();
                    break;
                }
                None => return Err("unterminated object".into()),
                _ => {}
            }
            let key = match self.peek() {
                Some('\'') | Some('"') => self.string()?,
                _ => self.bare_key(),
            };
            self.skip_ws();
            if self.peek() == Some(':') {
                self.bump();
            } else {
                return Err(format!("expected ':' after key {key}"));
            }
            let val = self.value()?;
            map.insert(key, val);
            self.skip_ws();
            match self.peek() {
                Some(',') => {
                    self.bump();
                }
                Some('}') => {
                    self.bump();
                    break;
                }
                Some(c) => return Err(format!("unexpected '{c}' in object")),
                None => return Err("unterminated object".into()),
            }
        }
        Ok(Value::Object(map))
    }

    fn array(&mut self) -> Result<Value, String> {
        self.bump(); // [
        let mut items = Vec::new();
        loop {
            self.skip_ws();
            match self.peek() {
                Some(']') => {
                    self.bump();
                    break;
                }
                None => return Err("unterminated array".into()),
                _ => {}
            }
            let val = self.value()?;
            items.push(val);
            self.skip_ws();
            match self.peek() {
                Some(',') => {
                    self.bump();
                }
                Some(']') => {
                    self.bump();
                    break;
                }
                Some(c) => return Err(format!("unexpected '{c}' in array")),
                None => return Err("unterminated array".into()),
            }
        }
        Ok(Value::Array(items))
    }

    fn bare_key(&mut self) -> String {
        let mut out = String::new();
        while let Some(c) = self.peek() {
            if c.is_alphanumeric() || c == '_' || c == '-' {
                out.push(c);
                self.pos += 1;
            } else {
                break;
            }
        }
        out
    }

    fn string(&mut self) -> Result<String, String> {
        let quote = self.bump().ok_or("unexpected end of string")?;
        let mut out = String::new();
        loop {
            let c = self.bump().ok_or("unterminated string")?;
            if c == quote {
                break;
            }
            if c == '\\' {
                let next = self.bump().ok_or("unterminated escape")?;
                match next {
                    'n' => out.push('\n'),
                    't' => out.push('\t'),
                    'r' => out.push('\r'),
                    'b' => out.push('\u{0008}'),
                    'f' => out.push('\u{000C}'),
                    '\\' => out.push('\\'),
                    '\'' => out.push('\''),
                    '"' => out.push('"'),
                    '/' => out.push('/'),
                    'u' => {
                        let mut hex = String::new();
                        for _ in 0..4 {
                            if let Some(h) = self.bump() {
                                hex.push(h);
                            }
                        }
                        if let Ok(code) = u32::from_str_radix(&hex, 16) {
                            if let Some(ch) = char::from_u32(code) {
                                out.push(ch);
                            }
                        }
                    }
                    other => out.push(other),
                }
            } else {
                out.push(c);
            }
        }
        Ok(out)
    }

    fn literal_or_number(&mut self) -> Result<Value, String> {
        let start = self.pos;
        let mut buf = String::new();
        while let Some(c) = self.peek() {
            if c.is_whitespace() || matches!(c, ',' | '}' | ']' | ':' | '{' | '[') {
                break;
            }
            buf.push(c);
            self.pos += 1;
        }
        if buf.is_empty() {
            self.pos = start;
            return Err("unexpected token".into());
        }
        match buf.as_str() {
            "true" | "True" => Ok(Value::Bool(true)),
            "false" | "False" => Ok(Value::Bool(false)),
            "null" | "None" => Ok(Value::Null),
            _ => {
                if !buf.contains('.') && !buf.contains('e') && !buf.contains('E') {
                    if let Ok(n) = buf.parse::<i64>() {
                        return Ok(Value::Number(n.into()));
                    }
                }
                if let Ok(f) = buf.parse::<f64>() {
                    if let Some(n) = serde_json::Number::from_f64(f) {
                        return Ok(Value::Number(n));
                    }
                }
                // Unquoted bare identifier value: keep it as a string.
                Ok(Value::String(buf))
            }
        }
    }
}

static QQ_ID_COUNTER: AtomicU64 = AtomicU64::new(0);

fn next_qq_id() -> u64 {
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64).unwrap_or(0);
    let n = QQ_ID_COUNTER.fetch_add(1, Ordering::Relaxed);
    let mut z = nanos ^ n.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ ((std::process::id() as u64) << 32);
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

/// QQ Music desktop search request signature, matching the public LX Music
/// client implementation. The signing key is part of the request format,
/// not a user credential or a secret obtained from the local installation.
fn qq_zzc_sign(text: &str) -> String {
    let digest = format!("{:x}", Sha1::digest(text.as_bytes()));
    let pick = |indexes: &[usize]| indexes.iter().filter_map(|&i| digest.as_bytes().get(i)).map(|&b| b as char).collect::<String>();
    let part1 = pick(&[23, 14, 6, 36, 16, 40, 7, 19]);
    let part2 = pick(&[16, 1, 32, 12, 19, 27, 8, 5]);
    const SCRAMBLE: [u8; 20] = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179];
    let bytes: Vec<u8> = SCRAMBLE.iter().enumerate().map(|(i, &v)| {
        let hex = &digest[i * 2..i * 2 + 2];
        v ^ u8::from_str_radix(hex, 16).unwrap_or(0)
    }).collect();
    let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
    let b64: String = encoded.chars().filter(|c| !matches!(c, '/' | '+' | '=')).collect();
    format!("zzc{part1}{b64}{part2}").to_lowercase()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_bitrate_from_quality() {
        assert_eq!(bitrate_from_quality("320k"), Some(320_000));
        assert_eq!(bitrate_from_quality("M4A高品质(320kbps AAC)"), Some(320_000));
        assert_eq!(bitrate_from_quality("flac"), None);
    }

    #[test]
    fn detects_formats() {
        assert_eq!(format_from_url("https://a.b/c.mp3?x=1"), "mp3");
        assert_eq!(format_from_url("https://a.b/c.m4a"), "m4a");
        assert_eq!(format_from_url("https://a.b/stream"), "mp3");
    }

    #[test]
    fn signs_qq_desktop_search_with_client_protocol() {
        assert_eq!(qq_zzc_sign("{\"b\":\"测试\",\"a\":1}"), "zzcc98c8cble5lgnfkyw09zt3ijdsk3lshc8dffb7a6");
        assert_ne!(next_qq_id(), next_qq_id());
    }

    #[test]
    fn kugou_rate_normalizes_kbps_and_rejects_zero_metadata() {
        assert_eq!(kugou_rate(128), ("128k".into(), Some(128_000)));
        assert_eq!(kugou_rate(320), ("320k".into(), Some(320_000)));
        assert_eq!(kugou_rate(320_000), ("320k".into(), Some(320_000)));
        assert_eq!(kugou_rate(128_000), ("128k".into(), Some(128_000)));
        assert_eq!(kugou_rate(0), ("标准".into(), None));
    }

    #[test]
    fn cross_source_requires_matching_title_and_artist() {
        assert!(names_match("舍得", "舍得-《双世宠妃》网剧片尾曲"));
        assert!(names_match("晴天", "晴天 (Live)"));
        assert!(names_match("江湖如梦 (戏腔版)", "江湖如梦 (戏腔版) - 现场"));
        assert!(names_match("Sunny Day", "SUNNY DAY (Acoustic)"));
        assert!(!names_match("晴天", "晴天娃娃"));
        assert!(!names_match("晴天", "晴天霹雳"));
        assert!(!names_match("所谓有求而不得", "幻昼 (忧郁PHONK)"));
        assert!(!names_match("江湖如梦 (戏腔版)", "江湖如梦"));
        assert!(!names_match("", ""));
        assert!(artists_match("王唯旖", "王唯旖"));
        assert!(artists_match("周杰伦", "周杰伦 / 费玉清"));
        assert!(!artists_match("音乐文件夹", "耳机分你一半"));
        assert!(!artists_match("音乐文件夹", ""));
    }

    #[test]
    fn validates_audio_magic() {
        assert!(looks_like_audio(b"ID3\x04\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"));
        assert!(looks_like_audio(b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00"));
        assert!(looks_like_audio(b"\xff\xfb\x90\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"));
        assert!(!looks_like_audio(b"<!DOCTYPE html><html><body>404</body></html>"));
    }

    #[test]
    fn parses_kuwo_relaxed_json() {
        let raw = "{'HIT':'2','abslist':[{'NAME':'晴天&nbsp;(Live)','ARTIST':'周杰伦','ALBUM':'','DURATION':'269','MUSICRID':'MUSIC_51685512','DC_TARGETID':'51685512','PAY':0}, {'NAME':'第二首','ARTIST':'A\\\\u0026B','DURATION':'10','MUSICRID':'MUSIC_2'}]}";
        let v = parse_relaxed_json(raw).unwrap();
        let list = v.get("abslist").and_then(|x| x.as_array()).unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(val_str(&list[0]["MUSICRID"]), "MUSIC_51685512");
        assert_eq!(val_i64(&list[0]["DURATION"]), 269);
        assert_eq!(val_i64(&list[0]["PAY"]), 0);
        assert_eq!(kuwo_clean(&val_str(&list[0]["NAME"])), "晴天 (Live)");
        assert_eq!(kuwo_clean(&val_str(&list[1]["ARTIST"])), "A&B");
    }

    #[test]
    fn builds_hyw_params_per_platform() {
        let mut t = Track {
            id: "HASH".into(),
            source: "kugou".into(),
            title: "晴天".into(),
            artist: "周杰伦".into(),
            album: String::new(),
            duration_ms: 0,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: Some("966846".into()),
        };
        let p = hyw_params(&t, "kg", "320k");
        let get = |k: &str| p.iter().find(|(key, _)| *key == k).map(|(_, v)| v.clone());
        assert_eq!(get("hash").as_deref(), Some("HASH"));
        assert_eq!(get("albumId").as_deref(), Some("966846"));
        assert_eq!(get("quality").as_deref(), Some("320k"));
        t.source = "qq".into();
        t.id = "0039MnYb0qxYhV".into();
        t.extra = Some("003Qui1q2u1Zho".into());
        let p = hyw_params(&t, "tx", "320k");
        let get = |k: &str| p.iter().find(|(key, _)| *key == k).map(|(_, v)| v.clone());
        assert_eq!(get("strMediaMid").as_deref(), Some("003Qui1q2u1Zho"));
        assert_eq!(get("songmid").as_deref(), Some("0039MnYb0qxYhV"));
    }
}

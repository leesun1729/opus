//! Account authentication, public profile sync, cloud playlists, and
//! personalized / public discovery feeds for NetEase Cloud Music and Kugou Music.
//!
//! All audio playback continues to run through Opus's multi-source resolver
//! (`Bilibili` + LX 5-platform fallback), so tracks discovered from either
//! account resolve seamlessly regardless of platform restrictions.

use std::collections::{BTreeMap, HashSet};
use std::path::PathBuf;
use std::sync::Mutex;

use reqwest::blocking::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::adapters::music_playlists::MusicPlaylists;
use crate::cache::{atomic_write, now_millis, now_secs};
use crate::http::{build_client, header_map, UA_WEB};
use crate::model::{
    normalize_url, AccountProfile, AccountsState, DiscoveryFeed, QrLoginPoll, QrLoginStart,
    RemotePlaylistDetail, RemotePlaylistSummary, Track,
};

const NETEASE_EAPI_KEY: &[u8; 16] = b"e82ckenh8dichen8";
const KUGOU_WEB_SALT: &str = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt";
const KUGOU_ANDROID_SALT: &str = "OIlwieks28dk2k092lksi2UIkp";
const KUGOU_APPID: &str = "1005";
const KUGOU_CLIENTVER: &str = "20489";
const KUGOU_SRCAPPID: &str = "2919";
const MAX_REMOTE_PLAYLIST_TRACKS: usize = 3000;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct NeteaseSession {
    music_u: String,
    #[serde(default)]
    csrf: String,
    #[serde(default)]
    device_id: String,
    profile: AccountProfile,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct KugouSession {
    token: String,
    userid: String,
    #[serde(default)]
    mid: String,
    #[serde(default)]
    dfid: String,
    profile: AccountProfile,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct PersistedAccounts {
    #[serde(default)]
    device_id: String,
    #[serde(default)]
    kugou_mid: String,
    #[serde(default)]
    netease: Option<NeteaseSession>,
    #[serde(default)]
    kugou: Option<KugouSession>,
}

pub struct AccountManager {
    data_dir: PathBuf,
    client: Client,
    state: Mutex<PersistedAccounts>,
    music_playlists: MusicPlaylists,
}

impl AccountManager {
    pub fn new(data_dir: PathBuf) -> Self {
        let mut persisted = Self::load(&data_dir);
        let mut dirty = false;
        if persisted.device_id.len() < 32 {
            persisted.device_id = generate_hex_id("opus-ne", 52).to_uppercase();
            dirty = true;
        }
        if persisted.kugou_mid.len() < 32 {
            persisted.kugou_mid = generate_hex_id("opus-kg", 32);
            dirty = true;
        }
        if dirty {
            Self::save(&data_dir, &persisted);
        }
        Self {
            data_dir,
            client: build_client(18, false),
            state: Mutex::new(persisted),
            music_playlists: MusicPlaylists::new(),
        }
    }

    fn path(data_dir: &PathBuf) -> PathBuf {
        data_dir.join("accounts.json")
    }

    fn load(data_dir: &PathBuf) -> PersistedAccounts {
        let p = Self::path(data_dir);
        std::fs::read_to_string(p)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    fn save(data_dir: &PathBuf, state: &PersistedAccounts) {
        if let Ok(bytes) = serde_json::to_vec_pretty(state) {
            let _ = atomic_write(&Self::path(data_dir), &bytes);
        }
    }

    pub fn accounts_state(&self) -> AccountsState {
        let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
        AccountsState {
            netease: g.netease.as_ref().map(|s| s.profile.clone()),
            kugou: g.kugou.as_ref().map(|s| s.profile.clone()),
        }
    }

    pub fn logout(&self, platform: &str) -> Result<AccountsState, String> {
        let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
        match platform.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => g.netease = None,
            "kugou" | "kg" => g.kugou = None,
            other => return Err(format!("不支持的账号平台: {other}")),
        }
        Self::save(&self.data_dir, &g);
        Ok(AccountsState {
            netease: g.netease.as_ref().map(|s| s.profile.clone()),
            kugou: g.kugou.as_ref().map(|s| s.profile.clone()),
        })
    }

    pub fn qr_create(&self, platform: &str) -> Result<QrLoginStart, String> {
        match platform.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => self.netease_qr_create(),
            "kugou" | "kg" => self.kugou_qr_create(),
            other => Err(format!("不支持的登录平台: {other}")),
        }
    }

    pub fn qr_poll(&self, platform: &str, key: &str) -> Result<QrLoginPoll, String> {
        match platform.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => self.netease_qr_poll(key),
            "kugou" | "kg" => self.kugou_qr_poll(key),
            other => Err(format!("不支持的登录平台: {other}")),
        }
    }

    pub fn login_cookie(&self, platform: &str, raw: &str) -> Result<AccountProfile, String> {
        match platform.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => self.netease_login_cookie(raw),
            "kugou" | "kg" => self.kugou_login_cookie(raw),
            other => Err(format!("不支持的登录平台: {other}")),
        }
    }

    pub fn refresh_profile(&self, platform: &str) -> Result<AccountProfile, String> {
        match platform.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => {
                let (music_u, csrf, device_id) = {
                    let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                    let s = g
                        .netease
                        .as_ref()
                        .ok_or_else(|| "尚未登录网易云音乐".to_string())?;
                    (s.music_u.clone(), s.csrf.clone(), s.device_id.clone())
                };
                let profile = self.netease_fetch_profile(&music_u, &csrf, &device_id)?;
                let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                g.netease = Some(NeteaseSession {
                    music_u,
                    csrf,
                    device_id,
                    profile: profile.clone(),
                });
                Self::save(&self.data_dir, &g);
                Ok(profile)
            }
            "kugou" | "kg" => {
                let session = {
                    let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                    g.kugou
                        .clone()
                        .ok_or_else(|| "尚未登录酷狗音乐".to_string())?
                };
                let playlists = self.kugou_user_playlists(&session).unwrap_or_default();
                let mut profile = session.profile.clone();
                profile.playlist_count = playlists.len();
                let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(ref mut kg) = g.kugou {
                    kg.profile = profile.clone();
                }
                Self::save(&self.data_dir, &g);
                Ok(profile)
            }
            other => Err(format!("不支持的账号平台: {other}")),
        }
    }

    // ────────────────────────── Discovery Feed ──────────────────────────

    pub fn discover_home(&self) -> DiscoveryFeed {
        let (ne_session, kg_session, device_id, kg_mid) = {
            let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            (
                g.netease.clone(),
                g.kugou.clone(),
                g.device_id.clone(),
                g.kugou_mid.clone(),
            )
        };

        let mut feed = DiscoveryFeed::default();
        let mut notices: Vec<String> = Vec::new();

        // Run NetEase and Kugou discovery concurrently so Home loads quickly.
        std::thread::scope(|scope| {
            let ne_task = scope.spawn(|| {
                let mut daily = Vec::new();
                let mut radar = Vec::new();
                let mut rec_songs = Vec::new();
                let mut rec_pl = Vec::new();
                let mut user_pl = Vec::new();

                if let Some(ref sess) = ne_session {
                    if let Ok(songs) = self.netease_daily_songs(sess) {
                        daily = songs;
                    }
                    if let Ok(fm) = self.netease_personal_fm(sess) {
                        radar = fm;
                    }
                    if let Ok(pls) = self.netease_recommended_playlists(Some(sess), &device_id) {
                        rec_pl = pls;
                    }
                    if let Ok(pls) = self.netease_user_playlists(sess) {
                        user_pl = pls;
                    }
                } else {
                    if let Ok(pls) = self.netease_recommended_playlists(None, &device_id) {
                        rec_pl = pls;
                    }
                }
                if let Ok(songs) = self.netease_public_new_songs(ne_session.as_ref(), &device_id) {
                    rec_songs = songs;
                }
                (daily, radar, rec_songs, rec_pl, user_pl)
            });

            let kg_task = scope.spawn(|| {
                let mut daily = Vec::new();
                let mut rec_pl = Vec::new();
                let mut user_pl = Vec::new();
                if let Some(ref sess) = kg_session {
                    if let Ok(songs) = self.kugou_daily_songs(sess) {
                        daily = songs;
                    }
                    if let Ok(pls) = self.kugou_user_playlists(sess) {
                        user_pl = pls;
                    }
                }
                if let Ok(pls) = self.kugou_recommended_playlists(kg_session.as_ref(), &kg_mid) {
                    rec_pl = pls;
                }
                (daily, rec_pl, user_pl)
            });

            if let Ok((ne_daily, ne_radar, ne_rec_songs, ne_rec_pl, ne_user_pl)) = ne_task.join() {
                feed.daily_songs.extend(ne_daily);
                feed.radar_songs.extend(ne_radar);
                feed.recommended_songs.extend(ne_rec_songs);
                feed.recommended_playlists.extend(ne_rec_pl);
                feed.netease_playlists = ne_user_pl;
            } else {
                notices.push("网易云推荐加载超时".into());
            }

            if let Ok((kg_daily, kg_rec_pl, kg_user_pl)) = kg_task.join() {
                // Interleave Kugou daily songs into daily_songs so both logged-in accounts appear.
                if !kg_daily.is_empty() {
                    if feed.daily_songs.is_empty() {
                        feed.daily_songs = kg_daily;
                    } else {
                        let mut merged = Vec::with_capacity(feed.daily_songs.len() + kg_daily.len());
                        let mut a = std::mem::take(&mut feed.daily_songs).into_iter();
                        let mut b = kg_daily.into_iter();
                        loop {
                            let x = a.next();
                            let y = b.next();
                            if x.is_none() && y.is_none() {
                                break;
                            }
                            if let Some(t) = x {
                                merged.push(t);
                            }
                            if let Some(t) = y {
                                merged.push(t);
                            }
                        }
                        feed.daily_songs = merged;
                    }
                }
                // Interleave Kugou recommended playlists alongside NetEase ones.
                if !kg_rec_pl.is_empty() {
                    let mut merged =
                        Vec::with_capacity(feed.recommended_playlists.len() + kg_rec_pl.len());
                    let mut a = std::mem::take(&mut feed.recommended_playlists).into_iter();
                    let mut b = kg_rec_pl.into_iter();
                    loop {
                        let x = a.next();
                        let y = b.next();
                        if x.is_none() && y.is_none() {
                            break;
                        }
                        if let Some(p) = x {
                            merged.push(p);
                        }
                        if let Some(p) = y {
                            merged.push(p);
                        }
                    }
                    feed.recommended_playlists = merged;
                }
                feed.kugou_playlists = kg_user_pl;
            } else {
                notices.push("酷狗推荐加载超时".into());
            }
        });

        // Deduplicate tracks across sections by normalized title+artist.
        dedup_tracks(&mut feed.daily_songs);
        dedup_tracks(&mut feed.radar_songs);
        dedup_tracks(&mut feed.recommended_songs);

        // If user is logged out, backfill daily_songs and radar_songs from recommended_songs
        // so the Home hero cards are immediately playable out of the box.
        if feed.daily_songs.is_empty() && !feed.recommended_songs.is_empty() {
            feed.daily_songs = feed.recommended_songs.iter().take(20).cloned().collect();
        }
        if feed.radar_songs.is_empty() && !feed.recommended_songs.is_empty() {
            feed.radar_songs = feed
                .recommended_songs
                .iter()
                .rev()
                .take(16)
                .cloned()
                .collect();
        }
        if feed.recommended_songs.is_empty() && !feed.daily_songs.is_empty() {
            feed.recommended_songs = feed.daily_songs.iter().take(18).cloned().collect();
        }

        // Update cached playlist counts in account profiles if synced.
        {
            let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            let mut changed = false;
            if let Some(ref mut ne) = g.netease {
                if !feed.netease_playlists.is_empty()
                    && ne.profile.playlist_count != feed.netease_playlists.len()
                {
                    ne.profile.playlist_count = feed.netease_playlists.len();
                    changed = true;
                }
            }
            if let Some(ref mut kg) = g.kugou {
                if !feed.kugou_playlists.is_empty()
                    && kg.profile.playlist_count != feed.kugou_playlists.len()
                {
                    kg.profile.playlist_count = feed.kugou_playlists.len();
                    changed = true;
                }
            }
            if changed {
                Self::save(&self.data_dir, &g);
            }
        }

        if !notices.is_empty() {
            feed.notice = Some(notices.join("；"));
        }
        feed
    }

    pub fn fetch_remote_playlist(
        &self,
        source: &str,
        playlist_id: &str,
    ) -> Result<RemotePlaylistDetail, String> {
        let id = playlist_id.trim();
        if id.is_empty() {
            return Err("歌单 ID 不能为空".into());
        }
        let (ne_session, kg_session, device_id, kg_mid) = {
            let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            (
                g.netease.clone(),
                g.kugou.clone(),
                g.device_id.clone(),
                g.kugou_mid.clone(),
            )
        };
        match source.trim().to_lowercase().as_str() {
            "netease" | "wy" | "163" => {
                self.netease_playlist_detail(id, ne_session.as_ref(), &device_id)
            }
            "kugou" | "kg" => self.kugou_playlist_detail(id, kg_session.as_ref(), &kg_mid),
            other => Err(format!("暂不支持加载该平台云端歌单: {other}")),
        }
    }

    pub fn has_netease_session(&self) -> bool {
        self.state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .netease
            .is_some()
    }

    /// Attempts to fetch an official Hi-Res / Lossless / HQ stream using the
    /// user's signed-in NetEase session. Skips 30s VIP preview clips so
    /// multi-source lossless resolvers can win cleanly when a track is gated.
    pub fn resolve_netease_stream(&self, song_id: &str) -> Option<crate::adapters::lx::LxStream> {
        let numeric_id: i64 = song_id.trim().parse().ok()?;
        let (session, device_id) = {
            let g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            (g.netease.clone()?, g.device_id.clone())
        };
        for level in ["hires", "lossless", "exhigh"] {
            let payload = json!({
                "ids": format!("[{numeric_id}]"),
                "level": level,
                "encodeType": "flac",
            });
            let Ok((v, _)) = self.netease_eapi_post(
                "/api/song/enhance/player/url/v1",
                payload,
                Some(&session),
                &device_id,
            ) else {
                continue;
            };
            let Some(item) = v.pointer("/data/0") else { continue };
            let url = item.get("url").and_then(|x| x.as_str()).unwrap_or("").trim();
            if !url.starts_with("http") {
                continue;
            }
            // Skip VIP preview clips so cross-source full Lossless/Hi-Res wins instead.
            let is_trial = item
                .get("freeTrialInfo")
                .map(|f| !f.is_null())
                .unwrap_or(false);
            if is_trial {
                continue;
            }
            let br = item.get("br").and_then(|x| x.as_i64()).unwrap_or(0);
            let kbps = if br > 10_000 { br / 1000 } else { br };
            let fmt = item
                .get("type")
                .and_then(|x| x.as_str())
                .unwrap_or("mp3")
                .trim()
                .to_lowercase();
            let actual_level = item.get("level").and_then(|x| x.as_str()).unwrap_or(level);
            let quality = if actual_level == "hires" || actual_level == "jymaster" || kbps >= 1411 {
                "Hi-Res".to_string()
            } else if actual_level == "lossless" || fmt == "flac" || kbps >= 700 {
                "FLAC 无损".to_string()
            } else if kbps >= 256 {
                "320k".to_string()
            } else {
                "128k".to_string()
            };
            return Some(crate::adapters::lx::LxStream {
                url: url.to_string(),
                quality,
                bitrate: if br > 0 { Some(br) } else { None },
                format_hint: fmt,
                source_name: "网易云账号".into(),
                preview_hint: false,
            });
        }
        None
    }

    // ────────────────────────── NetEase Cloud Music ──────────────────────────

    fn netease_eapi_post(
        &self,
        api_path: &str,
        mut fields: Value,
        session: Option<&NeteaseSession>,
        device_id: &str,
    ) -> Result<(Value, Vec<String>), String> {
        if !api_path.starts_with("/api/") {
            return Err(format!("非法网易云接口路径: {api_path}"));
        }
        let url = format!(
            "https://interface.music.163.com/eapi/{}",
            &api_path[5..]
        );
        let ts_sec = now_secs();
        let ts_ms = now_millis();
        let req_id = format!("{ts_ms}_{:04}", (ts_ms % 9000) + 1000);
        let csrf = session.map(|s| s.csrf.as_str()).unwrap_or("");

        let mut header_map_json = serde_json::Map::new();
        header_map_json.insert("os".into(), json!("pc"));
        header_map_json.insert("appver".into(), json!("3.1.17.204416"));
        header_map_json.insert(
            "osver".into(),
            json!("Microsoft-Windows-10-Professional-build-19045-64bit"),
        );
        header_map_json.insert("channel".into(), json!("netease"));
        header_map_json.insert("versioncode".into(), json!("140"));
        header_map_json.insert("mobilename".into(), json!(""));
        header_map_json.insert("resolution".into(), json!("1920x1080"));
        header_map_json.insert("deviceId".into(), json!(device_id));
        header_map_json.insert("buildver".into(), json!(ts_sec.to_string()));
        header_map_json.insert("__csrf".into(), json!(csrf));
        header_map_json.insert("requestId".into(), json!(req_id));
        if let Some(s) = session {
            header_map_json.insert("MUSIC_U".into(), json!(s.music_u));
        }

        let mut cookie_parts: Vec<String> = header_map_json
            .iter()
            .filter_map(|(k, v)| v.as_str().map(|s| format!("{k}={s}")))
            .collect();
        cookie_parts.push("__remember_me=true".into());
        let cookie_header = cookie_parts.join("; ");

        if let Some(obj) = fields.as_object_mut() {
            obj.insert("header".into(), Value::Object(header_map_json));
            obj.insert("e_r".into(), json!(false));
        }
        let payload_json = serde_json::to_string(&fields).map_err(|e| e.to_string())?;
        let digest = format!(
            "{:x}",
            md5::compute(format!("nobody{api_path}use{payload_json}md5forencrypt"))
        );
        let plain = format!("{api_path}-36cd479b6b5-{payload_json}-36cd479b6b5-{digest}");
        let encrypted = aes128_ecb_encrypt_pkcs7(plain.as_bytes(), NETEASE_EAPI_KEY);
        let params_hex = hex_upper(&encrypted);

        let resp = self
            .client
            .post(&url)
            .headers(header_map(&[
                ("Content-Type", "application/x-www-form-urlencoded"),
                ("Referer", "https://music.163.com/"),
                (
                    "User-Agent",
                    "NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)",
                ),
                ("Cookie", &cookie_header),
            ]))
            .body(format!("params={params_hex}"))
            .send()
            .map_err(|e| format!("网易云请求失败: {e}"))?;

        let status = resp.status();
        let set_cookies: Vec<String> = resp
            .headers()
            .get_all(reqwest::header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok().map(String::from))
            .collect();
        let text = resp.text().map_err(|e| format!("读取网易云响应失败: {e}"))?;
        if !status.is_success() {
            return Err(format!("网易云 HTTP {}", status.as_u16()));
        }
        let val: Value = serde_json::from_str(&text)
            .map_err(|e| format!("解析网易云 JSON 失败: {e}"))?;
        Ok((val, set_cookies))
    }

    fn netease_qr_create(&self) -> Result<QrLoginStart, String> {
        let device_id = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .device_id
            .clone();
        let (val, _) =
            self.netease_eapi_post("/api/login/qrcode/unikey", json!({"type": 1}), None, &device_id)?;
        let code = val.get("code").and_then(Value::as_i64).unwrap_or(-1);
        let unikey = val
            .get("unikey")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        if code != 200 || unikey.is_empty() {
            return Err(format!("获取网易云二维码失败 (code={code})"));
        }
        Ok(QrLoginStart {
            platform: "netease".into(),
            qr_url: format!("https://music.163.com/login?codekey={unikey}"),
            key: unikey,
            qr_image_url: None,
        })
    }

    fn netease_qr_poll(&self, key: &str) -> Result<QrLoginPoll, String> {
        let device_id = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .device_id
            .clone();
        let (val, set_cookies) = self.netease_eapi_post(
            "/api/login/qrcode/client/login",
            json!({"key": key.trim(), "type": 1}),
            None,
            &device_id,
        )?;
        let code = val.get("code").and_then(Value::as_i64).unwrap_or(-1);
        let msg = val
            .get("message")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let nickname = val
            .get("nickname")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(String::from);
        let avatar_url = val
            .get("avatarUrl")
            .and_then(Value::as_str)
            .map(normalize_url)
            .filter(|s| !s.is_empty());

        match code {
            800 => Ok(QrLoginPoll {
                platform: "netease".into(),
                status: "expired".into(),
                message: if msg.is_empty() { "二维码已过期，请刷新".into() } else { msg },
                nickname,
                avatar_url,
                profile: None,
            }),
            801 => Ok(QrLoginPoll {
                platform: "netease".into(),
                status: "waiting".into(),
                message: "请使用网易云音乐 App 扫码登录".into(),
                nickname,
                avatar_url,
                profile: None,
            }),
            802 => Ok(QrLoginPoll {
                platform: "netease".into(),
                status: "scanned".into(),
                message: "已扫码，请在手机端确认登录".into(),
                nickname,
                avatar_url,
                profile: None,
            }),
            803 => {
                let raw_cookie = set_cookies.join("; ");
                let music_u = extract_cookie_value(&raw_cookie, "MUSIC_U")
                    .ok_or_else(|| "登录成功但未收到 MUSIC_U 凭据".to_string())?;
                let csrf = extract_cookie_value(&raw_cookie, "__csrf").unwrap_or_default();
                let profile = self.netease_fetch_profile(&music_u, &csrf, &device_id)?;
                {
                    let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                    g.netease = Some(NeteaseSession {
                        music_u,
                        csrf,
                        device_id,
                        profile: profile.clone(),
                    });
                    Self::save(&self.data_dir, &g);
                }
                Ok(QrLoginPoll {
                    platform: "netease".into(),
                    status: "authorized".into(),
                    message: format!("已登录 {}", profile.nickname),
                    nickname: Some(profile.nickname.clone()),
                    avatar_url: Some(profile.avatar_url.clone()),
                    profile: Some(profile),
                })
            }
            _ => Err(format!("网易云扫码检测异常 (code={code}): {msg}")),
        }
    }

    fn netease_login_cookie(&self, raw: &str) -> Result<AccountProfile, String> {
        let trimmed = raw.trim();
        let music_u = extract_cookie_value(trimmed, "MUSIC_U").unwrap_or_else(|| {
            // Allow pasting raw MUSIC_U token directly if there is no '=' separator.
            if !trimmed.contains('=') && trimmed.len() >= 32 {
                trimmed.to_string()
            } else {
                String::new()
            }
        });
        if music_u.is_empty() {
            return Err("未识别到有效的 MUSIC_U 凭据，请粘贴包含 MUSIC_U= 的 Cookie".into());
        }
        let csrf = extract_cookie_value(trimmed, "__csrf").unwrap_or_default();
        let device_id = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .device_id
            .clone();
        let profile = self.netease_fetch_profile(&music_u, &csrf, &device_id)?;
        {
            let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            g.netease = Some(NeteaseSession {
                music_u,
                csrf,
                device_id,
                profile: profile.clone(),
            });
            Self::save(&self.data_dir, &g);
        }
        Ok(profile)
    }

    fn netease_fetch_profile(
        &self,
        music_u: &str,
        csrf: &str,
        device_id: &str,
    ) -> Result<AccountProfile, String> {
        let temp_session = NeteaseSession {
            music_u: music_u.to_string(),
            csrf: csrf.to_string(),
            device_id: device_id.to_string(),
            profile: AccountProfile {
                platform: "netease".into(),
                user_id: String::new(),
                nickname: String::new(),
                avatar_url: String::new(),
                signature: String::new(),
                vip_label: String::new(),
                level: 0,
                playlist_count: 0,
            },
        };
        let (val, _) = self.netease_eapi_post(
            "/api/w/nuser/account/get",
            json!({}),
            Some(&temp_session),
            device_id,
        )?;
        let code = val.get("code").and_then(Value::as_i64).unwrap_or(-1);
        if code != 200 {
            return Err(format!("网易云账号验证失败 (code={code})"));
        }
        let prof = val
            .get("profile")
            .and_then(Value::as_object)
            .ok_or_else(|| "网易云登录状态已失效，请重新登录".to_string())?;
        let uid = prof
            .get("userId")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        if uid <= 0 {
            return Err("网易云登录状态无效，请重新登录".into());
        }
        let nickname = prof
            .get("nickname")
            .and_then(Value::as_str)
            .unwrap_or("网易云用户")
            .trim()
            .to_string();
        let avatar_url = prof
            .get("avatarUrl")
            .and_then(Value::as_str)
            .map(normalize_url)
            .unwrap_or_default();
        let signature = prof
            .get("signature")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        let vip_type = prof
            .get("vipType")
            .and_then(Value::as_i64)
            .or_else(|| val.pointer("/account/vipType").and_then(Value::as_i64))
            .unwrap_or(0);
        let vip_label = if vip_type >= 11 {
            "黑胶 VIP".into()
        } else if vip_type > 0 {
            "VIP".into()
        } else {
            String::new()
        };

        // Best-effort detail lookup for level and playlist count.
        let mut level = 0;
        let mut playlist_count = 0;
        if let Ok((detail, _)) = self.netease_eapi_post(
            &format!("/api/v1/user/detail/{uid}"),
            json!({}),
            Some(&temp_session),
            device_id,
        ) {
            level = detail.get("level").and_then(Value::as_i64).unwrap_or(0) as i32;
            playlist_count = detail
                .pointer("/profile/playlistCount")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize;
        }

        Ok(AccountProfile {
            platform: "netease".into(),
            user_id: uid.to_string(),
            nickname,
            avatar_url,
            signature,
            vip_label,
            level,
            playlist_count,
        })
    }

    fn netease_user_playlists(
        &self,
        session: &NeteaseSession,
    ) -> Result<Vec<RemotePlaylistSummary>, String> {
        let uid: i64 = session.profile.user_id.parse().unwrap_or(0);
        if uid <= 0 {
            return Ok(Vec::new());
        }
        let limit: usize = 100;
        let mut offset: usize = 0;
        let mut seen_ids: HashSet<i64> = HashSet::new();
        let mut out = Vec::new();
        for _ in 0..20 {
            let (val, _) = self.netease_eapi_post(
                "/api/user/playlist",
                json!({"uid": uid, "limit": limit, "offset": offset}),
                Some(session),
                &session.device_id,
            )?;
            let list = val
                .get("playlist")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            if list.is_empty() {
                break;
            }
            let page_len = list.len();
            let more = val.get("more").and_then(Value::as_bool).unwrap_or(false);
            for (idx, item) in list.into_iter().enumerate() {
                let id = item.get("id").and_then(Value::as_i64).unwrap_or(0);
                let name = item
                    .get("name")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                if id <= 0 || name.is_empty() || !seen_ids.insert(id) {
                    continue;
                }
                let creator_id = item
                    .pointer("/creator/userId")
                    .and_then(Value::as_i64)
                    .unwrap_or(0);
                let creator = item
                    .pointer("/creator/nickname")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let cover_url = item
                    .get("coverImgUrl")
                    .and_then(Value::as_str)
                    .map(normalize_url)
                    .unwrap_or_default();
                let track_count = item
                    .get("trackCount")
                    .and_then(Value::as_u64)
                    .unwrap_or(0) as usize;
                let description = item
                    .get("description")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let special_type = item.get("specialType").and_then(Value::as_i64).unwrap_or(0);
                let is_user_owned = creator_id == uid;
                let is_favorites = is_user_owned && (special_type == 5 || (offset == 0 && idx == 0));
                out.push(RemotePlaylistSummary {
                    id: id.to_string(),
                    source: "netease".into(),
                    name,
                    creator,
                    cover_url,
                    track_count,
                    description,
                    is_user_owned,
                    is_favorites,
                });
            }
            if !more || page_len < limit {
                break;
            }
            offset += page_len;
        }
        Ok(out)
    }

    fn netease_daily_songs(&self, session: &NeteaseSession) -> Result<Vec<Track>, String> {
        let (val, _) = self.netease_eapi_post(
            "/api/v3/discovery/recommend/songs",
            json!({}),
            Some(session),
            &session.device_id,
        )?;
        let items = val
            .pointer("/data/dailySongs")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        Ok(items.iter().filter_map(parse_netease_song).collect())
    }

    fn netease_personal_fm(&self, session: &NeteaseSession) -> Result<Vec<Track>, String> {
        let mut tracks = Vec::new();
        for _ in 0..3 {
            let (val, _) = self.netease_eapi_post(
                "/api/v1/radio/get",
                json!({}),
                Some(session),
                &session.device_id,
            )?;
            if let Some(arr) = val.get("data").and_then(Value::as_array) {
                for item in arr {
                    if let Some(t) = parse_netease_song(item) {
                        tracks.push(t);
                    }
                }
            }
            if tracks.len() >= 12 {
                break;
            }
        }
        Ok(tracks)
    }

    fn netease_recommended_playlists(
        &self,
        session: Option<&NeteaseSession>,
        device_id: &str,
    ) -> Result<Vec<RemotePlaylistSummary>, String> {
        let path = if session.is_some() {
            "/api/v1/discovery/recommend/resource"
        } else {
            "/api/personalized/playlist"
        };
        let (val, _) = self.netease_eapi_post(
            path,
            json!({"limit": 24, "total": true, "n": 1000}),
            session,
            device_id,
        )?;
        let list = val
            .get("recommend")
            .or_else(|| val.get("result"))
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let mut out = Vec::new();
        for item in list {
            let id = item.get("id").and_then(Value::as_i64).unwrap_or(0);
            let name = item
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string();
            if id <= 0 || name.is_empty() {
                continue;
            }
            let cover_url = item
                .get("picUrl")
                .or_else(|| item.get("coverImgUrl"))
                .and_then(Value::as_str)
                .map(normalize_url)
                .unwrap_or_default();
            let creator = item
                .pointer("/creator/nickname")
                .and_then(Value::as_str)
                .unwrap_or("网易云推荐")
                .trim()
                .to_string();
            let track_count = item
                .get("trackCount")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize;
            let description = item
                .get("copywriter")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string();
            out.push(RemotePlaylistSummary {
                id: id.to_string(),
                source: "netease".into(),
                name,
                creator,
                cover_url,
                track_count,
                description,
                is_user_owned: false,
                is_favorites: false,
            });
        }
        Ok(out)
    }

    fn netease_public_new_songs(
        &self,
        session: Option<&NeteaseSession>,
        device_id: &str,
    ) -> Result<Vec<Track>, String> {
        let (val, _) = self.netease_eapi_post(
            "/api/personalized/newsong",
            json!({"type": "recommend", "limit": 24}),
            session,
            device_id,
        )?;
        let list = val
            .get("result")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let mut tracks = Vec::new();
        for item in list {
            let song_val = item.get("song").unwrap_or(&item);
            if let Some(mut t) = parse_netease_song(song_val) {
                if t.cover_url.is_empty() {
                    t.cover_url = item
                        .get("picUrl")
                        .and_then(Value::as_str)
                        .map(normalize_url)
                        .unwrap_or_default();
                }
                tracks.push(t);
            }
        }
        Ok(tracks)
    }

    fn netease_playlist_detail(
        &self,
        id: &str,
        session: Option<&NeteaseSession>,
        device_id: &str,
    ) -> Result<RemotePlaylistDetail, String> {
        let pid: i64 = id
            .trim()
            .parse()
            .map_err(|_| format!("无效的网易云歌单 ID: {id}"))?;
        let (val, _) = self.netease_eapi_post(
            "/api/v6/playlist/detail",
            json!({"id": pid, "n": 1000, "s": 0}),
            session,
            device_id,
        )?;
        let pl = val
            .get("playlist")
            .ok_or_else(|| "未找到该网易云歌单".to_string())?;
        let summary = RemotePlaylistSummary {
            id: pid.to_string(),
            source: "netease".into(),
            name: pl
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("网易云歌单")
                .trim()
                .to_string(),
            creator: pl
                .pointer("/creator/nickname")
                .and_then(Value::as_str)
                .unwrap_or("网易云音乐")
                .trim()
                .to_string(),
            cover_url: pl
                .get("coverImgUrl")
                .and_then(Value::as_str)
                .map(normalize_url)
                .unwrap_or_default(),
            track_count: pl
                .get("trackCount")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize,
            description: pl
                .get("description")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string(),
            is_user_owned: false,
            is_favorites: false,
        };

        let mut track_map: std::collections::HashMap<String, Track> =
            std::collections::HashMap::new();
        if let Some(arr) = pl.get("tracks").and_then(Value::as_array) {
            for item in arr {
                if let Some(t) = parse_netease_song(item) {
                    track_map.insert(t.id.clone(), t);
                }
            }
        }
        let mut seen_track_ids: HashSet<i64> = HashSet::new();
        let ordered_ids: Vec<i64> = pl
            .get("trackIds")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|x| x.get("id").and_then(Value::as_i64))
                    .filter(|tid| *tid > 0 && seen_track_ids.insert(*tid))
                    .take(MAX_REMOTE_PLAYLIST_TRACKS)
                    .collect()
            })
            .unwrap_or_default();

        let missing: Vec<i64> = ordered_ids
            .iter()
            .copied()
            .filter(|tid| !track_map.contains_key(&tid.to_string()))
            .collect();
        for chunk in missing.chunks(300) {
            let c_arr: Vec<Value> = chunk.iter().map(|tid| json!({"id": tid})).collect();
            let c_str = serde_json::to_string(&c_arr).unwrap_or_else(|_| "[]".into());
            for attempt in 0..2 {
                if attempt > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(300));
                }
                if let Ok((detail, _)) = self.netease_eapi_post(
                    "/api/v3/song/detail",
                    json!({"c": c_str}),
                    session,
                    device_id,
                ) {
                    if let Some(songs) = detail.get("songs").and_then(Value::as_array) {
                        if !songs.is_empty() {
                            for item in songs {
                                if let Some(t) = parse_netease_song(item) {
                                    track_map.insert(t.id.clone(), t);
                                }
                            }
                            break;
                        }
                    }
                }
            }
        }

        let mut tracks: Vec<Track> = if !ordered_ids.is_empty() {
            ordered_ids
                .iter()
                .filter_map(|tid| track_map.get(&tid.to_string()).cloned())
                .collect()
        } else {
            track_map.into_values().collect()
        };
        if tracks.is_empty() {
            // Fallback to existing public web parser if EAPI returned empty tracks.
            if let Ok(parsed) = self
                .music_playlists
                .fetch(&format!("https://music.163.com/#/playlist?id={pid}"))
            {
                tracks = external_songs_to_tracks("netease", parsed.songs);
            }
        }
        Ok(RemotePlaylistDetail {
            playlist: summary,
            tracks,
        })
    }

    // ────────────────────────── Kugou Music ──────────────────────────

    fn kugou_request(
        &self,
        base_url: &str,
        path: &str,
        method: &str,
        extra_params: &[(&str, String)],
        body_json: Option<&Value>,
        extra_headers: &[(&str, &str)],
        encrypt_web: bool,
        session: Option<&KugouSession>,
        fallback_mid: &str,
    ) -> Result<Value, String> {
        let ts = now_secs().to_string();
        let mid = session
            .map(|s| s.mid.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(fallback_mid);
        let dfid = session
            .map(|s| s.dfid.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("-");

        let mut params: BTreeMap<String, String> = BTreeMap::new();
        params.insert("dfid".into(), dfid.into());
        params.insert("mid".into(), mid.into());
        params.insert("uuid".into(), "-".into());
        params.insert("appid".into(), KUGOU_APPID.into());
        params.insert("clientver".into(), KUGOU_CLIENTVER.into());
        params.insert("clienttime".into(), ts.clone());
        if let Some(s) = session {
            if !s.token.is_empty() {
                params.insert("token".into(), s.token.clone());
            }
            if !s.userid.is_empty() && s.userid != "0" {
                params.insert("userid".into(), s.userid.clone());
            }
        }
        for (k, v) in extra_params {
            params.insert((*k).to_string(), v.clone());
        }

        let body_str = match body_json {
            Some(v) => serde_json::to_string(v).map_err(|e| e.to_string())?,
            None => String::new(),
        };

        let salt = if encrypt_web {
            KUGOU_WEB_SALT
        } else {
            KUGOU_ANDROID_SALT
        };
        let joined: String = params.iter().map(|(k, v)| format!("{k}={v}")).collect();
        let sig = format!("{:x}", md5::compute(format!("{salt}{joined}{body_str}{salt}")));
        params.insert("signature".into(), sig);

        let mut url = url::Url::parse(&format!("{base_url}{path}"))
            .map_err(|e| format!("构造酷狗 URL 失败: {e}"))?;
        {
            let mut q = url.query_pairs_mut();
            for (k, v) in &params {
                q.append_pair(k, v);
            }
        }

        let mut req = if method.eq_ignore_ascii_case("POST") {
            self.client.post(url)
        } else {
            self.client.get(url)
        };
        let ua = if encrypt_web {
            UA_WEB
        } else {
            "Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi"
        };
        req = req.headers(header_map(&[
            ("User-Agent", ua),
            ("dfid", dfid),
            ("mid", mid),
            ("clienttime", &ts),
            ("kg-rc", "1"),
            ("kg-thash", "5d816a0"),
            ("kg-rec", "1"),
            ("kg-rf", "B9EDA08A64250DEFFBCADDEE00F8F25F"),
        ]));
        for (k, v) in extra_headers {
            req = req.header(*k, *v);
        }
        if !body_str.is_empty() {
            req = req
                .header("Content-Type", "application/json")
                .body(body_str);
        }

        let resp = req.send().map_err(|e| format!("酷狗请求失败: {e}"))?;
        let status = resp.status();
        let text = resp.text().map_err(|e| format!("读取酷狗响应失败: {e}"))?;
        if !status.is_success() {
            return Err(format!("酷狗 HTTP {}", status.as_u16()));
        }
        serde_json::from_str(&text).map_err(|e| format!("解析酷狗 JSON 失败: {e}"))
    }

    fn kugou_qr_create(&self) -> Result<QrLoginStart, String> {
        let mid = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .kugou_mid
            .clone();
        let val = self.kugou_request(
            "https://login-user.kugou.com",
            "/v2/qrcode",
            "GET",
            &[
                ("appid", "1001".into()),
                ("type", "1".into()),
                ("plat", "4".into()),
                (
                    "qrcode_txt",
                    format!("https://h5.kugou.com/apps/loginQRCode/html/index.html?appid={KUGOU_APPID}&"),
                ),
                ("srcappid", KUGOU_SRCAPPID.into()),
            ],
            None,
            &[],
            true,
            None,
            &mid,
        )?;
        let data = val
            .get("data")
            .ok_or_else(|| format!("获取酷狗二维码失败: {}", val))?;
        let key = data
            .get("qrcode")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        if key.is_empty() {
            return Err("酷狗未返回二维码 key".into());
        }
        let qr_img = data
            .get("qrcode_img")
            .and_then(Value::as_str)
            .map(normalize_url)
            .filter(|s| !s.is_empty());
        Ok(QrLoginStart {
            platform: "kugou".into(),
            qr_url: format!(
                "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid={KUGOU_APPID}&qrcode={key}"
            ),
            key,
            qr_image_url: qr_img,
        })
    }

    fn kugou_qr_poll(&self, key: &str) -> Result<QrLoginPoll, String> {
        let mid = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .kugou_mid
            .clone();
        let val = self.kugou_request(
            "https://login-user.kugou.com",
            "/v2/get_userinfo_qrcode",
            "GET",
            &[
                ("plat", "4".into()),
                ("appid", KUGOU_APPID.into()),
                ("srcappid", KUGOU_SRCAPPID.into()),
                ("qrcode", key.trim().to_string()),
            ],
            None,
            &[],
            true,
            None,
            &mid,
        )?;
        let data = val.get("data").unwrap_or(&val);
        let status = data
            .get("status")
            .and_then(Value::as_i64)
            .unwrap_or(-1);
        let nickname = data
            .get("nickname")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(String::from);
        let avatar_url = data
            .get("pic")
            .and_then(Value::as_str)
            .map(normalize_url)
            .filter(|s| !s.is_empty());

        match status {
            0 => Ok(QrLoginPoll {
                platform: "kugou".into(),
                status: "expired".into(),
                message: "二维码已过期，请刷新".into(),
                nickname,
                avatar_url,
                profile: None,
            }),
            1 => Ok(QrLoginPoll {
                platform: "kugou".into(),
                status: "waiting".into(),
                message: "请使用酷狗音乐 App 扫码登录".into(),
                nickname,
                avatar_url,
                profile: None,
            }),
            2 => Ok(QrLoginPoll {
                platform: "kugou".into(),
                status: "scanned".into(),
                message: "已扫码，请在手机端确认登录".into(),
                nickname,
                avatar_url,
                profile: None,
            }),
            4 => {
                let token = data
                    .get("token")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let userid = value_to_id_string(data.get("userid"));
                if token.is_empty() || userid.is_empty() {
                    return Err("酷狗扫码成功但未返回有效 token / userid".into());
                }
                let mut profile = AccountProfile {
                    platform: "kugou".into(),
                    user_id: userid.clone(),
                    nickname: nickname.clone().unwrap_or_else(|| format!("酷狗用户 {userid}")),
                    avatar_url: avatar_url.clone().unwrap_or_default(),
                    signature: String::new(),
                    vip_label: String::new(),
                    level: 0,
                    playlist_count: 0,
                };
                let sess = KugouSession {
                    token,
                    userid,
                    mid,
                    dfid: "-".into(),
                    profile: profile.clone(),
                };
                if let Ok(pls) = self.kugou_user_playlists(&sess) {
                    profile.playlist_count = pls.len();
                }
                {
                    let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
                    g.kugou = Some(KugouSession {
                        profile: profile.clone(),
                        ..sess
                    });
                    Self::save(&self.data_dir, &g);
                }
                Ok(QrLoginPoll {
                    platform: "kugou".into(),
                    status: "authorized".into(),
                    message: format!("已登录 {}", profile.nickname),
                    nickname: Some(profile.nickname.clone()),
                    avatar_url: Some(profile.avatar_url.clone()),
                    profile: Some(profile),
                })
            }
            _ => Err(format!("酷狗扫码检测异常 (status={status})")),
        }
    }

    fn kugou_login_cookie(&self, raw: &str) -> Result<AccountProfile, String> {
        let trimmed = raw.trim();
        let (userid, token) = if let (Some(u), Some(t)) = (
            extract_cookie_value(trimmed, "userid"),
            extract_cookie_value(trimmed, "token"),
        ) {
            (u, t)
        } else if let Some((u, t)) = trimmed.split_once(':') {
            (u.trim().to_string(), t.trim().to_string())
        } else {
            return Err("请粘贴包含 userid=...; token=... 的凭据，或使用 userid:token 格式".into());
        };
        if userid.is_empty() || token.is_empty() {
            return Err("酷狗登录需要同时提供 userid 与 token".into());
        }
        let mid = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .kugou_mid
            .clone();
        let mut profile = AccountProfile {
            platform: "kugou".into(),
            user_id: userid.clone(),
            nickname: format!("酷狗用户 {userid}"),
            avatar_url: String::new(),
            signature: String::new(),
            vip_label: String::new(),
            level: 0,
            playlist_count: 0,
        };
        let sess = KugouSession {
            token,
            userid,
            mid,
            dfid: "-".into(),
            profile: profile.clone(),
        };
        let pls = self.kugou_user_playlists(&sess)?;
        profile.playlist_count = pls.len();
        if let Some(owner) = pls.iter().find(|p| p.is_user_owned && !p.creator.is_empty()) {
            profile.nickname = owner.creator.clone();
        }
        {
            let mut g = self.state.lock().unwrap_or_else(|e| e.into_inner());
            g.kugou = Some(KugouSession {
                profile: profile.clone(),
                ..sess
            });
            Self::save(&self.data_dir, &g);
        }
        Ok(profile)
    }

    fn kugou_user_playlists(
        &self,
        session: &KugouSession,
    ) -> Result<Vec<RemotePlaylistSummary>, String> {
        let uid_num: i64 = session.userid.parse().unwrap_or(0);
        let pagesize: usize = 100;
        let mut seen_ids: HashSet<String> = HashSet::new();
        let mut raw_seen: usize = 0;
        let mut expected_total: usize = 0;
        let mut out = Vec::new();
        for page in 1..=20 {
            let body = json!({
                "userid": session.userid,
                "token": session.token,
                "total_ver": 0,
                "type": 2,
                "page": page,
                "pagesize": pagesize,
            });
            let val = self.kugou_request(
                "https://gateway.kugou.com",
                "/v7/get_all_list",
                "POST",
                &[
                    ("plat", "1".into()),
                    ("userid", uid_num.to_string()),
                    ("token", session.token.clone()),
                ],
                Some(&body),
                &[("x-router", "cloudlist.service.kugou.com")],
                false,
                Some(session),
                &session.mid,
            )?;
            let status = val.get("status").and_then(Value::as_i64).unwrap_or(0);
            let err_code = val.get("error_code").and_then(Value::as_i64).unwrap_or(0);
            if status == 0 && err_code != 0 {
                if page == 1 {
                    return Err(format!("获取酷狗歌单失败 (error_code={err_code})"));
                }
                break;
            }
            let list_count = val
                .pointer("/data/list_count")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize;
            let collect_count = val
                .pointer("/data/collect_count")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize;
            if list_count + collect_count > expected_total {
                expected_total = list_count + collect_count;
            }
            let items = val
                .pointer("/data/info")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            if items.is_empty() {
                break;
            }
            let page_len = items.len();
            raw_seen += page_len;
            for item in items {
                if item.get("is_del").and_then(Value::as_i64) == Some(1) {
                    continue;
                }
                let name = item
                    .get("name")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let gcid = item
                    .get("global_collection_id")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let id = if !gcid.is_empty() {
                    gcid
                } else {
                    let sp = value_to_id_string(item.get("specialid"));
                    if sp == "0" { String::new() } else { sp }
                };
                if name.is_empty() || id.is_empty() || !seen_ids.insert(id.clone()) {
                    continue;
                }
                let cover_url = item
                    .get("pic")
                    .and_then(Value::as_str)
                    .map(|s| normalize_url(&s.replace("{size}", "400")))
                    .unwrap_or_default();
                let count = item.get("count").and_then(Value::as_u64).unwrap_or(0) as usize;
                let creator = item
                    .get("list_create_username")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let create_uid = value_to_id_string(item.get("list_create_userid"));
                let is_user_owned = create_uid == session.userid
                    || item.get("source").and_then(Value::as_i64) == Some(1);
                let is_favorites =
                    name.contains("我喜欢") || item.get("listid").and_then(Value::as_i64) == Some(2);
                out.push(RemotePlaylistSummary {
                    id,
                    source: "kugou".into(),
                    name,
                    creator: if creator.is_empty() {
                        session.profile.nickname.clone()
                    } else {
                        creator
                    },
                    cover_url,
                    track_count: count,
                    description: item
                        .get("intro")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .trim()
                        .to_string(),
                    is_user_owned,
                    is_favorites,
                });
            }
            if page_len < pagesize || (expected_total > 0 && raw_seen >= expected_total) {
                break;
            }
        }
        Ok(out)
    }

    fn kugou_daily_songs(&self, session: &KugouSession) -> Result<Vec<Track>, String> {
        let val = self.kugou_request(
            "https://gateway.kugou.com",
            "/everyday_song_recommend",
            "POST",
            &[("platform", "ios".into())],
            Some(&json!({})),
            &[("x-router", "everydayrec.service.kugou.com")],
            false,
            Some(session),
            &session.mid,
        )?;
        let list = val
            .pointer("/data/song_list")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        Ok(list.iter().filter_map(parse_kugou_song).collect())
    }

    fn kugou_recommended_playlists(
        &self,
        session: Option<&KugouSession>,
        fallback_mid: &str,
    ) -> Result<Vec<RemotePlaylistSummary>, String> {
        let ts = now_secs().to_string();
        let mid = session
            .map(|s| s.mid.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(fallback_mid);
        let userid = session
            .map(|s| s.userid.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("0");
        let key = format!(
            "{:x}",
            md5::compute(format!("{KUGOU_APPID}{KUGOU_ANDROID_SALT}{KUGOU_CLIENTVER}{ts}"))
        );
        let body = json!({
            "appid": KUGOU_APPID.parse::<i64>().unwrap_or(1005),
            "mid": mid,
            "clientver": KUGOU_CLIENTVER.parse::<i64>().unwrap_or(20489),
            "platform": "android",
            "clienttime": ts,
            "userid": userid,
            "module_id": 1,
            "page": 1,
            "pagesize": 18,
            "key": key,
            "special_recommend": {
                "withtag": 1,
                "withsong": 1,
                "sort": 1,
                "ugc": 1,
                "is_selected": 0,
                "withrecommend": 1,
                "area_code": 1,
                "categoryid": 0
            },
            "req_multi": 1,
            "retrun_min": 5,
            "return_special_falg": 1
        });
        let val = self.kugou_request(
            "https://gateway.kugou.com",
            "/v2/special_recommend",
            "POST",
            &[],
            Some(&body),
            &[("x-router", "specialrec.service.kugou.com")],
            false,
            session,
            fallback_mid,
        )?;
        let list = val
            .pointer("/data/special_list")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let mut out = Vec::new();
        for item in list {
            let name = item
                .get("specialname")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string();
            let id = item
                .get("global_collection_id")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(String::from)
                .unwrap_or_else(|| value_to_id_string(item.get("specialid")));
            if name.is_empty() || id.is_empty() {
                continue;
            }
            let cover_url = item
                .get("imgurl")
                .or_else(|| item.get("flexible_cover"))
                .and_then(Value::as_str)
                .map(|s| normalize_url(&s.replace("{size}", "400")))
                .unwrap_or_default();
            let count = item
                .get("songcount")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize;
            let creator = item
                .get("username")
                .and_then(Value::as_str)
                .unwrap_or("酷狗推荐")
                .trim()
                .to_string();
            out.push(RemotePlaylistSummary {
                id,
                source: "kugou".into(),
                name,
                creator,
                cover_url,
                track_count: count,
                description: item
                    .get("intro")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string(),
                is_user_owned: false,
                is_favorites: false,
            });
        }
        Ok(out)
    }

    fn kugou_playlist_detail(
        &self,
        id: &str,
        session: Option<&KugouSession>,
        fallback_mid: &str,
    ) -> Result<RemotePlaylistDetail, String> {
        let mut tracks = Vec::new();
        let mut summary = RemotePlaylistSummary {
            id: id.to_string(),
            source: "kugou".into(),
            name: "酷狗歌单".into(),
            creator: "酷狗音乐".into(),
            cover_url: String::new(),
            track_count: 0,
            description: String::new(),
            is_user_owned: false,
            is_favorites: false,
        };

        // If `id` looks like a Kugou `global_collection_id` (`collection_...`), paginate pubsongs completely.
        if id.starts_with("collection_") {
            let mut seen_tracks: HashSet<String> = HashSet::new();
            let mut begin_idx: usize = 0;
            let mut api_total: usize = 0;
            for page_idx in 0..20 {
                if tracks.len() >= MAX_REMOTE_PLAYLIST_TRACKS {
                    break;
                }
                let mut fetched: Option<(usize, Value)> = None;
                for (attempt, ps) in [300usize, 100usize].into_iter().enumerate() {
                    if attempt > 0 {
                        std::thread::sleep(std::time::Duration::from_millis(300));
                    }
                    if let Ok(val) = self.kugou_request(
                        "https://gateway.kugou.com",
                        "/pubsongs/v2/get_other_list_file_nofilt",
                        "GET",
                        &[
                            ("area_code", "1".into()),
                            ("begin_idx", begin_idx.to_string()),
                            ("plat", "1".into()),
                            ("type", "1".into()),
                            ("mode", "1".into()),
                            ("personal_switch", "1".into()),
                            ("pagesize", ps.to_string()),
                            ("global_collection_id", id.to_string()),
                        ],
                        None,
                        &[],
                        false,
                        session,
                        fallback_mid,
                    ) {
                        fetched = Some((ps, val));
                        break;
                    }
                }
                let Some((active_ps, val)) = fetched else {
                    break;
                };
                if page_idx == 0 {
                    if let Some(info) = val.pointer("/data/list_info") {
                        if summary.name == "酷狗歌单" || summary.name.is_empty() {
                            let n = info
                                .get("name")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .trim();
                            if !n.is_empty() {
                                summary.name = n.to_string();
                            }
                        }
                        if summary.creator == "酷狗音乐" || summary.creator.is_empty() {
                            let c = info
                                .get("list_create_username")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .trim();
                            if !c.is_empty() {
                                summary.creator = c.to_string();
                            }
                        }
                        if summary.cover_url.is_empty() {
                            if let Some(pic) = info.get("pic").and_then(Value::as_str) {
                                let normalized = normalize_url(&pic.replace("{size}", "400"));
                                if !normalized.is_empty() {
                                    summary.cover_url = normalized;
                                }
                            }
                        }
                    }
                }
                let count = val
                    .pointer("/data/count")
                    .and_then(Value::as_u64)
                    .unwrap_or(0) as usize;
                if count > api_total {
                    api_total = count;
                }
                let arr = match val.pointer("/data/songs").and_then(Value::as_array) {
                    Some(a) if !a.is_empty() => a,
                    _ => break,
                };
                // Advance by RAW song array length (including shielded stubs) so offsets never overlap.
                let raw_len = arr.len();
                for item in arr {
                    if tracks.len() >= MAX_REMOTE_PLAYLIST_TRACKS {
                        break;
                    }
                    if let Some(t) = parse_kugou_song(item) {
                        if seen_tracks.insert(t.id.clone()) {
                            tracks.push(t);
                        }
                    }
                }
                begin_idx += raw_len;
                if (api_total > 0 && begin_idx >= api_total) || (api_total == 0 && raw_len < active_ps) {
                    break;
                }
            }
        }

        // Fallback to existing MusicPlaylists parser (handles both specialid & gcid URLs!).
        if tracks.is_empty() {
            let url = if id.starts_with("collection_") {
                format!("https://www.kugou.com/yy/special/single/0.html?global_collection_id={id}")
            } else {
                format!("https://www.kugou.com/yy/special/single/{id}.html")
            };
            if let Ok(parsed) = self.music_playlists.fetch(&url) {
                if !parsed.name.is_empty() {
                    summary.name = parsed.name;
                }
                if summary.cover_url.is_empty() && !parsed.cover_url.is_empty() {
                    summary.cover_url = parsed.cover_url;
                }
                tracks = external_songs_to_tracks("kugou", parsed.songs);
            }
        }

        if let Some(first) = tracks.first() {
            if summary.cover_url.is_empty() {
                summary.cover_url = first.cover_url.clone();
            }
        }
        summary.track_count = tracks.len();
        if tracks.is_empty() {
            return Err("该酷狗歌单暂无可读取歌曲，请确认歌单公开或登录状态有效".into());
        }
        Ok(RemotePlaylistDetail {
            playlist: summary,
            tracks,
        })
    }
}

// ────────────────────────── Song Parsers ──────────────────────────

fn parse_netease_song(v: &Value) -> Option<Track> {
    let id = v.get("id").and_then(Value::as_i64)?;
    if id <= 0 {
        return None;
    }
    let title = v
        .get("name")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    if title.is_empty() {
        return None;
    }
    let artists_arr = v
        .get("ar")
        .or_else(|| v.get("artists"))
        .and_then(Value::as_array);
    let artist = artists_arr
        .map(|arr| {
            arr.iter()
                .filter_map(|a| a.get("name").and_then(Value::as_str))
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default();
    let album_obj = v.get("al").or_else(|| v.get("album"));
    let album = album_obj
        .and_then(|a| a.get("name").and_then(Value::as_str))
        .unwrap_or("")
        .trim()
        .to_string();
    let cover_url = album_obj
        .and_then(|a| a.get("picUrl").and_then(Value::as_str))
        .map(normalize_url)
        .unwrap_or_default();
    let duration_ms = v
        .get("dt")
        .or_else(|| v.get("duration"))
        .and_then(Value::as_i64)
        .unwrap_or(0);

    Some(Track {
        id: id.to_string(),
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

fn parse_kugou_song(v: &Value) -> Option<Track> {
    let hash = v
        .get("hash")
        .or_else(|| v.get("Hash"))
        .or_else(|| v.pointer("/relate_goods/0/hash"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    let raw_name = v
        .get("songname")
        .or_else(|| v.get("name"))
        .or_else(|| v.get("filename"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    if raw_name.is_empty() && hash.is_empty() {
        return None;
    }

    let mut artist = v
        .get("author_name")
        .or_else(|| v.get("singername"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    let mut title = raw_name.clone();
    if artist.is_empty() {
        if let Some((a, t)) = raw_name.split_once(" - ") {
            if !t.trim().is_empty() {
                artist = a.trim().to_string();
                title = t.trim().to_string();
            }
        }
    }
    if artist.is_empty() {
        if let Some(arr) = v.get("singerinfo").and_then(Value::as_array) {
            artist = arr
                .iter()
                .filter_map(|s| s.get("name").and_then(Value::as_str))
                .collect::<Vec<_>>()
                .join(" / ");
        }
    }
    if title.is_empty() {
        return None;
    }

    let album = v
        .get("album_name")
        .or_else(|| v.pointer("/albuminfo/name"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    let cover_url = v
        .get("sizable_cover")
        .or_else(|| v.get("cover"))
        .or_else(|| v.get("union_cover"))
        .or_else(|| v.pointer("/trans_param/union_cover"))
        .and_then(Value::as_str)
        .map(|s| normalize_url(&s.replace("{size}", "400")))
        .unwrap_or_default();
    let dur_raw = v
        .get("timelen")
        .or_else(|| v.get("time_length"))
        .or_else(|| v.get("duration"))
        .and_then(Value::as_i64)
        .unwrap_or(0);
    let duration_ms = if dur_raw > 0 && dur_raw < 10_000 {
        dur_raw * 1000
    } else {
        dur_raw
    };
    let album_id = value_to_id_string(v.get("album_id").or_else(|| v.get("album_audio_id")));
    let id = if !hash.is_empty() {
        hash
    } else {
        format!("{:x}", md5::compute(format!("{title}:{artist}")))
    };

    Some(Track {
        id,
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
        extra: if album_id.is_empty() {
            None
        } else {
            Some(album_id)
        },
    })
}

fn external_songs_to_tracks(
    source: &str,
    songs: Vec<crate::adapters::music_playlists::ExternalSong>,
) -> Vec<Track> {
    songs
        .into_iter()
        .map(|s| Track {
            id: s.id,
            source: source.to_string(),
            title: s.title,
            artist: s.artist,
            album: s.album,
            duration_ms: s.duration_ms,
            cover_url: normalize_url(&s.cover_url),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: s.extra,
        })
        .collect()
}

fn dedup_tracks(tracks: &mut Vec<Track>) {
    let mut seen = HashSet::new();
    tracks.retain(|t| {
        let norm = format!(
            "{}::{}",
            t.title.trim().to_lowercase(),
            t.artist.trim().to_lowercase()
        );
        seen.insert(norm)
    });
}

fn extract_cookie_value(raw: &str, name: &str) -> Option<String> {
    for part in raw.split([';', '\n', '\r']) {
        let p = part.trim();
        if let Some((k, v)) = p.split_once('=') {
            if k.trim().eq_ignore_ascii_case(name) {
                let val = v.trim();
                if !val.is_empty() {
                    return Some(val.to_string());
                }
            }
        }
    }
    None
}

fn value_to_id_string(v: Option<&Value>) -> String {
    match v {
        Some(Value::String(s)) => s.trim().to_string(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

fn generate_hex_id(seed: &str, len: usize) -> String {
    let mut out = String::new();
    let mut i = 0u32;
    while out.len() < len {
        let digest = format!(
            "{:x}",
            md5::compute(format!("{seed}-{}-{}-{i}", now_millis(), std::process::id()))
        );
        out.push_str(&digest);
        i += 1;
    }
    out.truncate(len);
    out
}

fn hex_upper(bytes: &[u8]) -> String {
    const TABLE: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(TABLE[(b >> 4) as usize] as char);
        out.push(TABLE[(b & 0x0f) as usize] as char);
    }
    out
}

// ───────────────────── Pure-Rust FIPS-197 AES-128-ECB ─────────────────────
// Self-contained zero-dependency AES-128-ECB + PKCS#7 used exclusively for
// NetEase EAPI request payload encoding on both macOS and iOS/iPadOS.

const SBOX: [u8; 256] = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

const RCON: [u8; 10] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36];

#[inline]
fn xtime(a: u8) -> u8 {
    (a << 1) ^ (((a >> 7) & 1) * 0x1b)
}

fn aes128_expand_key(key: &[u8; 16]) -> [[u8; 16]; 11] {
    let mut rk = [[0u8; 16]; 11];
    rk[0] = *key;
    for r in 1..=10 {
        let prev = rk[r - 1];
        let mut next = [0u8; 16];
        next[0] = prev[0] ^ SBOX[prev[13] as usize] ^ RCON[r - 1];
        next[1] = prev[1] ^ SBOX[prev[14] as usize];
        next[2] = prev[2] ^ SBOX[prev[15] as usize];
        next[3] = prev[3] ^ SBOX[prev[12] as usize];
        for i in 4..16 {
            next[i] = prev[i] ^ next[i - 4];
        }
        rk[r] = next;
    }
    rk
}

fn aes128_encrypt_block(block: &mut [u8; 16], rk: &[[u8; 16]; 11]) {
    for i in 0..16 {
        block[i] ^= rk[0][i];
    }
    for r in 1..=10 {
        for b in block.iter_mut() {
            *b = SBOX[*b as usize];
        }
        // ShiftRows (column-major layout)
        let t = block[1];
        block[1] = block[5];
        block[5] = block[9];
        block[9] = block[13];
        block[13] = t;
        block.swap(2, 10);
        block.swap(6, 14);
        let t = block[15];
        block[15] = block[11];
        block[11] = block[7];
        block[7] = block[3];
        block[3] = t;

        if r < 10 {
            for c in 0..4 {
                let i = c * 4;
                let (s0, s1, s2, s3) = (block[i], block[i + 1], block[i + 2], block[i + 3]);
                let tmp = s0 ^ s1 ^ s2 ^ s3;
                block[i] = s0 ^ tmp ^ xtime(s0 ^ s1);
                block[i + 1] = s1 ^ tmp ^ xtime(s1 ^ s2);
                block[i + 2] = s2 ^ tmp ^ xtime(s2 ^ s3);
                block[i + 3] = s3 ^ tmp ^ xtime(s3 ^ s0);
            }
        }
        for i in 0..16 {
            block[i] ^= rk[r][i];
        }
    }
}

pub fn aes128_ecb_encrypt_pkcs7(input: &[u8], key: &[u8; 16]) -> Vec<u8> {
    let rk = aes128_expand_key(key);
    let pad = 16 - (input.len() % 16);
    let mut buf = Vec::with_capacity(input.len() + pad);
    buf.extend_from_slice(input);
    buf.resize(input.len() + pad, pad as u8);
    for chunk in buf.chunks_exact_mut(16) {
        let block: &mut [u8; 16] = chunk.try_into().unwrap();
        aes128_encrypt_block(block, &rk);
    }
    buf
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fips197_aes128_vector_matches() {
        let key: [u8; 16] = [
            0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
            0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
        ];
        let mut block: [u8; 16] = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
            0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
        ];
        let rk = aes128_expand_key(&key);
        aes128_encrypt_block(&mut block, &rk);
        assert_eq!(
            hex_upper(&block),
            "69C4E0D86A7B0430D8CDB78070B4C55A"
        );
    }

    #[test]
    fn cookie_extractor_parses_music_u_and_kugou_tokens() {
        let raw = "NMTID=abc; MUSIC_U=00AA11BB22CC; __csrf=xyz999; Path=/";
        assert_eq!(extract_cookie_value(raw, "MUSIC_U").as_deref(), Some("00AA11BB22CC"));
        assert_eq!(extract_cookie_value(raw, "__csrf").as_deref(), Some("xyz999"));
        assert_eq!(
            extract_cookie_value("userid=12345; token=abcdef", "token").as_deref(),
            Some("abcdef")
        );
    }
}

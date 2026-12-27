//! Synced (LRC) lyrics lookup.
//!
//! Sources are matched by song title + artist + duration: QQ Music first (best
//! catalogue for Mandopop), NetEase Cloud Music as fallback (also provides
//! translations for many Western tracks). Both are public, unauthenticated
//! endpoints. Classic LRC supplies line onsets; NetEase's v1 endpoint can also
//! supply YRC, whose per-word timestamps drive the karaoke renderer. A track
//! without YRC keeps its classic timings (never a fabricated word split).

use std::collections::HashSet;
use std::sync::{mpsc, OnceLock};
use std::time::{Duration, Instant};

use base64::Engine as _;
use regex::Regex;
use reqwest::blocking::Client;
use reqwest::header::{HeaderMap, HeaderValue, ACCEPT, REFERER, USER_AGENT};
use serde_json::{json, Value};

use crate::http::{decode_entities, UA_WEB};
use crate::model::{fold_styled_ascii, LyricLine, LyricWord, LyricsResult, Track, TrackHints};
use crate::{qrc, ttml};

const QQ_SEARCH: &str = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp";
const QQ_LYRIC: &str = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg";
const QQ_MUSICU: &str = "https://u.y.qq.com/cgi-bin/musicu.fcg";
const QQ_REFERER: &str = "https://y.qq.com/";
const QQ_LYRIC_REFERER: &str = "https://y.qq.com/portal/player.html";

const NETEASE_SEARCH: &str = "https://music.163.com/api/cloudsearch/pc";
const NETEASE_LYRIC: &str = "https://music.163.com/api/song/lyric/v1";
const NETEASE_REFERER: &str = "https://music.163.com/";
const AMLL_API: &str = "https://api.amll.dev/v1/lyrics";

/// Minimum candidate score required to accept a search hit.
const SCORE_THRESHOLD: f64 = 1.0;

#[derive(Clone, Debug)]
struct Candidate {
    id: String,
    name: String,
    artist: String,
    duration_ms: i64,
}

#[derive(Clone, Debug)]
pub(crate) struct AmllIndexEntry {
    pub music_names: Vec<String>,
    pub artist_names: Vec<String>,
    pub ncm_ids: Vec<String>,
    pub qq_ids: Vec<String>,
    pub filename: Option<String>,
}

#[derive(Clone, Debug)]
struct Plan {
    song_norm: String,
    hint_norm: String,
    /// Normalized song + hint together; keeps matching robust when a noisy
    /// title does not clearly separate artist and song.
    combined_norm: String,
    /// Optional `(left, right)` normalized halves when a noisy title splits on
    /// `-` / `—` / `–` without `《》`, allowing both `Title - Artist` and
    /// `Artist - Title` to match AMLL / NetEase / QQ accurately.
    split_segments: Vec<String>,
    duration_ms: i64,
    variant_hint: String,
    queries: Vec<String>,
}

// ───────────────────────────── public entry ─────────────────────────────

enum LyricRaceMsg {
    Hit { tier: u8, result: LyricsResult },
    Done(u8),
}

pub fn fetch_lyrics(client: &Client, track: &Track) -> Result<LyricsResult, String> {
    let plan = build_plan(track);
    if plan.queries.is_empty() {
        return Ok(LyricsResult::empty(Some("缺少歌曲名，无法匹配歌词".into())));
    }

    // Race all three lyric ecosystems concurrently on detached threads so a
    // slow upstream (e.g. AMLL/GitHub) never stalls NetEase YRC or QQ QRC,
    // and direct track IDs bypass search completely (~150ms cold start).
    //
    // Priority tiers:
    //   3 = AMLL curated TTML (word/syllable + bg vocals + duets + romanization)
    //   2 = NetEase YRC / QQ QRC (word/character timings)
    //   1 = Synced line-level LRC (QQ / NetEase)
    let (tx, rx) = mpsc::channel::<LyricRaceMsg>();

    // Worker 0: AMLL curated TTML
    {
        let client = client.clone();
        let track = track.clone();
        let plan = plan.clone();
        let tx = tx.clone();
        std::thread::spawn(move || {
            if let Ok(Some(result)) = fetch_from_amll_ttml(&client, &track, &plan) {
                let _ = tx.send(LyricRaceMsg::Hit { tier: 3, result });
            }
            let _ = tx.send(LyricRaceMsg::Done(0));
        });
    }

    // Worker 1: NetEase YRC / LRC (direct numeric ID fast-path first)
    {
        let client = client.clone();
        let track = track.clone();
        let plan = plan.clone();
        let tx = tx.clone();
        std::thread::spawn(move || {
            fetch_netease_worker(&client, &track, &plan, &tx);
            let _ = tx.send(LyricRaceMsg::Done(1));
        });
    }

    // Worker 2: QQ QRC / LRC (direct mid fast-path first)
    {
        let client = client.clone();
        let track = track.clone();
        let plan = plan.clone();
        let tx = tx.clone();
        std::thread::spawn(move || {
            fetch_qq_worker(&client, &track, &plan, &tx);
            let _ = tx.send(LyricRaceMsg::Done(2));
        });
    }
    drop(tx);

    let amll_grace_ms = 2500;
    let hard_deadline = Instant::now() + Duration::from_secs(4);
    let mut grace_deadline: Option<Instant> = None;
    let mut best: Option<(u8, LyricsResult)> = None;
    let mut amll_done = false;
    let mut active_workers = 3usize;

    while active_workers > 0 {
        let now = Instant::now();
        let limit = grace_deadline.map(|g| g.min(hard_deadline)).unwrap_or(hard_deadline);
        let wait = limit.saturating_duration_since(now);
        if wait.is_zero() {
            break;
        }
        match rx.recv_timeout(wait) {
            Ok(LyricRaceMsg::Hit { tier, result }) => {
                if best.as_ref().map(|(t, _)| tier > *t).unwrap_or(true) {
                    best = Some((tier, result));
                }
                if tier >= 3 {
                    break;
                } else if tier == 2 {
                    if amll_done {
                        break;
                    }
                    let cap = Instant::now() + Duration::from_millis(amll_grace_ms);
                    grace_deadline = Some(grace_deadline.map(|g| g.min(cap)).unwrap_or(cap));
                } else if tier == 1 {
                    let cap = Instant::now() + Duration::from_millis(1400);
                    grace_deadline = Some(grace_deadline.map(|g| g.min(cap)).unwrap_or(cap));
                }
            }
            Ok(LyricRaceMsg::Done(id)) => {
                active_workers -= 1;
                if id == 0 {
                    amll_done = true;
                    if best.as_ref().map(|(t, _)| *t >= 2).unwrap_or(false) {
                        break;
                    }
                }
            }
            Err(_) => break,
        }
    }

    if let Some((_, result)) = best {
        return Ok(result);
    }
    Ok(LyricsResult::empty(Some("暂未找到这首歌的同步歌词".into())))
}

fn fetch_netease_worker(client: &Client, track: &Track, plan: &Plan, tx: &mpsc::Sender<LyricRaceMsg>) {
    let mut sent_plain = false;
    let hints = TrackHints::parse(track.extra.as_deref());
    let direct_ncm_id: Option<String> = if track.source == "netease"
        && !track.id.is_empty()
        && track.id.chars().all(|c| c.is_ascii_digit())
    {
        Some(track.id.clone())
    } else {
        hints
            .ncm_id
            .filter(|id| !id.is_empty() && id.chars().all(|c| c.is_ascii_digit()))
    };

    // Direct numeric NetEase song ID fast-path (works for fused QQ/Bilibili tracks too!).
    if let Some(ncm_id) = direct_ncm_id.as_deref() {
        if let Ok((lrc, trans, yrc)) = netease_lyric_fast(client, ncm_id, false) {
            if let Some(result) = assemble_timed(&lrc, &trans, &yrc, "逐字歌词 · YRC", &track.title, &track.artist) {
                if has_real_words(&result) {
                    let _ = tx.send(LyricRaceMsg::Hit { tier: 2, result });
                    return;
                }
                let _ = tx.send(LyricRaceMsg::Hit { tier: 1, result });
                return;
            }
        }
    }

    let mut tried_ids: HashSet<String> = HashSet::new();
    if let Some(id) = direct_ncm_id {
        tried_ids.insert(id);
    }
    let mut attempts = 0usize;
    for (q_idx, query) in plan.queries.iter().take(2).enumerate() {
        let Ok(cands) = netease_search_fast(client, query, q_idx > 0) else { continue };
        for cand in pick_ranked(cands, plan, 2) {
            if !tried_ids.insert(cand.id.clone()) || attempts >= 3 {
                continue;
            }
            attempts += 1;
            let Ok((lrc, trans, yrc)) = netease_lyric_fast(client, &cand.id, attempts > 1) else { continue };
            if let Some(result) = assemble_timed(&lrc, &trans, &yrc, "逐字歌词 · YRC", &cand.name, &cand.artist) {
                if has_real_words(&result) {
                    let _ = tx.send(LyricRaceMsg::Hit { tier: 2, result });
                    return;
                }
                if !sent_plain {
                    let _ = tx.send(LyricRaceMsg::Hit { tier: 1, result });
                    sent_plain = true;
                }
            }
        }
        if sent_plain {
            break;
        }
    }
}

fn fetch_qq_worker(client: &Client, track: &Track, plan: &Plan, tx: &mpsc::Sender<LyricRaceMsg>) {
    let mut sent_plain = false;
    let hints = TrackHints::parse(track.extra.as_deref());
    let direct_qq_mid: Option<String> = if track.source == "qq" && !track.id.trim().is_empty() {
        Some(track.id.trim().to_string())
    } else {
        hints.qq_mid.filter(|m| !m.trim().is_empty())
    };

    // Direct QQ mid fast-path (works for fused NetEase/Bilibili tracks too!).
    if let Some(qq_mid) = direct_qq_mid.as_deref() {
        let direct = Candidate {
            id: qq_mid.to_string(),
            name: track.title.clone(),
            artist: track.artist.clone(),
            duration_ms: track.duration_ms.max(180_000),
        };
        if let Some(res) = fetch_qq_qrc_one(client, &direct) {
            let _ = tx.send(LyricRaceMsg::Hit { tier: 2, result: res });
            return;
        }
        if let Ok((lrc, trans)) = qq_lyric(client, &direct.id) {
            if let Some(res) = assemble(&lrc, &trans, "同步歌词", &direct.name, &direct.artist) {
                let _ = tx.send(LyricRaceMsg::Hit { tier: 1, result: res });
                return;
            }
        }
    }

    let mut tried_ids: HashSet<String> = HashSet::new();
    let mut best_cand_for_lrc: Option<Candidate> = None;
    for query in plan.queries.iter().take(2) {
        let Ok(cands) = qq_search(client, query) else { continue };
        let ranked = pick_ranked(cands, plan, 2);
        if best_cand_for_lrc.is_none() {
            best_cand_for_lrc = ranked.first().cloned();
        }
        for cand in ranked {
            if !tried_ids.insert(cand.id.clone()) || tried_ids.len() > 3 {
                continue;
            }
            if let Some(res) = fetch_qq_qrc_one(client, &cand) {
                let _ = tx.send(LyricRaceMsg::Hit { tier: 2, result: res });
                return;
            }
        }
        if !tried_ids.is_empty() {
            break;
        }
    }

    if !sent_plain {
        if let Some(cand) = best_cand_for_lrc {
            if let Ok((lrc, trans)) = qq_lyric(client, &cand.id) {
                if let Some(res) = assemble(&lrc, &trans, "同步歌词", &cand.name, &cand.artist) {
                    let _ = tx.send(LyricRaceMsg::Hit { tier: 1, result: res });
                    sent_plain = true;
                }
            }
        }
    }
    let _ = sent_plain;
}

fn has_real_words(result: &LyricsResult) -> bool {
    result
        .lines
        .iter()
        .filter(|l| l.words.iter().any(|w| w.end_ms > w.start_ms))
        .count()
        >= 2
}

fn pick_ranked(candidates: Vec<Candidate>, plan: &Plan, max_n: usize) -> Vec<Candidate> {
    let mut scored: Vec<(f64, Candidate)> = Vec::new();
    let mut seen_ids: HashSet<String> = HashSet::new();
    for cand in candidates {
        if cand.id.is_empty() || !seen_ids.insert(cand.id.clone()) {
            continue;
        }
        let s = score_candidate(&cand, plan);
        if s >= SCORE_THRESHOLD {
            scored.push((s, cand));
        }
    }
    scored.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
    scored.into_iter().take(max_n).map(|(_, c)| c).collect()
}

// ───────────────────────────── providers ─────────────────────────────

fn b64_text(s: &str) -> String {
    base64::engine::general_purpose::STANDARD.encode(s.as_bytes())
}

fn fetch_qq_qrc_one(client: &Client, cand: &Candidate) -> Option<LyricsResult> {
    let body = json!({
        "comm": {
            "ct": "19", "cv": "2111", "format": "json",
            "inCharset": "utf-8", "outCharset": "utf-8",
            "platform": "yqq.json", "uin": "0"
        },
        "request": {
            "module": "music.musichallSong.PlayLyricInfo",
            "method": "GetPlayLyricInfo",
            "param": {
                "songmid": cand.id,
                "song_id": 0,
                "title": b64_text(&cand.name),
                "singer": b64_text(&cand.artist),
                "album": b64_text(""),
                "interval": (cand.duration_ms / 1000).max(1),
                "qrc": 1, "trans": 1, "roma": 1, "crypt": 1,
                "qrc_t": 0, "lrc_t": 0, "trans_t": 0, "roma_t": 0,
                "ct": 19, "cv": 2111, "lyric_type": 0
            }
        }
    });
    let resp = client
        .post(QQ_MUSICU)
        .headers(web_headers(QQ_LYRIC_REFERER))
        .json(&body)
        .timeout(Duration::from_secs(3))
        .send()
        .ok()?;
    let value: Value = resp.json().ok()?;
    let root = value.get("request").or_else(|| value.get("req_0"))?;
    if root.get("code").and_then(|c| c.as_i64()).unwrap_or(-1) != 0 {
        return None;
    }
    let data = root.get("data")?;
    let qrc_flag = data.get("qrc").and_then(|v| v.as_i64()).unwrap_or(0);
    let lyric_field = data.get("lyric").and_then(|v| v.as_str()).unwrap_or("").trim();
    if lyric_field.is_empty() {
        return None;
    }
    let plain_qrc = if qrc_flag == 1 {
        lyrics_crypto::decrypter::qrc::decrypter::decrypt_lyrics(lyric_field)?
    } else {
        lyric_field.to_string()
    };
    let timed = qrc::parse_qrc(&plain_qrc);
    if timed.len() < 3 || !timed.iter().any(|l| l.words.len() >= 2) {
        return None;
    }
    let trans = decode_qrc_sidecar(data.get("trans").and_then(|v| v.as_str()).unwrap_or(""));
    let roma = decode_qrc_sidecar(data.get("roma").and_then(|v| v.as_str()).unwrap_or(""));
    assemble_qrc(&timed, &trans, &roma, "逐字歌词 · QRC", &cand.name, &cand.artist)
}

fn decode_qrc_sidecar(raw: &str) -> String {
    let t = raw.trim();
    if t.is_empty() {
        return String::new();
    }
    if t.starts_with('[') {
        return decode_entities(t);
    }
    lyrics_crypto::decrypter::qrc::decrypter::decrypt_lyrics(t).unwrap_or_default()
}

// ───────────────────── AMLL curated TTML DB (public HTTP API) ─────────────────────

/// Query the public AMLL curated TTML index once for a search phrase so
/// aggregated search can boost tracks that have curated word-by-word lyrics.
pub(crate) fn search_amll_index(client: &Client, query: &str) -> Vec<AmllIndexEntry> {
    let q = query.trim();
    if q.is_empty() {
        return Vec::new();
    }
    let resp = client
        .get(format!("{AMLL_API}/search"))
        .query(&[("q", q)])
        .header(USER_AGENT, UA_WEB)
        .header(ACCEPT, "application/json")
        .timeout(Duration::from_millis(2200))
        .send();
    let Ok(resp) = resp else { return Vec::new() };
    if !resp.status().is_success() {
        return Vec::new();
    }
    let Ok(value) = resp.json::<Value>() else { return Vec::new() };
    let Some(items) = value.pointer("/data/items").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut out = Vec::with_capacity(items.len().min(60));
    for item in items.iter().take(60) {
        let extract_strs = |key: &str| -> Vec<String> {
            item.get(key)
                .and_then(|v| v.as_array())
                .into_iter()
                .flatten()
                .filter_map(|x| {
                    x.as_str()
                        .map(|s| s.trim().to_string())
                        .or_else(|| x.as_i64().map(|n| n.to_string()))
                })
                .filter(|s| !s.is_empty())
                .collect()
        };
        let music_names = extract_strs("musicNames");
        if music_names.is_empty() {
            continue;
        }
        let artist_names = extract_strs("artistNames");
        let ncm_ids = extract_strs("ncmMusicIds");
        let qq_ids = extract_strs("qqMusicIds");
        let filename = item
            .get("filename")
            .and_then(|v| v.as_str())
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        out.push(AmllIndexEntry {
            music_names,
            artist_names,
            ncm_ids,
            qq_ids,
            filename,
        });
    }
    out
}

fn fetch_from_amll_ttml(client: &Client, track: &Track, plan: &Plan) -> Result<Option<LyricsResult>, String> {
    let hints = TrackHints::parse(track.extra.as_deref());

    // 1) Direct lookup by NetEase numeric ID (native or fused hint).
    let ncm_id = if track.source == "netease"
        && track.id.chars().all(|c| c.is_ascii_digit())
        && !track.id.is_empty()
    {
        Some(track.id.clone())
    } else {
        hints
            .ncm_id
            .clone()
            .filter(|id| !id.is_empty() && id.chars().all(|c| c.is_ascii_digit()))
    };
    if let Some(id) = ncm_id.as_deref() {
        if let Ok(Some(parsed)) = amll_get_by_ncm(client, id) {
            if ttml_duration_ok(&parsed, track) {
                return Ok(Some(ttml_to_result(parsed, track)));
            }
        }
    }

    // 2) Direct lookup by fused AMLL filename from aggregated search.
    if let Some(filename) = hints.amll_file.as_deref() {
        if let Some(parsed) = amll_get_raw_filename(client, filename) {
            if ttml_duration_ok(&parsed, track) {
                return Ok(Some(ttml_to_result(parsed, track)));
            }
        }
    }

    // 3) Search API -> local title/artist verification (also supporting A - B split
    //    segments from noisy Bilibili titles and QQ mid matches) -> TTML duration check.
    let query = plan.queries.first().cloned().unwrap_or_else(|| track.title.trim().to_string());
    let resp = client
        .get(format!("{AMLL_API}/search"))
        .query(&[("q", &query)])
        .header(USER_AGENT, UA_WEB)
        .header(ACCEPT, "application/json")
        .timeout(Duration::from_millis(2400))
        .send();
    let Ok(resp) = resp else { return Ok(None) };
    if !resp.status().is_success() {
        return Ok(None);
    }
    let Ok(value) = resp.json::<Value>() else { return Ok(None) };
    let Some(items) = value.pointer("/data/items").and_then(|v| v.as_array()) else {
        return Ok(None);
    };

    let qq_mid = if track.source == "qq" && !track.id.trim().is_empty() {
        Some(track.id.trim().to_string())
    } else {
        hints.qq_mid.clone()
    };

    let mut ranked: Vec<(f64, &Value)> = Vec::new();
    for item in items.iter().take(15) {
        let names: Vec<&str> = item
            .get("musicNames")
            .and_then(|v| v.as_array())
            .into_iter()
            .flatten()
            .filter_map(|x| x.as_str())
            .collect();
        if names.is_empty() {
            continue;
        }
        let artists: Vec<&str> = item
            .get("artistNames")
            .and_then(|v| v.as_array())
            .into_iter()
            .flatten()
            .filter_map(|x| x.as_str())
            .collect();

        // Direct QQ mid match inside AMLL index.
        if let Some(mid) = qq_mid.as_deref() {
            let qq_hit = item
                .get("qqMusicIds")
                .and_then(|v| v.as_array())
                .into_iter()
                .flatten()
                .filter_map(|x| x.as_str())
                .any(|x| x == mid);
            if qq_hit {
                ranked.push((3.0, item));
                continue;
            }
        }

        let mut best_title_sim = names
            .iter()
            .map(|n| name_similarity(&plan.song_norm, &normalize(base_name(n))))
            .fold(0.0_f64, f64::max);
        let mut segment_artist_hit = false;
        if best_title_sim < 0.8 && plan.split_segments.len() == 2 {
            // Handle "Title - Artist" or "Artist - Title" titles without 《》.
            for (t_idx, a_idx) in [(0usize, 1usize), (1usize, 0usize)] {
                let seg_t = &plan.split_segments[t_idx];
                let seg_a = &plan.split_segments[a_idx];
                let sim = names
                    .iter()
                    .map(|n| name_similarity(seg_t, &normalize(base_name(n))))
                    .fold(0.0_f64, f64::max);
                let art_ok = artists.iter().any(|a| {
                    let an = normalize(a);
                    !an.is_empty() && (artist_matches(&an, seg_a) || seg_a.contains(&an))
                });
                if sim >= 0.85 && art_ok {
                    best_title_sim = sim;
                    segment_artist_hit = true;
                    break;
                }
            }
        }
        if best_title_sim < 0.8 {
            continue;
        }
        let artist_joined = artists.join("/");
        let artist_norm = normalize(&artist_joined);
        let mut score = best_title_sim;
        if segment_artist_hit {
            score += 1.0;
        } else if !plan.hint_norm.is_empty() {
            let hit = artists.iter().any(|a| {
                let an = normalize(a);
                !an.is_empty() && (artist_matches(&an, &plan.hint_norm) || plan.hint_norm.contains(&an))
            });
            if hit {
                score += 1.0;
            } else if !artist_norm.is_empty() {
                score -= 1.2;
            }
        }
        ranked.push((score, item));
    }
    ranked.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));

    for (_, item) in ranked.into_iter().take(2) {
        if let Some(ncm_ids) = item.get("ncmMusicIds").and_then(|v| v.as_array()) {
            for id_v in ncm_ids.iter().take(1) {
                let id_str = id_v.as_str().map(str::to_string).or_else(|| id_v.as_i64().map(|n| n.to_string()));
                if let Some(id_str) = id_str {
                    if let Ok(Some(parsed)) = amll_get_by_ncm(client, &id_str) {
                        if ttml_duration_ok(&parsed, track) && ttml_artist_ok(&parsed, item, plan) {
                            return Ok(Some(ttml_to_result(parsed, track)));
                        }
                    }
                }
            }
        } else if let Some(filename) = item.get("filename").and_then(|v| v.as_str()) {
            // Fallback: fetch raw .ttml from the public repository by filename.
            if let Some(parsed) = amll_get_raw_filename(client, filename) {
                if ttml_duration_ok(&parsed, track) && ttml_artist_ok(&parsed, item, plan) {
                    return Ok(Some(ttml_to_result(parsed, track)));
                }
            }
        }
    }
    Ok(None)
}

fn ttml_artist_ok(parsed: &ttml::TtmlParsed, item: &Value, plan: &Plan) -> bool {
    if plan.hint_norm.is_empty() {
        return true;
    }
    if let Some(art) = &parsed.artist {
        let an = normalize(art);
        if !an.is_empty() && (artist_matches(&an, &plan.hint_norm) || plan.hint_norm.contains(&an) || an.contains(&plan.hint_norm)) {
            return true;
        }
    }
    if let Some(arts) = item.get("artistNames").and_then(|v| v.as_array()) {
        for a in arts.iter().filter_map(|x| x.as_str()) {
            let an = normalize(a);
            if !an.is_empty() && (artist_matches(&an, &plan.hint_norm) || plan.hint_norm.contains(&an)) {
                return true;
            }
        }
    }
    false
}

fn ttml_duration_ok(parsed: &ttml::TtmlParsed, track: &Track) -> bool {
    if track.duration_ms < 30_000 || parsed.duration_ms <= 0 {
        return true;
    }
    let diff = (parsed.duration_ms - track.duration_ms).abs();
    diff <= 12_000 || (diff as f64 / track.duration_ms as f64) <= 0.08
}

fn amll_get_by_ncm(client: &Client, ncm_id: &str) -> Result<Option<ttml::TtmlParsed>, String> {
    let resp = client
        .get(format!("{AMLL_API}/get"))
        .query(&[("ncmMusicId", ncm_id)])
        .header(USER_AGENT, UA_WEB)
        .header(ACCEPT, "application/json")
        .timeout(Duration::from_millis(2400))
        .send()
        .map_err(|e| format!("AMLL 请求失败: {e}"))?;
    if resp.status().as_u16() == 404 || !resp.status().is_success() {
        return Ok(None);
    }
    let value: Value = resp.json().map_err(|e| format!("AMLL 解析失败: {e}"))?;
    let Some(ttml_str) = value.pointer("/data/lyrics").and_then(|v| v.as_str()) else {
        return Ok(None);
    };
    if ttml_str.trim().is_empty() {
        return Ok(None);
    }
    match ttml::parse_ttml(ttml_str) {
        Ok(parsed) => Ok(Some(parsed)),
        Err(_) => Ok(None),
    }
}

fn amll_get_raw_filename(client: &Client, filename: &str) -> Option<ttml::TtmlParsed> {
    if !filename.ends_with(".ttml") || filename.contains("..") {
        return None;
    }
    let url = format!(
        "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/raw-lyrics/{filename}"
    );
    let resp = client.get(url).timeout(Duration::from_millis(2200)).send().ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let xml = resp.text().ok()?;
    ttml::parse_ttml(&xml).ok()
}

fn ttml_to_result(parsed: ttml::TtmlParsed, track: &Track) -> LyricsResult {
    LyricsResult {
        lines: parsed.lines,
        synced: true,
        source: "AMLL 精修 · TTML".into(),
        notice: None,
        matched_title: parsed.title.or_else(|| Some(track.title.trim().to_string())),
        matched_artist: parsed.artist.or_else(|| Some(track.artist.trim().to_string())),
    }
}

fn web_headers(referer: &str) -> HeaderMap {
    let mut headers = HeaderMap::new();
    headers.insert(USER_AGENT, HeaderValue::from_static(UA_WEB));
    if let Ok(value) = HeaderValue::from_str(referer) {
        headers.insert(REFERER, value);
    }
    headers.insert(ACCEPT, HeaderValue::from_static("application/json, text/plain, */*"));
    headers.insert(reqwest::header::ACCEPT_LANGUAGE, HeaderValue::from_static("zh-CN,zh;q=0.9"));
    headers
}

fn qq_search(client: &Client, query: &str) -> Result<Vec<Candidate>, String> {
    let resp = client
        .get(QQ_SEARCH)
        .query(&[
            ("w", query),
            ("format", "json"),
            ("p", "1"),
            ("n", "8"),
            ("cr", "1"),
            ("new_json", "1"),
        ])
        .headers(web_headers(QQ_REFERER))
        .timeout(Duration::from_secs(3))
        .send()
        .map_err(|e| format!("QQ音乐搜索失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("QQ音乐搜索 HTTP {}", resp.status().as_u16()));
    }
    let value: Value = resp.json().map_err(|e| format!("QQ音乐搜索解析失败: {e}"))?;
    let mut out = Vec::new();
    if let Some(list) = value.pointer("/data/song/list").and_then(|v| v.as_array()) {
        for item in list {
            let id = item
                .get("mid")
                .and_then(|v| v.as_str())
                .or_else(|| item.pointer("/file/media_mid").and_then(|v| v.as_str()))
                .unwrap_or("")
                .to_string();
            if id.is_empty() {
                continue;
            }
            let name = item
                .get("name")
                .and_then(|v| v.as_str())
                .or_else(|| item.get("title").and_then(|v| v.as_str()))
                .unwrap_or("")
                .trim()
                .to_string();
            let artist = join_artists(item.get("singer"));
            let duration_ms = item.get("interval").and_then(|v| v.as_i64()).unwrap_or(0) * 1000;
            if name.is_empty() {
                continue;
            }
            out.push(Candidate { id, name, artist, duration_ms });
        }
    }
    Ok(out)
}

fn join_artists(value: Option<&Value>) -> String {
    let Some(array) = value.and_then(|v| v.as_array()) else {
        return String::new();
    };
    array
        .iter()
        .filter_map(|a| a.get("name").and_then(|v| v.as_str()))
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("/")
}

fn qq_lyric(client: &Client, mid: &str) -> Result<(String, String), String> {
    let resp = client
        .get(QQ_LYRIC)
        .query(&[("songmid", mid), ("format", "json"), ("nobase64", "1")])
        .headers(web_headers(QQ_LYRIC_REFERER))
        .timeout(Duration::from_secs(3))
        .send()
        .map_err(|e| format!("QQ音乐歌词请求失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("QQ音乐歌词 HTTP {}", resp.status().as_u16()));
    }
    let raw = resp.text().map_err(|e| format!("QQ音乐歌词读取失败: {e}"))?;
    let trimmed = raw.trim();
    // Tolerate a JSONP wrapper if the endpoint ever switches back to it.
    let json_text = if trimmed.starts_with('{') {
        trimmed.to_string()
    } else if let (Some(start), Some(end)) = (trimmed.find('{'), trimmed.rfind('}')) {
        trimmed[start..=end].to_string()
    } else {
        return Err("QQ音乐歌词响应格式异常".into());
    };
    let value: Value = serde_json::from_str(&json_text).map_err(|e| format!("QQ音乐歌词解析失败: {e}"))?;
    let retcode = value.get("retcode").and_then(|v| v.as_i64()).unwrap_or(0);
    if retcode != 0 {
        return Err(format!("QQ音乐歌词接口返回 {retcode}"));
    }
    let lyric = decode_entities(value.get("lyric").and_then(|v| v.as_str()).unwrap_or(""));
    let trans = decode_entities(value.get("trans").and_then(|v| v.as_str()).unwrap_or(""));
    Ok((lyric, trans))
}

fn netease_search_fast(client: &Client, query: &str, pace: bool) -> Result<Vec<Candidate>, String> {
    if pace {
        std::thread::sleep(Duration::from_millis(120));
    }
    let resp = client
        .post(NETEASE_SEARCH)
        .form(&[("s", query), ("type", "1"), ("limit", "30"), ("offset", "0")])
        .headers(web_headers(NETEASE_REFERER))
        .timeout(Duration::from_secs(3))
        .send()
        .map_err(|e| format!("网易云搜索失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("网易云搜索 HTTP {}", resp.status().as_u16()));
    }
    let value: Value = resp.json().map_err(|e| format!("网易云搜索解析失败: {e}"))?;
    let mut out = Vec::new();
    if let Some(list) = value.pointer("/result/songs").and_then(|v| v.as_array()) {
        for item in list {
            let id = item
                .get("id")
                .map(|v| match v.as_i64() {
                    Some(n) => n.to_string(),
                    None => v.as_str().unwrap_or("").to_string(),
                })
                .unwrap_or_default();
            if id.is_empty() {
                continue;
            }
            let name = item.get("name").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            let artist = join_artists(item.get("ar").or_else(|| item.get("artists")));
            let duration_ms = item
                .get("dt")
                .or_else(|| item.get("duration"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            if name.is_empty() {
                continue;
            }
            out.push(Candidate { id, name, artist, duration_ms });
        }
    }
    Ok(out)
}

fn netease_lyric_fast(client: &Client, id: &str, pace: bool) -> Result<(String, String, String), String> {
    if pace {
        std::thread::sleep(Duration::from_millis(120));
    }
    let resp = client
        .get(NETEASE_LYRIC)
        .query(&[
            ("id", id), ("lv", "-1"), ("kv", "-1"), ("tv", "-1"),
            ("yv", "-1"), ("ytv", "-1"), ("yrv", "-1"),
        ])
        .headers(web_headers(NETEASE_REFERER))
        .timeout(Duration::from_secs(3))
        .send()
        .map_err(|e| format!("网易云歌词请求失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("网易云歌词 HTTP {}", resp.status().as_u16()));
    }
    let value: Value = resp.json().map_err(|e| format!("网易云歌词解析失败: {e}"))?;
    let lyric = value
        .pointer("/lrc/lyric")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let trans = value
        .pointer("/tlyric/lyric")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    // Translations stay line-based even when the source lyric is YRC.
    let yrc = value.pointer("/yrc/lyric").and_then(|v| v.as_str()).unwrap_or("").to_string();
    Ok((lyric, trans, yrc))
}

// ───────────────────────────── matching ─────────────────────────────

fn score_candidate(cand: &Candidate, plan: &Plan) -> f64 {
    let cand_name_norm = normalize(base_name(&cand.name));
    let exact_sim = name_similarity(&plan.song_norm, &cand_name_norm);
    let combined_sim = if plan.combined_norm != plan.song_norm {
        name_similarity(&plan.combined_norm, &cand_name_norm) * 0.95
    } else {
        0.0
    };
    let artist_norm = normalize(&cand.artist);
    let mut seg_sim = 0.0_f64;
    let mut seg_artist_hit = false;
    if plan.split_segments.len() == 2 {
        for (t_idx, a_idx) in [(0usize, 1usize), (1usize, 0usize)] {
            let s = name_similarity(&plan.split_segments[t_idx], &cand_name_norm);
            let a = artist_matches(&artist_norm, &plan.split_segments[a_idx]);
            if s > seg_sim && (a || s >= 0.9) {
                seg_sim = s;
                seg_artist_hit = a;
            }
        }
    }
    let mut score = exact_sim.max(combined_sim).max(seg_sim);
    if score < 0.45 {
        return 0.0;
    }
    let artist_hit = seg_artist_hit
        || (!plan.hint_norm.is_empty() && artist_matches(&artist_norm, &plan.hint_norm))
        || artist_matches(&artist_norm, &plan.combined_norm);
    if artist_hit {
        score += 0.4;
    }
    if plan.duration_ms > 0 && cand.duration_ms > 0 {
        let diff = (plan.duration_ms - cand.duration_ms).abs();
        if diff <= 3500 {
            score += 0.5;
        } else if diff <= 9000 {
            score += 0.25;
        } else if diff > 60_000 {
            score -= 0.5;
        }
    }
    let lower_name = cand.name.to_lowercase();
    for keyword in [
        "伴奏", "纯音乐", "钢琴", "翻唱", "dj", "remix", "女声版", "男声版", "加快", "降调", "0.8x", "1.2x", "片段",
    ] {
        if lower_name.contains(keyword) && !plan.variant_hint.contains(keyword) {
            score -= 0.6;
        }
    }
    let is_live = lower_name.contains("live") || lower_name.contains("现场") || lower_name.contains("演唱会");
    let wants_live = plan.variant_hint.contains("live") || plan.variant_hint.contains("现场") || plan.variant_hint.contains("演唱会");
    if is_live && !wants_live {
        score -= 0.2;
    }
    score
}

fn name_similarity(song: &str, cand: &str) -> f64 {
    if song.is_empty() || cand.is_empty() {
        return 0.0;
    }
    if song == cand {
        return 1.0;
    }
    let song_len = song.chars().count() as f64;
    let cand_len = cand.chars().count() as f64;
    if cand.contains(song) {
        return 0.55 + 0.4 * (song_len / cand_len);
    }
    if song.contains(cand) {
        return 0.55 + 0.4 * (cand_len / song_len);
    }
    let a = bigrams(song);
    let b = bigrams(cand);
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let inter = a.intersection(&b).count() as f64;
    let dice = 2.0 * inter / (a.len() + b.len()) as f64;
    0.75 * dice
}

fn artist_matches(cand_artist: &str, hint: &str) -> bool {
    if cand_artist.is_empty() || hint.is_empty() {
        return false;
    }
    if hint.contains(cand_artist) || cand_artist.contains(hint) {
        return true;
    }
    // cand_artist may join several singers with '/', normalized away above; also
    // test individual names for long hints that contain one of them.
    false
}

fn bigrams(s: &str) -> HashSet<String> {
    let chars: Vec<char> = s.chars().collect();
    if chars.len() < 2 {
        return HashSet::new();
    }
    chars.windows(2).map(|w| w.iter().collect()).collect()
}

/// Lower-cased alphanumeric-only form (CJK characters are kept).
fn normalize(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(|c| c.to_lowercase())
        .collect()
}

/// Candidate title without version suffixes like "(Live)" or " - 电影推广曲".
fn base_name(name: &str) -> &str {
    let mut end = name.len();
    for pattern in [" (", "（", " - ", " – ", " — "] {
        if let Some(idx) = name.find(pattern) {
            if idx > 0 && idx < end {
                end = idx;
            }
        }
    }
    &name[..end]
}

// ───────────────────────────── title analysis ─────────────────────────────

fn build_plan(track: &Track) -> Plan {
    let raw_title = track.title.trim();
    let raw_artist = track.artist.trim();
    let hints = TrackHints::parse(track.extra.as_deref());
    let has_clean_bili_meta = track.source == "bilibili" && hints.clean_meta == Some(true);
    let artist_generic = raw_artist.is_empty()
        || raw_artist == "未知艺人"
        || raw_artist == "未知歌手"
        || (track.source == "bilibili" && !has_clean_bili_meta);

    let mut song = String::new();
    let mut hint = String::new();

    if track.source == "bilibili" && !has_clean_bili_meta {
        if let Some((parsed_song, parsed_hint)) = parse_bilibili_title(raw_title) {
            song = parsed_song;
            hint = parsed_hint;
        }
    }
    if song.is_empty() {
        song = clean_song_title(raw_title);
        if !artist_generic {
            hint = raw_artist.to_string();
        }
    }

    let split_segments = if hint.is_empty() {
        split_dash_pair(&song)
            .map(|(a, b)| vec![normalize(&a), normalize(&b)])
            .filter(|v| v.iter().all(|s| !s.is_empty()))
            .unwrap_or_default()
    } else {
        Vec::new()
    };

    let mut raw_queries: Vec<String> = Vec::new();
    if !hint.is_empty() {
        raw_queries.push(format!("{song} {hint}"));
    }
    // Replace dash separators with spaces in search queries so AMLL / NetEase / QQ
    // treat `"晴天-周杰伦"` the same as `"晴天 周杰伦"`.
    let spaced_song = song.replace(['-', '—', '–'], " ");
    if spaced_song != song {
        raw_queries.push(spaced_song);
    }
    raw_queries.push(song.clone());
    if !artist_generic && hint != raw_artist {
        raw_queries.push(format!("{song} {raw_artist}"));
    }
    if track.source != "bilibili" && !raw_title.is_empty() && song != raw_title {
        raw_queries.push(raw_title.to_string());
    }

    let mut seen: HashSet<String> = HashSet::new();
    let mut queries: Vec<String> = Vec::new();
    for q in raw_queries {
        let q = q.split_whitespace().collect::<Vec<_>>().join(" ");
        if q.is_empty() {
            continue;
        }
        let q: String = q.chars().take(48).collect();
        if seen.insert(q.to_lowercase()) {
            queries.push(q);
        }
    }

    let song_for_match = if track.source == "bilibili" && !has_clean_bili_meta {
        song.as_str()
    } else {
        base_name(&song)
    };
    let song_norm = normalize(song_for_match);
    let hint_norm = normalize(&hint);
    let combined_norm = normalize(&format!("{song} {hint}"));
    Plan {
        song_norm,
        hint_norm,
        combined_norm,
        split_segments,
        duration_ms: track.duration_ms,
        variant_hint: format!("{} {}", fold_styled_ascii(raw_title), raw_artist).to_lowercase(),
        queries,
    }
}

pub(crate) fn split_dash_pair(text: &str) -> Option<(String, String)> {
    for sep in [" - ", " — ", " – ", "——", "-", "—", "–"] {
        if let Some((left, right)) = text.split_once(sep) {
            let l = left.trim();
            let r = right.trim();
            if !l.is_empty() && !r.is_empty() && !r.contains(sep) {
                return Some((l.to_string(), r.to_string()));
            }
        }
    }
    None
}

fn clean_song_title(title: &str) -> String {
    let t = title.trim();
    let t = if let Some(idx) = t.find(" - 《") { &t[..idx] } else { t };
    t.trim()
        .trim_matches(|c: char| "“‘\"'「」『』".contains(c))
        .trim()
        .to_string()
}

/// Extract `(song, artist_hint)` from noisy Bilibili video titles.
pub(crate) fn parse_bilibili_title(title: &str) -> Option<(String, String)> {
    let folded = fold_styled_ascii(title);
    let stripped = strip_decorations(&folded);
    let stripped = strip_lyric_quotes(&stripped);
    let stripped = remove_noise_words(&stripped);
    let stripped = cut_at_noise_marker(&stripped);
    let stripped = cut_at_trailing_subtitle(&stripped);
    let stripped = stripped
        .trim()
        .trim_matches(|c: char| "｜|-_–—~·:：,，。.、/＼\\‘’“”\"'「」『』 ".contains(c))
        .to_string();
    if stripped.is_empty() {
        return None;
    }

    // Leading 《song》 — e.g. "《晴天》- 周杰伦 -‘故事的小黄花’"
    if stripped.starts_with('《') {
        if let Some(close) = stripped.find('》') {
            let song = stripped['《'.len_utf8()..close].trim().to_string();
            let rest = &stripped[close + '》'.len_utf8()..];
            let hint = first_segment(rest);
            if !song.is_empty() {
                return Some((clean_song_title(&song), hint));
            }
        }
    }

    // Embedded 《song》 — e.g. "林俊杰《江南》" or "周杰伦——夜曲《新专辑》"
    if let (Some(open), Some(close)) = (stripped.find('《'), stripped.rfind('》')) {
        if close > open + '《'.len_utf8() {
            let song = stripped[open + '《'.len_utf8()..close].trim().to_string();
            let before = stripped[..open].trim();
            let hint = first_segment(before);
            if !song.is_empty() {
                return Some((clean_song_title(&song), hint));
            }
        }
    }

    let song = clean_song_title(&stripped);
    if song.is_empty() {
        None
    } else {
        Some((song, String::new()))
    }
}

/// Drop long quoted lyric excerpts appended to Bilibili titles, e.g.
/// `《偏爱》张芸京“把昨天都作废，现在你在我眼前”` or `‘故事的小黄花’`.
fn strip_lyric_quotes(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        let close_ch = match chars[i] {
            '“' => Some('”'),
            '‘' => Some('’'),
            '「' => Some('」'),
            '『' => Some('』'),
            _ => None,
        };
        if let Some(end_ch) = close_ch {
            if let Some(rel) = chars[i + 1..].iter().position(|&c| c == end_ch) {
                let inner_len = rel;
                if inner_len >= 4 {
                    out.push(' ');
                    i = i + 1 + rel + 1;
                    continue;
                }
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

/// Trim long trailing lyric/commentary subtitles separated by 2+ spaces after a
/// `"Song-Artist"` core (e.g. `"晴天-周杰伦  从前从前 有个人爱你很久"`).
fn cut_at_trailing_subtitle(text: &str) -> String {
    let trimmed = text.trim();
    if let Some(idx) = trimmed.find("  ") {
        let head = trimmed[..idx].trim();
        let tail = trimmed[idx..].trim();
        if head.chars().count() >= 3 && tail.chars().count() >= 5 && (head.contains('-') || head.contains('—') || head.contains('《')) {
            return head.to_string();
        }
    }
    trimmed.to_string()
}

fn first_segment(text: &str) -> String {
    text.split(['-', '–', '—', '|', '｜', ',', '，', '。'])
        .map(|p| p.trim().trim_matches(|c: char| "‘’“”\"'「」『』《》· ~".contains(c)).trim())
        .find(|p| !p.is_empty())
        .unwrap_or("")
        .to_string()
}

/// Drop content inside decorative brackets: 【…】, […], （…）, (…).
fn strip_decorations(title: &str) -> String {
    let mut out = String::new();
    let mut depth = 0usize;
    for ch in title.chars() {
        match ch {
            '【' | '[' | '（' | '(' => {
                depth += 1;
                out.push(' ');
            }
            '】' | ']' | '）' | ')' => {
                depth = depth.saturating_sub(1);
                out.push(' ');
            }
            _ if depth == 0 => out.push(ch),
            _ => {}
        }
    }
    out
}

fn remove_noise_words(text: &str) -> String {
    let mut out = text.to_string();
    for noise in [
        "在百万豪装录音棚大声听",
        "百万豪装录音棚",
        "录音棚",
        "无损音质",
        "高音质",
        "滚动歌词",
        "动态歌词",
        "歌词版",
        "沉浸式",
        "纯享版",
        "完整版",
        "官方版",
        "仙剑奇侠传3插曲",
        "仙剑奇侠传插曲",
        "母带版",
        "Hi-Res",
        "Hi-res",
        "HI-RES",
        "FLAC",
    ] {
        out = out.replace(noise, " ");
    }
    out
}

fn cut_at_noise_marker(text: &str) -> String {
    let lower = text.to_lowercase();
    // All markers are ASCII in the lower-cased copy, so byte offsets line up
    // with `text` as long as lower-casing did not change byte lengths; guard by
    // slicing `text` via char indices computed on lowercase prefix length.
    let mut cut: Option<usize> = None;
    for marker in [
        " mv", "mv.", "mv ", "official", "新专辑", "高清", "修复版", "1080p", "2160p", "720p", " 4k", "4k修复", "4k超清", " live",
        "演唱会", "现场版", "纯享", "动态歌词", "歌词版", "无损", "hi-res", "hires",
    ] {
        if let Some(idx) = lower.find(marker) {
            if idx == 0 {
                continue;
            }
            cut = Some(cut.map(|c| c.min(idx)).unwrap_or(idx));
        }
    }
    match cut {
        Some(byte_idx) => {
            // Map byte index in lowercase back to a char boundary in the original.
            let prefix_chars = lower[..byte_idx].chars().count();
            text.chars().take(prefix_chars).collect()
        }
        None => text.to_string(),
    }
}

// ───────────────────────────── LRC parsing ─────────────────────────────

/// YRC packs a line header `[start,duration]` followed by timed chunks
/// `(start,duration,flags)text`. Starts and durations are milliseconds from
/// the beginning of the recording. The third field is provider metadata and
/// does not affect the rendering timeline.
fn parse_yrc(text: &str) -> Vec<(i64, Option<i64>, Vec<LyricWord>)> {
    static TAG_RE: OnceLock<Regex> = OnceLock::new();
    let re = TAG_RE.get_or_init(|| Regex::new(r"\((-?\d+),(\d+),(\d+)\)").unwrap());
    let mut out = Vec::new();
    for raw in text.lines() {
        let line = raw.trim_matches(|c: char| c == '\u{feff}' || c == '\r' || c.is_whitespace());
        if !line.starts_with('[') {
            continue;
        }
        let Some(header_end) = line.find(']') else { continue };
        let Some((start_raw, duration_raw)) = line[1..header_end].split_once(',') else { continue };
        let (Ok(line_start), Ok(line_duration)) = (
            start_raw.trim().parse::<i64>(),
            duration_raw.trim().parse::<i64>(),
        ) else { continue };
        if line_start < 0 || line_duration < 0 {
            continue;
        }
        let body = &line[header_end + 1..];
        let caps: Vec<_> = re.captures_iter(body).collect();
        let mut words: Vec<LyricWord> = Vec::new();
        // Text between tag `i` and tag `i+1` belongs to word `i`. Strict numeric
        // tag regex ensures lyric parentheses like "(Yeah)" stay inside text.
        for (i, cap) in caps.iter().enumerate() {
            let m = cap.get(0).unwrap();
            let next_start = caps.get(i + 1).map(|c| c.get(0).unwrap().start()).unwrap_or(body.len());
            let raw_text = &body[m.end()..next_start];
            if raw_text.is_empty() {
                continue;
            }
            let (Ok(word_start), Ok(word_duration)) = (
                cap[1].trim().parse::<i64>(),
                cap[2].trim().parse::<i64>(),
            ) else { continue };
            if word_start < 0 || word_duration < 0 {
                continue;
            }
            let decoded = decode_entities(raw_text);
            if decoded.trim().is_empty() && words.is_empty() {
                continue;
            }
            words.push(LyricWord {
                start_ms: word_start,
                end_ms: word_start.saturating_add(word_duration),
                text: decoded,
            });
        }
        if let Some(first) = words.first_mut() {
            first.text = first.text.trim_start().to_string();
        }
        if let Some(last) = words.last_mut() {
            last.text = last.text.trim_end().to_string();
        }
        words.retain(|word| !word.text.is_empty());
        let display: String = words.iter().map(|word| word.text.as_str()).collect();
        if display.trim().is_empty() {
            continue;
        }
        let end = if line_duration > 0 { Some(line_start.saturating_add(line_duration)) } else { None };
        out.push((line_start, end, words));
    }
    out
}

/// Credit blocks are timed in YRC too. Only remove colon-labelled metadata
/// lines carrying a production role; ordinary lyric lines are left intact.
pub(crate) fn is_credit_line(text: &str) -> bool {
    let line = text.trim();
    if !(line.contains('：') || line.contains(':')) {
        return false;
    }
    const ROLES: [&str; 23] = [
        "版权", "作词", "作曲", "编曲", "制作", "出品", "监制", "录音", "混音",
        "母带", "和声", "吉他", "贝斯", "键盘", "弦乐", "发行", "策划", "统筹",
        "营销", "演唱", "词：", "曲：", "OP",
    ];
    ROLES.iter().any(|role| line.contains(role))
}

fn match_translation_near(
    lines: &[(i64, String)],
    used: &mut [bool],
    target_ms: i64,
    text: &str,
) -> Option<String> {
    let mut best: Option<(i64, usize)> = None;
    for (i, (t, _)) in lines.iter().enumerate() {
        if used[i] {
            continue;
        }
        let diff = (t - target_ms).abs();
        if diff <= 150 && best.map(|(bd, _)| diff < bd).unwrap_or(true) {
            best = Some((diff, i));
        }
    }
    if let Some((_, idx)) = best {
        let tx = lines[idx].1.trim().to_string();
        if !tx.is_empty() && normalize(&tx) != normalize(text) {
            used[idx] = true;
            return Some(tx);
        }
    }
    None
}

fn assemble_timed(lrc: &str, trans: &str, yrc: &str, source: &str, matched_title: &str, matched_artist: &str) -> Option<LyricsResult> {
    let timed = parse_yrc(yrc);
    if timed.is_empty() {
        return assemble(lrc, trans, source, matched_title, matched_artist);
    }
    let trans_lines = parse_lrc(trans);
    let mut used_t: Vec<bool> = vec![false; trans_lines.len()];
    let mut lines: Vec<LyricLine> = Vec::new();
    for (start, end, mut words) in timed {
        let text: String = words.iter().map(|word| word.text.as_str()).collect::<String>().trim().to_string();
        if text.is_empty() || is_credit_line(&text) {
            continue;
        }
        if let Some(last) = lines.last() {
            if last.time_ms == start && last.text == text {
                continue;
            }
        }
        let translation = match_translation_near(&trans_lines, &mut used_t, start, &text);
        if words.is_empty() {
            words.push(LyricWord { start_ms: start, end_ms: end.unwrap_or(start), text: text.clone() });
        }
        words.sort_by_key(|word| word.start_ms);
        lines.push(LyricLine { time_ms: start, end_ms: end, text, translation, words, romanization: None, is_bg: None, is_duet: None });
    }
    if lines.is_empty() {
        return None;
    }
    let starts: Vec<i64> = lines.iter().map(|line| line.time_ms).collect();
    for i in 0..lines.len() {
        let next = starts[i + 1..].iter().copied().find(|t| *t > starts[i]);
        let ceiling = next.unwrap_or(i64::MAX);
        lines[i].end_ms = lines[i].end_ms.map(|e| e.max(starts[i]).min(ceiling)).or(next);
        for word in &mut lines[i].words {
            word.start_ms = word.start_ms.clamp(starts[i], ceiling);
            word.end_ms = word.end_ms.clamp(word.start_ms, ceiling);
        }
    }
    Some(LyricsResult {
        lines,
        synced: true,
        source: source.to_string(),
        notice: None,
        matched_title: Some(matched_title.to_string()),
        matched_artist: Some(matched_artist.to_string()),
    })
}

fn assemble_qrc(
    timed: &[qrc::QrcTimedLine],
    trans: &str,
    roma: &str,
    source: &str,
    matched_title: &str,
    matched_artist: &str,
) -> Option<LyricsResult> {
    let trans_lines = parse_lrc(trans);
    let roma_lines = parse_lrc(roma);
    let mut used_t: Vec<bool> = vec![false; trans_lines.len()];
    let mut used_r: Vec<bool> = vec![false; roma_lines.len()];
    let mut lines: Vec<LyricLine> = Vec::new();

    for item in timed {
        if item.text.is_empty() || is_credit_line(&item.text) {
            continue;
        }
        if let Some(last) = lines.last() {
            if last.time_ms == item.start_ms && last.text == item.text {
                continue;
            }
        }
        let translation = match_translation_near(&trans_lines, &mut used_t, item.start_ms, &item.text);
        let romanization = match_translation_near(&roma_lines, &mut used_r, item.start_ms, &item.text);
        lines.push(LyricLine {
            time_ms: item.start_ms,
            end_ms: Some(item.end_ms),
            text: item.text.clone(),
            translation,
            words: item.words.clone(),
            romanization,
            is_bg: if item.is_bg { Some(true) } else { None },
            is_duet: None,
        });
    }
    if lines.is_empty() {
        return None;
    }
    for i in 0..lines.len() {
        let next = lines[i + 1..].iter().find(|l| l.is_bg != Some(true) && l.time_ms > lines[i].time_ms).map(|l| l.time_ms);
        if let Some(n) = next {
            let cur_end = lines[i].end_ms.unwrap_or(n);
            if cur_end > n {
                lines[i].end_ms = Some(n);
            }
            for w in &mut lines[i].words {
                if w.end_ms > n {
                    w.end_ms = n.max(w.start_ms);
                }
            }
        }
    }
    Some(LyricsResult {
        lines,
        synced: true,
        source: source.to_string(),
        notice: None,
        matched_title: Some(matched_title.to_string()),
        matched_artist: Some(matched_artist.to_string()),
    })
}

fn assemble(lrc: &str, trans: &str, source: &str, matched_title: &str, matched_artist: &str) -> Option<LyricsResult> {
    let raw = parse_lrc(lrc);
    if raw.is_empty() {
        return None;
    }
    let trans_lines = parse_lrc(trans);
    let mut used_t: Vec<bool> = vec![false; trans_lines.len()];
    let mut lines: Vec<LyricLine> = Vec::new();
    for (time, text) in raw {
        let text = text.trim().to_string();
        if text.is_empty() {
            continue;
        }
        let translation = match_translation_near(&trans_lines, &mut used_t, time, &text);
        if let Some(last) = lines.last() {
            if last.time_ms == time && last.text == text {
                continue;
            }
        }
        lines.push(LyricLine { time_ms: time, end_ms: None, text, translation, words: Vec::new(), romanization: None, is_bg: None, is_duet: None });
    }
    if lines.is_empty() {
        return None;
    }
    for i in 0..lines.len() {
        let next_time = lines[i + 1..].iter().find(|l| l.time_ms > lines[i].time_ms).map(|l| l.time_ms);
        lines[i].end_ms = next_time;
    }
    Some(LyricsResult {
        lines,
        synced: true,
        source: source.to_string(),
        notice: None,
        matched_title: Some(matched_title.to_string()),
        matched_artist: Some(matched_artist.to_string()),
    })
}

pub fn parse_lrc(text: &str) -> Vec<(i64, String)> {
    let mut out: Vec<(i64, String)> = Vec::new();
    for raw_line in text.lines() {
        let line = raw_line
            .trim_matches(|c: char| c == '\u{feff}' || c == '\r' || c.is_whitespace());
        if line.is_empty() {
            continue;
        }
        let mut rest = line;
        let mut times: Vec<i64> = Vec::new();
        while rest.starts_with('[') {
            let Some(end) = rest.find(']') else { break };
            let tag = &rest[1..end];
            match parse_time_tag(tag) {
                Some(ms) => {
                    times.push(ms);
                    rest = &rest[end + 1..];
                }
                None => {
                    times.clear();
                    break;
                }
            }
        }
        if times.is_empty() {
            continue;
        }
        let text = rest.trim().to_string();
        if text.is_empty() {
            continue;
        }
        for t in times {
            out.push((t, text.clone()));
        }
    }
    out.sort_by_key(|(t, _)| *t);
    out
}

fn parse_time_tag(tag: &str) -> Option<i64> {
    let tag = tag.trim();
    if tag.is_empty() {
        return None;
    }
    let (main, frac) = match tag.split_once('.') {
        Some((a, b)) => (a, b),
        None => {
            // Legacy `[mm:ss:xx]` form (third colon-separated field is centiseconds).
            let parts: Vec<&str> = tag.split(':').collect();
            if parts.len() == 3
                && parts[0].chars().all(|c| c.is_ascii_digit())
                && parts[1].chars().all(|c| c.is_ascii_digit())
                && parts[2].chars().all(|c| c.is_ascii_digit())
                && parts[2].len() <= 3
            {
                return parse_clock(parts[0], parts[1], parts[2]);
            }
            (tag, "")
        }
    };
    let parts: Vec<&str> = main.split(':').collect();
    match parts.len() {
        2 => parse_clock(parts[0], parts[1], frac),
        3 => {
            let h: i64 = parts[0].trim().parse().ok()?;
            let m: i64 = parts[1].trim().parse().ok()?;
            let s: i64 = parts[2].trim().parse().ok()?;
            Some(((h * 60 + m) * 60 + s) * 1000 + fraction_ms(frac)?)
        }
        _ => None,
    }
}

fn parse_clock(minutes: &str, seconds: &str, frac: &str) -> Option<i64> {
    let m: i64 = minutes.trim().parse().ok()?;
    let s: i64 = seconds.trim().parse().ok()?;
    if m < 0 || s < 0 {
        return None;
    }
    Some((m * 60 + s) * 1000 + fraction_ms(frac)?)
}

fn fraction_ms(frac: &str) -> Option<i64> {
    let digits: String = frac.chars().take_while(|c| c.is_ascii_digit()).collect();
    if digits.is_empty() {
        return Some(0);
    }
    let value: i64 = digits.parse().ok()?;
    Some(match digits.len() {
        1 => value * 100,
        2 => value * 10,
        _ => value.min(999),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_various_lrc_timestamps() {
        let lrc = "[ti:晴天]\n[ar:周杰伦]\n[00:12.34]第一句\n[00:19][00:50.50]第二句\n[01:02:03]第三句\n[01:02.345]第四句\n[00:00.00]\n";
        let parsed = parse_lrc(lrc);
        assert_eq!(
            parsed,
            vec![
                (12_340, "第一句".to_string()),
                (19_000, "第二句".to_string()),
                (50_500, "第二句".to_string()),
                (62_030, "第三句".to_string()),
                (62_345, "第四句".to_string()),
            ]
        );
    }

    #[test]
    fn assembles_translation_and_end_times() {
        let lrc = "[00:10.00]Hello\n[00:20.00]World\n";
        let trans = "[00:10.00]你好\n[00:20.00]世界\n";
        let result = assemble(lrc, trans, "test", "Hello", "Singer").unwrap();
        assert_eq!(result.lines.len(), 2);
        assert_eq!(result.lines[0].end_ms, Some(20_000));
        assert_eq!(result.lines[0].translation.as_deref(), Some("你好"));
        assert_eq!(result.lines[1].end_ms, None);
    }

    #[test]
    fn parses_yrc_into_absolute_word_ranges() {
        let yrc = "{\"t\":0,\"c\":[]}\n[1000,3000](1000,800,0)Hello (1800,900,0)world\n[5000,1000](5000,300,0)再(5300,700,0)见\n";
        let parsed = parse_yrc(yrc);
        assert_eq!(parsed.len(), 2);
        let (start, end, words) = &parsed[0];
        assert_eq!((*start, *end), (1000, Some(4000)));
        assert_eq!(words[0], LyricWord { start_ms: 1000, end_ms: 1800, text: "Hello ".into() });
        assert_eq!(words[1], LyricWord { start_ms: 1800, end_ms: 2700, text: "world".into() });
        assert_eq!(parsed[1].2.iter().map(|w| w.text.as_str()).collect::<String>(), "再见");
    }

    #[test]
    fn timed_assembly_matches_translation_and_drops_credit_blocks() {
        let yrc = "[0,700](0,250,0)作词(250,450,0): 某人\n[1000,3000](1000,800,0)Hello (1800,900,0)world\n[5000,1000](5000,300,0)再(5300,700,0)见\n";
        let lrc = "[00:01.00]Hello world\n[00:05.00]再见\n";
        let trans = "[00:01.00]你好，世界\n[00:05.00]再见\n";
        let result = assemble_timed(lrc, trans, yrc, "test", "Hello", "Singer").unwrap();
        assert_eq!(result.lines.len(), 2);
        assert_eq!(result.lines[0].text, "Hello world");
        assert_eq!(result.lines[0].translation.as_deref(), Some("你好，世界"));
        assert_eq!(result.lines[0].words.len(), 2);
        assert_eq!(result.lines[0].end_ms, Some(4000));
        assert_eq!(result.lines[1].translation, None);
        // Without YRC the same LRC assembly must remain line-only.
        let plain = assemble_timed(lrc, trans, "", "test", "Hello", "Singer").unwrap();
        assert!(plain.lines.iter().all(|line| line.words.is_empty()));
    }

    #[test]
    fn yrc_keeps_parenthesized_lyric_text() {
        let yrc = "[0,2000](0,600,0)Before (600,600,0)middle(1200,800,0) after (in chorus)";
        let parsed = parse_yrc(yrc);
        assert_eq!(parsed.len(), 1);
        let joined: String = parsed[0].2.iter().map(|w| w.text.as_str()).collect();
        assert!(joined.contains("(in chorus)"), "got: {joined}");
    }

    #[test]
    fn qrc_assembly_includes_roman_and_translation_without_reuse() {
        let qrc_plain = "[1000,2000]晴(1000,600)天(1600,600)\n[4000,2000]世(4000,600)界(4600,600)";
        let timed = crate::qrc::parse_qrc(qrc_plain);
        let trans = "[00:01.00]Sky\n[00:04.00]World";
        let roma = "[00:01.00]qing tian\n[00:04.00]shi jie";
        let r = assemble_qrc(&timed, trans, roma, "QQ逐字", "晴天", "周杰伦").unwrap();
        assert_eq!(r.lines.len(), 2);
        assert_eq!(r.lines[0].translation.as_deref(), Some("Sky"));
        assert_eq!(r.lines[0].romanization.as_deref(), Some("qing tian"));
        assert_eq!(r.lines[1].romanization.as_deref(), Some("shi jie"));
    }

    #[test]
    fn clamps_word_end_to_the_next_line_on_overlap() {
        let yrc = "[1000,2000](1000,500,0)One\n[2000,2000](2000,500,0)Two\n";
        let lrc = "[00:01.00]One\n[00:02.00]Two\n";
        let result = assemble_timed(lrc, "", yrc, "test", "One", "Singer").unwrap();
        assert_eq!(result.lines[0].end_ms, Some(2000));
        assert_eq!(result.lines[0].words[0].end_ms, 1500);
        assert_eq!(result.lines[1].words[0].end_ms, 2500);
    }

    #[test]
    fn builds_clean_plan_for_noisy_bilibili_titles() {
        let make = |title: &str, artist: &str| Track {
            id: "BV1".into(),
            source: "bilibili".into(),
            title: title.into(),
            artist: artist.into(),
            album: String::new(),
            duration_ms: 270_000,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        };
        let plan = build_plan(&make("【𝐇𝐢-𝐑𝐞𝐬无损音质】｜《晴天》- 周杰伦 -‘故事的小黄花’", "VV音乐局"));
        assert_eq!(plan.song_norm, "晴天");
        assert!(plan.hint_norm.contains("周杰伦"));
        assert!(plan.queries[0].starts_with("晴天 周杰伦"));

        let plan = build_plan(&make("【4K修复】周杰伦 - 夜曲 MV 2160P修复版 新专辑《最伟大的作品》即将发行", "zyl2012"));
        assert_eq!(plan.combined_norm, "周杰伦夜曲");
        assert!(plan.queries[0].contains("周杰伦") && plan.queries[0].contains("夜曲"));

        let plan = build_plan(&make("在百万豪装录音棚大声听林俊杰《江南》【Hi-res】", "JLRS-LeoFM"));
        assert_eq!(plan.song_norm, "江南");
        assert!(plan.hint_norm.contains("林俊杰"));

        let plan = build_plan(&make("G.E.M.邓紫棋 - 光年之外MV. 1080P", "PearlGEM"));
        assert_eq!(plan.song_norm, "gem邓紫棋光年之外");
        assert!(plan.combined_norm.contains("光年之外"));
        assert!(plan.queries[0].contains("光年之外"));
    }
}

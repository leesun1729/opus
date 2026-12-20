//! Synced (LRC) lyrics lookup.
//!
//! Sources are matched by song title + artist + duration: QQ Music first (best
//! catalogue for Mandopop), NetEase Cloud Music as fallback (also provides
//! translations for many Western tracks). Both are public, unauthenticated
//! endpoints. Classic LRC supplies line onsets; NetEase's v1 endpoint can also
//! supply YRC, whose per-word timestamps drive the karaoke renderer. A track
//! without YRC keeps its classic timings (never a fabricated word split).

use std::collections::HashSet;

use reqwest::blocking::Client;
use reqwest::header::{HeaderMap, HeaderValue, ACCEPT, REFERER, USER_AGENT};
use serde_json::Value;

use crate::http::{decode_entities, UA_WEB};
use crate::model::{LyricLine, LyricWord, LyricsResult, Track};

const QQ_SEARCH: &str = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp";
const QQ_LYRIC: &str = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg";
const QQ_REFERER: &str = "https://y.qq.com/";
const QQ_LYRIC_REFERER: &str = "https://y.qq.com/portal/player.html";

const NETEASE_SEARCH: &str = "https://music.163.com/api/search/get";
const NETEASE_LYRIC: &str = "https://music.163.com/api/song/lyric/v1";
const NETEASE_REFERER: &str = "https://music.163.com/";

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
struct Plan {
    song_norm: String,
    hint_norm: String,
    /// Normalized song + hint together; keeps matching robust when a noisy
    /// title does not clearly separate artist and song.
    combined_norm: String,
    duration_ms: i64,
    variant_hint: String,
    queries: Vec<String>,
}

// ───────────────────────────── public entry ─────────────────────────────

pub fn fetch_lyrics(client: &Client, track: &Track) -> Result<LyricsResult, String> {
    let plan = build_plan(track);
    if plan.queries.is_empty() {
        return Ok(LyricsResult::empty(Some("缺少歌曲名，无法匹配歌词".into())));
    }

    let mut errors: Vec<String> = Vec::new();
    // Prefer a real word/syllable timeline. NetEase does not expose YRC for
    // every recording, so a plain NetEase result is only a fallback: a QQ
    // line-synced result is preferred over it. If both are plain, the first
    // NetEase result is returned without making the caller retry.
    let mut plain_netease: Option<LyricsResult> = None;
    match fetch_from_netease(client, &plan) {
        Ok(Some(result)) => {
            if result.lines.iter().any(|line| !line.words.is_empty()) {
                return Ok(result);
            }
            plain_netease = Some(result);
        }
        Ok(None) => {}
        Err(e) => errors.push(e),
    }
    match fetch_from_qq(client, &plan) {
        Ok(Some(result)) => return Ok(result),
        Ok(None) => {}
        Err(e) => errors.push(e),
    }
    if let Some(result) = plain_netease {
        return Ok(result);
    }
    if errors.len() == 2 {
        return Err(format!("歌词服务暂时不可用：{}", errors.join("；")));
    }
    Ok(LyricsResult::empty(Some("暂未找到这首歌的同步歌词".into())))
}

// ───────────────────────────── providers ─────────────────────────────

fn fetch_from_qq(client: &Client, plan: &Plan) -> Result<Option<LyricsResult>, String> {
    for query in plan.queries.iter().take(3) {
        let cands = qq_search(client, query)?;
        if let Some(cand) = pick_best(cands, plan) {
            let (lrc, trans) = qq_lyric(client, &cand.id)?;
            if let Some(result) = assemble(&lrc, &trans, "QQ音乐", &cand.name, &cand.artist) {
                return Ok(Some(result));
            }
        }
    }
    Ok(None)
}

fn fetch_from_netease(client: &Client, plan: &Plan) -> Result<Option<LyricsResult>, String> {
    for query in plan.queries.iter().take(3) {
        let cands = netease_search(client, query)?;
        if let Some(cand) = pick_best(cands, plan) {
            let (lrc, trans, yrc) = netease_lyric(client, &cand.id)?;
            if let Some(result) = assemble_timed(&lrc, &trans, &yrc, "网易云音乐", &cand.name, &cand.artist) {
                return Ok(Some(result));
            }
        }
    }
    Ok(None)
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

fn netease_search(client: &Client, query: &str) -> Result<Vec<Candidate>, String> {
    let resp = client
        .get(NETEASE_SEARCH)
        .query(&[("s", query), ("type", "1"), ("limit", "8"), ("offset", "0")])
        .headers(web_headers(NETEASE_REFERER))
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
            let artist = join_artists(item.get("artists"));
            let duration_ms = item.get("duration").and_then(|v| v.as_i64()).unwrap_or(0);
            if name.is_empty() {
                continue;
            }
            out.push(Candidate { id, name, artist, duration_ms });
        }
    }
    Ok(out)
}

fn netease_lyric(client: &Client, id: &str) -> Result<(String, String, String), String> {
    let resp = client
        .get(NETEASE_LYRIC)
        .query(&[
            ("id", id), ("lv", "-1"), ("kv", "-1"), ("tv", "-1"),
            ("yv", "-1"), ("ytv", "-1"), ("yrv", "-1"),
        ])
        .headers(web_headers(NETEASE_REFERER))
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

fn pick_best(candidates: Vec<Candidate>, plan: &Plan) -> Option<Candidate> {
    let mut best: Option<(Candidate, f64)> = None;
    for cand in candidates {
        let score = score_candidate(&cand, plan);
        if score > 0.0 {
            if best.as_ref().map(|(_, b)| score > *b).unwrap_or(true) {
                best = Some((cand, score));
            }
        }
    }
    best.filter(|(_, s)| *s >= SCORE_THRESHOLD).map(|(c, _)| c)
}

fn score_candidate(cand: &Candidate, plan: &Plan) -> f64 {
    let cand_name_norm = normalize(base_name(&cand.name));
    let exact_sim = name_similarity(&plan.song_norm, &cand_name_norm);
    let combined_sim = if plan.combined_norm != plan.song_norm {
        name_similarity(&plan.combined_norm, &cand_name_norm) * 0.95
    } else {
        0.0
    };
    let mut score = exact_sim.max(combined_sim);
    if score < 0.45 {
        return 0.0;
    }
    let artist_norm = normalize(&cand.artist);
    let artist_hit = (!plan.hint_norm.is_empty() && artist_matches(&artist_norm, &plan.hint_norm))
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
    let artist_generic = raw_artist.is_empty()
        || raw_artist == "未知艺人"
        || raw_artist == "未知歌手"
        || track.source == "bilibili";

    let mut song = String::new();
    let mut hint = String::new();

    if track.source == "bilibili" {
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

    let mut raw_queries: Vec<String> = Vec::new();
    if !hint.is_empty() {
        raw_queries.push(format!("{song} {hint}"));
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

    let song_for_match = if track.source == "bilibili" { song.as_str() } else { base_name(&song) };
    let song_norm = normalize(song_for_match);
    let hint_norm = normalize(&hint);
    let combined_norm = normalize(&format!("{song} {hint}"));
    Plan {
        song_norm,
        hint_norm,
        combined_norm,
        duration_ms: track.duration_ms,
        variant_hint: format!("{} {}", raw_title, raw_artist).to_lowercase(),
        queries,
    }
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
fn parse_bilibili_title(title: &str) -> Option<(String, String)> {
    let stripped = strip_decorations(title);
    let stripped = remove_noise_words(&stripped);
    let stripped = cut_at_noise_marker(&stripped);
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
        // No explicit《song》 marker: keep the cleaned phrase intact; it works
        // well both as a search query and for containment-based matching.
        Some((song, String::new()))
    }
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
        "动态歌词",
        "歌词版",
        "沉浸式",
        "纯享版",
        "完整版",
        "官方版",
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
        let mut cursor = &line[header_end + 1..];
        let mut words: Vec<LyricWord> = Vec::new();
        while let Some(open) = cursor.find('(') {
            let after_open = &cursor[open + 1..];
            let Some(close) = after_open.find(')') else { break };
            let mut fields = after_open[..close].split(',');
            let parsed = (
                fields.next().and_then(|v| v.trim().parse::<i64>().ok()),
                fields.next().and_then(|v| v.trim().parse::<i64>().ok()),
            );
            cursor = &after_open[close + 1..];
            let next = cursor.find('(').unwrap_or(cursor.len());
            let raw_text = &cursor[..next];
            cursor = &cursor[next..];
            let (Some(word_start), Some(word_duration)) = parsed else { continue };
            if word_start < 0 || word_duration < 0 || raw_text.is_empty() {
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
fn is_credit_line(text: &str) -> bool {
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

fn assemble_timed(lrc: &str, trans: &str, yrc: &str, source: &str, matched_title: &str, matched_artist: &str) -> Option<LyricsResult> {
    let timed = parse_yrc(yrc);
    if timed.is_empty() {
        return assemble(lrc, trans, source, matched_title, matched_artist);
    }
    let trans_lines = parse_lrc(trans);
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
        let translation = trans_lines
            .iter()
            .filter(|(t, _)| (t - start).abs() <= 150)
            .map(|(_, tx)| tx.trim().to_string())
            .find(|tx| !tx.is_empty() && normalize(tx) != normalize(&text));
        // A header without word chunks is still useful as a line-only entry.
        if words.is_empty() {
            words.push(LyricWord { start_ms: start, end_ms: end.unwrap_or(start), text: text.clone() });
        }
        words.sort_by_key(|word| word.start_ms);
        lines.push(LyricLine { time_ms: start, end_ms: end, text, translation, words });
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

fn assemble(lrc: &str, trans: &str, source: &str, matched_title: &str, matched_artist: &str) -> Option<LyricsResult> {
    let raw = parse_lrc(lrc);
    if raw.is_empty() {
        return None;
    }
    let trans_lines = parse_lrc(trans);
    let mut lines: Vec<LyricLine> = Vec::new();
    for (time, text) in raw {
        let text = text.trim().to_string();
        if text.is_empty() {
            continue;
        }
        let translation = trans_lines
            .iter()
            .filter(|(t, _)| (t - time).abs() <= 150)
            .map(|(_, tx)| tx.trim().to_string())
            .find(|tx| !tx.is_empty() && normalize(tx) != normalize(&text));
        if let Some(last) = lines.last() {
            if last.time_ms == time && last.text == text {
                continue;
            }
        }
        lines.push(LyricLine { time_ms: time, end_ms: None, text, translation, words: Vec::new() });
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

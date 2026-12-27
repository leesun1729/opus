use std::path::{Path, PathBuf};

use crate::adapters::bilibili::Bilibili;
use crate::adapters::lx::is_lx_platform;
use crate::adapters::music_playlists::{extract_first_url, is_short_link, platform_for_url, ExternalPlaylist, ExternalSong};
use crate::adapters::source_label;
use crate::cache::{now_millis, Cache};
use crate::metadata::probe_local;
use crate::model::{normalize_url, ImportRequest, ImportResponse, Playlist, Track};
use crate::Core;

const AUDIO_EXTS: &[&str] = &["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "mp4", "wma", "aiff", "aif"];

/// Normalize the optional import source selector (LX platforms + bilibili/local).
fn normalize_import_source(raw: Option<&str>) -> &'static str {
    match raw.map(|s| s.trim().to_lowercase()).as_deref() {
        Some("netease") | Some("wy") | Some("网易云") | Some("网易云音乐") => "netease",
        Some("qq") | Some("qq音乐") | Some("tx") => "qq",
        Some("kugou") | Some("kg") | Some("酷狗") | Some("酷狗音乐") => "kugou",
        Some("kuwo") | Some("kw") | Some("酷我") | Some("酷我音乐") => "kuwo",
        Some("migu") | Some("mg") | Some("咪咕") | Some("咪咕音乐") => "migu",
        Some("local") | Some("file") | Some("本地") => "local",
        _ => "bilibili",
    }
}

pub fn import_playlist(core: &Core, req: &ImportRequest) -> Result<ImportResponse, String> {
    let mode = req.mode.trim().to_lowercase();
    let payload = req.payload.trim();
    if payload.is_empty() {
        return Err("导入内容为空".into());
    }
    let requested_name = req
        .name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string());
    let default_source = normalize_import_source(req.source.as_deref());
    let bili = core.bilibili();
    let cache = core.cache();

    let outcome = match mode.as_str() {
        "link" => import_link(core, payload, requested_name, bili)?,
        "file" => import_file(core, payload, requested_name, default_source, bili, cache)?,
        "text" => import_text(core, payload, requested_name, default_source, bili)?,
        other => return Err(format!("不支持的导入方式: {other}")),
    };

    if outcome.tracks.is_empty() {
        let detail = if outcome.missed.is_empty() {
            String::new()
        } else {
            format!("（未匹配: {}）", outcome.missed.iter().take(3).cloned().collect::<Vec<_>>().join("、"))
        };
        return Err(format!("没有导入到可用曲目{detail}"));
    }

    let note = outcome.notice.clone();
    let playlist = Playlist {
        id: String::new(),
        name: outcome.name.unwrap_or_else(|| "导入歌单".into()),
        source: outcome.source,
        tracks: outcome.tracks,
        created_at: now_millis(),
        note,
        cover_url: outcome.cover_url,
    };
    let saved = core.library_add_playlist(playlist)?;
    Ok(ImportResponse {
        playlist: saved,
        missed: outcome.missed,
        notice: outcome.notice,
    })
}

struct Outcome {
    name: Option<String>,
    source: String,
    tracks: Vec<Track>,
    missed: Vec<String>,
    notice: Option<String>,
    cover_url: Option<String>,
}

fn import_link(
    core: &Core,
    raw: &str,
    requested_name: Option<String>,
    bili: &Bilibili,
) -> Result<Outcome, String> {
    let mut input = raw.trim().to_string();

    // Pull a URL out of share text, resolve short links, and handle external
    // playlist platforms (NetEase / QQ Music / Kugou) before the native sources.
    if let Some(url) = extract_first_url(&input) {
        let lower_url = url.to_lowercase();
        let needs_resolve = is_short_link(&url) || lower_url.contains("b23.tv/");
        let mut resolved_url = url;
        if needs_resolve {
            if let Ok(resolved) = core.resolve_short_link(&resolved_url) {
                resolved_url = resolved;
            }
        }
        if platform_for_url(&resolved_url).is_some() {
            let playlist = core.music_playlists().fetch(&resolved_url)?;
            return import_external_playlist(core, playlist, requested_name, bili);
        }
        input = resolved_url;
    }
    let lower = input.to_lowercase();

    // 1) Plain numeric id → Bilibili favorites / folder.
    if input.chars().all(|c| c.is_ascii_digit()) && input.len() >= 6 {
        let fav = bili.favorites(&input)?;
        let notice = bilibili_fav_notice(&fav, &input);
        return Ok(Outcome {
            name: Some(requested_name.unwrap_or(fav.title)),
            source: "bilibili".into(),
            tracks: fav.tracks,
            missed: Vec::new(),
            notice: Some(notice),
            cover_url: None,
        });
    }

    // 2) Bilibili favorites (favlist?fid=..., medialist/detail/ml..., /list/ml...).
    if lower.contains("favlist") || lower.contains("fid=") || lower.contains("medialist/") || lower.contains("list/ml") {
        let fid = extract_fid(&input).ok_or("未能从链接中识别 B站收藏夹 ID（fid / ml 编号）")?;
        let fav = bili.favorites(&fid)?;
        let notice = bilibili_fav_notice(&fav, &fid);
        return Ok(Outcome {
            name: Some(requested_name.unwrap_or(fav.title)),
            source: "bilibili".into(),
            tracks: fav.tracks,
            missed: Vec::new(),
            notice: Some(notice),
            cover_url: None,
        });
    }

    // 3) Bilibili video (one or multiple parts).
    if let Some(bvid) = extract_bvid(&input) {
        let (info, tracks) = bili.video_tracks(&bvid)?;
        let notice = format!("B站视频《{}》共拆分为 {} 首分P", info.title, tracks.len());
        return Ok(Outcome {
            name: Some(requested_name.unwrap_or(info.title)),
            source: "bilibili".into(),
            tracks,
            missed: Vec::new(),
            notice: Some(notice),
            cover_url: None,
        });
    }

    Err("无法识别该链接，请检查分享链接格式或导入本地 M3U / JSON 歌单文件".into())
}

fn bilibili_fav_notice(fav: &crate::adapters::bilibili::BilibiliFavorites, _fid: &str) -> String {
    let mut parts = vec![format!("已导入歌单《{}》", fav.title)];
    if fav.total_media_count > 0 {
        parts.push(format!("共识别 {} 个条目", fav.total_media_count));
    }
    parts.push(format!("导入 {} 首可播曲目", fav.tracks.len()));
    if fav.skipped_items > 0 {
        parts.push(format!("已自动跳过 {} 个不可用条目", fav.skipped_items));
    }
    parts.join("；")
}

// ───────────────────────────── External playlist mapping ─────────────────────────────

/// Turn one external playlist song into a playable LX-source track. Songs
/// without a platform id are matched later via LX search / Bilibili fallback.
fn direct_external_track(platform: &str, playlist_cover: &str, song: &ExternalSong) -> Option<Track> {
    let id = song.id.trim();
    if id.is_empty() || !is_lx_platform(platform) {
        return None;
    }
    let title = song.title.trim();
    if title.is_empty() {
        return None;
    }
    let cover_url = {
        let c = song.cover_url.trim();
        if c.is_empty() {
            normalize_url(playlist_cover)
        } else {
            normalize_url(c)
        }
    };
    let extra = song
        .extra
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string());
    Some(Track {
        id: id.to_string(),
        source: platform.to_string(),
        title: title.to_string(),
        artist: song.artist.trim().to_string(),
        album: song.album.trim().to_string(),
        duration_ms: song.duration_ms,
        cover_url,
        local_path: None,
        artwork_path: None,
        preview: false,
        play_count: None,
        extra,
    })
}

/// Import an external playlist: every song with a platform id maps 1:1 onto an
/// LX-source track; anything without an id is searched on the same platform
/// first, then on Bilibili.
fn import_external_playlist(
    core: &Core,
    ext: ExternalPlaylist,
    requested_name: Option<String>,
    bili: &Bilibili,
) -> Result<Outcome, String> {
    let songs = ext.songs;
    let playlist_cover = ext.cover_url.clone();

    let mut tracks: Vec<Track> = Vec::new();
    let mut seen_keys: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut duplicates = 0usize;
    let mut missed: Vec<String> = Vec::new();
    let mut pending: Vec<&ExternalSong> = Vec::new();
    let mut seen_pending_queries: std::collections::HashSet<String> = std::collections::HashSet::new();

    for song in &songs {
        match direct_external_track(ext.platform, &playlist_cover, song) {
            Some(track) => {
                if seen_keys.insert(track.key()) {
                    tracks.push(track);
                } else {
                    duplicates += 1;
                }
            }
            None => {
                let qkey = format!("{}|{}", song.title.trim().to_lowercase(), song.artist.trim().to_lowercase());
                if seen_pending_queries.insert(qkey) {
                    pending.push(song);
                }
            }
        }
    }
    for song in pending {
        match fallback_match_song(core, ext.platform, song, bili) {
            Some(track) => {
                if seen_keys.insert(track.key()) {
                    tracks.push(track);
                } else {
                    duplicates += 1;
                }
            }
            None => missed.push(song_label(song)),
        }
    }

    let total = ext.total.max(songs.len());
    let mut parts: Vec<String> = vec![format!("已从{}《{}》读取", ext.platform_label, ext.name)];
    if total > 0 {
        parts.push(format!("平台标注 {total} 首"));
    }
    parts.push(format!("实际导入 {} 首", tracks.len()));
    if duplicates > 0 {
        parts.push(format!("合并重复 {} 首", duplicates));
    }
    if !missed.is_empty() {
        parts.push(format!("{} 首未匹配到音源", missed.len()));
    }
    if let Some(detail) = &ext.detail_note {
        if !detail.trim().is_empty() {
            parts.push(detail.trim().to_string());
        }
    } else if ext.truncated && songs.len() < MAX_EXTERNAL_TRACKS_FOR_NOTE {
        parts.push("部分条目未读取完整，可重新导入重试".into());
    }
    let notice = Some(parts.join("；"));

    let name = requested_name.or_else(|| {
        if ext.name.trim().is_empty() {
            None
        } else {
            Some(ext.name.trim().to_string())
        }
    });
    let ext_cover = normalize_url(&ext.cover_url);
    Ok(Outcome {
        name,
        source: ext.platform.to_string(),
        tracks,
        missed,
        notice,
        cover_url: (!ext_cover.is_empty()).then_some(ext_cover),
    })
}

fn fallback_match_song(core: &Core, platform: &str, song: &ExternalSong, bili: &Bilibili) -> Option<Track> {
    let query = song_query(song);
    if is_lx_platform(platform) {
        if let Ok(list) = core.search_lx(platform, &query, 5) {
            if let Some(track) = pick_best_lx(list, &song.title, song.duration_ms) {
                return Some(track);
            }
        }
    }
    for (attempt, delay_ms) in [0u64, 600, 1500].into_iter().enumerate() {
        if delay_ms > 0 {
            std::thread::sleep(std::time::Duration::from_millis(delay_ms));
        }
        match bili.search(&query, 8) {
            Ok(tracks) => {
                return pick_best_bilibili_song(tracks, &song.title, song.duration_ms);
            }
            Err(_) if attempt < 2 => continue,
            Err(_) => return None,
        }
    }
    None
}

const MAX_EXTERNAL_TRACKS_FOR_NOTE: usize = crate::adapters::music_playlists::MAX_EXTERNAL_TRACKS;

fn song_query(song: &ExternalSong) -> String {
    let title = song.title.trim();
    let artist = song.artist.trim();
    if artist.is_empty() || title.is_empty() {
        title.to_string()
    } else {
        format!("{title} {artist}")
    }
}

fn song_label(song: &ExternalSong) -> String {
    let title = song.title.trim();
    let artist = song.artist.trim();
    if artist.is_empty() {
        title.to_string()
    } else {
        format!("{title} - {artist}")
    }
}

fn is_cjk(c: char) -> bool {
    matches!(
        c as u32,
        0x3040..=0x30FF | 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xAC00..=0xD7AF | 0xF900..=0xFAFF
    )
}

/// Loose relevance check used before accepting a fallback search match, so
/// unrelated entries are reported as missed instead of silently imported.
fn title_relevant(haystack: &str, title: &str) -> bool {
    let hay = haystack.to_lowercase();
    let raw = title.to_lowercase();
    let core = raw
        .split(|c: char| matches!(c, '(' | '（' | '[' | '【' | '「' | '《'))
        .next()
        .unwrap_or("")
        .trim();
    let core = core.strip_suffix(" live").unwrap_or(core).trim();
    if core.is_empty() {
        return false;
    }
    if hay.contains(core) {
        return true;
    }
    let tokens: Vec<&str> = core
        .split(|c: char| {
            c.is_whitespace()
                || matches!(
                    c,
                    '+' | '/' | '&' | '、' | ',' | '，' | '-' | '–' | '—' | '_' | '·' | '.' | ':' | '：'
                )
        })
        .filter(|t| !t.is_empty())
        .collect();
    if tokens.iter().any(|tok| tok.chars().count() >= 2 && tok.chars().all(is_cjk)) {
        for tok in &tokens {
            let chars: Vec<char> = tok.chars().collect();
            if chars.len() < 2 || !chars.iter().all(|c| is_cjk(*c)) {
                continue;
            }
            if hay.contains(*tok) {
                return true;
            }
            // Tolerate minor title variants (e.g. 印地安 vs 印第安) via bigram coverage.
            let bigrams: Vec<String> = chars.windows(2).map(|w| w.iter().collect()).collect();
            let hits = bigrams.iter().filter(|bg| hay.contains(bg.as_str())).count();
            if !bigrams.is_empty() && hits * 5 >= bigrams.len() * 3 {
                return true;
            }
        }
    }
    let latin_hits = tokens
        .iter()
        .filter(|tok| {
            tok.chars().count() >= 3 && tok.chars().all(|c| c.is_ascii_alphanumeric()) && hay.contains(*tok)
        })
        .count();
    latin_hits >= 2 || (tokens.len() == 1 && latin_hits == 1)
}

/// Strip list markers like "1. ", "2、", "03 - " without mangling titles that
/// merely start with digits (e.g. "2002年的第一场雪").
fn clean_text_line(raw: &str) -> String {
    let line = raw.trim().trim_start_matches(['•', '·', '*']).trim();
    let mut digits = String::new();
    let mut rest = line;
    while let Some(c) = rest.chars().next() {
        if c.is_ascii_digit() {
            digits.push(c);
            rest = &rest[c.len_utf8()..];
        } else {
            break;
        }
    }
    if !digits.is_empty() && digits.len() <= 3 {
        if let Some(sep) = rest.chars().next() {
            if matches!(sep, '.' | '、' | ')' | '）' | ':' | '：' | '-') {
                let after = &rest[sep.len_utf8()..];
                let spaced = after.starts_with(char::is_whitespace);
                if spaced || matches!(sep, '、' | ')' | '）') {
                    return after.trim().to_string();
                }
            }
        }
    }
    line.to_string()
}

fn import_text(
    core: &Core,
    payload: &str,
    requested_name: Option<String>,
    source: &str,
    bili: &Bilibili,
) -> Result<Outcome, String> {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Mutex;

    let all_lines: Vec<String> = payload
        .lines()
        .map(clean_text_line)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .collect();
    if all_lines.is_empty() {
        return Err("没有可识别的歌曲行".into());
    }
    let total_lines = all_lines.len();
    let limit = crate::model::MAX_IMPORT_TRACKS;
    let lines: Vec<String> = all_lines.into_iter().take(limit).collect();
    let truncated_lines = total_lines.saturating_sub(lines.len());

    // NetEase search already enforces a >=450ms serial pacer inside LxMusic;
    // other platforms tolerate a small bounded worker pool.
    let worker_count = if source == "netease" { 1 } else { 4 };
    let results: Mutex<Vec<Option<Result<Option<Track>, String>>>> =
        Mutex::new(vec![None; lines.len()]);
    let next_idx = AtomicUsize::new(0);
    let abort = AtomicBool::new(false);
    let consecutive_errs = AtomicUsize::new(0);
    let last_error: Mutex<Option<String>> = Mutex::new(None);

    std::thread::scope(|scope| {
        for _ in 0..worker_count {
            scope.spawn(|| {
                loop {
                    if abort.load(Ordering::Relaxed) {
                        break;
                    }
                    let i = next_idx.fetch_add(1, Ordering::Relaxed);
                    if i >= lines.len() {
                        break;
                    }
                    let line = &lines[i];
                    let res = resolve_query(core, line, line, source, bili);
                    match &res {
                        Err(e) => {
                            let n = consecutive_errs.fetch_add(1, Ordering::Relaxed) + 1;
                            *last_error.lock().unwrap() = Some(e.clone());
                            if n >= 8 {
                                abort.store(true, Ordering::Relaxed);
                            }
                        }
                        Ok(_) => consecutive_errs.store(0, Ordering::Relaxed),
                    }
                    results.lock().unwrap()[i] = Some(res);
                }
            });
        }
    });

    let mut tracks: Vec<Track> = Vec::new();
    let mut seen_keys: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut missed: Vec<String> = Vec::new();
    let mut duplicates = 0usize;
    let mut unattempted = 0usize;
    let mut tried_failed = 0usize;

    for (i, slot) in results.into_inner().unwrap().into_iter().enumerate() {
        match slot {
            Some(Ok(Some(track))) => {
                if seen_keys.insert(track.key()) {
                    tracks.push(track);
                } else {
                    duplicates += 1;
                }
            }
            Some(Ok(None)) => missed.push(lines[i].clone()),
            Some(Err(_)) => {
                tried_failed += 1;
                missed.push(lines[i].clone());
            }
            None => unattempted += 1,
        }
    }

    let mut parts: Vec<String> = vec![format!("文本共 {total_lines} 行，成功导入 {} 首", tracks.len())];
    if duplicates > 0 {
        parts.push(format!("{duplicates} 行重复曲目已合并"));
    }
    if !missed.is_empty() {
        let mut m = format!("{} 行未匹配", missed.len());
        if tried_failed > 0 {
            if let Some(err) = last_error.lock().unwrap().as_ref() {
                let short: String = err.chars().take(60).collect();
                m.push_str(&format!("（其中 {tried_failed} 行请求出错：{short}）"));
            }
        }
        parts.push(m);
    }
    if unattempted > 0 {
        parts.push(format!("因连续请求受限或出错提前停止，{unattempted} 行未尝试（可稍后分批重试）"));
    }
    if truncated_lines > 0 {
        parts.push(format!("超过单次文本上限 {limit} 行，超出的 {truncated_lines} 行未导入"));
    }
    let name = requested_name.unwrap_or_else(|| {
        if source == "all" || source.is_empty() {
            "导入歌单".to_string()
        } else {
            format!("{} · 导入歌单", source_label(source))
        }
    });
    Ok(Outcome {
        name: Some(name),
        source: source.to_string(),
        tracks,
        missed,
        notice: Some(parts.join("；")),
        cover_url: None,
    })
}

fn import_file(
    core: &Core,
    payload: &str,
    requested_name: Option<String>,
    default_source: &str,
    bili: &Bilibili,
    cache: &Cache,
) -> Result<Outcome, String> {
    let path = PathBuf::from(payload);
    let meta = std::fs::metadata(&path).map_err(|e| format!("无法读取文件: {e}"))?;
    if !meta.is_file() {
        return Err("选择的是一个文件夹".into());
    }
    if meta.len() > 8 * 1024 * 1024 {
        return Err("歌单文件过大（上限 8 MB）".into());
    }
    let content = std::fs::read_to_string(&path).map_err(|e| format!("文件不是有效的 UTF-8 文本: {e}"))?;
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_lowercase();
    let base_dir = path.parent().map(|p| p.to_path_buf()).unwrap_or_else(|| PathBuf::from("."));
    let file_stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("导入歌单").to_string();

    let mut tracks: Vec<Track> = Vec::new();
    let mut seen_track_keys: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut missed: Vec<String> = Vec::new();
    let mut json_name: Option<String> = None;
    let mut json_source: Option<String> = None;

    if ext == "json" {
        let value: serde_json::Value = serde_json::from_str(&content).map_err(|e| format!("JSON 格式错误: {e}"))?;
        let (track_values, query_values): (Vec<Track>, Vec<String>) = if value.is_array() {
            match serde_json::from_value::<Vec<Track>>(value.clone()) {
                Ok(ts) => {
                    let valid: Vec<Track> = ts.into_iter().filter(|t| !t.id.is_empty() && !t.title.is_empty()).collect();
                    if !valid.is_empty() {
                        (valid, Vec::new())
                    } else {
                        (Vec::new(), string_array(&value))
                    }
                }
                Err(_) => (Vec::new(), string_array(&value)),
            }
        } else {
            json_name = value.get("name").and_then(|n| n.as_str()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
            json_source = value.get("source").and_then(|s| s.as_str()).map(|s| s.to_string());
            let tracks_val = value.get("tracks").cloned().unwrap_or(serde_json::Value::Null);
            match serde_json::from_value::<Vec<Track>>(tracks_val) {
                Ok(ts) => (ts.into_iter().filter(|t| !t.id.is_empty() && !t.title.is_empty()).collect(), Vec::new()),
                Err(_) => (Vec::new(), value.get("tracks").map(string_array).unwrap_or_default()),
            }
        };
        for t in track_values {
            if seen_track_keys.insert(t.key()) {
                tracks.push(t);
            }
        }
        let src = json_source.as_deref().unwrap_or(default_source);
        for q in query_values {
            match resolve_query(core, &q, &q, src, bili) {
                Ok(Some(t)) => {
                    if seen_track_keys.insert(t.key()) {
                        tracks.push(t);
                    }
                }
                _ => missed.push(q),
            }
        }
        let notice = missed_file_notice(missed.len(), tracks.len());
        let name = requested_name.or(json_name).unwrap_or(file_stem);
        let src = if json_source.is_some() { "json" } else { default_source }.to_string();
        return Ok(Outcome {
            name: Some(name),
            source: src,
            tracks,
            missed,
            notice,
            cover_url: None,
        });
    }

    if ext == "m3u" || ext == "m3u8" {
        let mut pending_title: Option<String> = None;
        for raw_line in content.lines() {
            let line = raw_line.trim();
            if line.is_empty() {
                continue;
            }
            if line.starts_with("#EXTINF") {
                pending_title = line.split_once(',').map(|(_, t)| t.trim().to_string());
                continue;
            }
            if line.starts_with('#') {
                continue;
            }
            let target = line.to_string();
            match resolve_file_entry(core, &target, &base_dir, default_source, bili, cache, pending_title.as_deref()) {
                Some(track) => {
                    if seen_track_keys.insert(track.key()) {
                        tracks.push(track);
                    }
                }
                None => missed.push(target),
            }
            pending_title = None;
        }
        let notice = missed_file_notice(missed.len(), tracks.len());
        let name = requested_name.unwrap_or(file_stem);
        return Ok(Outcome {
            name: Some(name),
            source: "m3u".into(),
            tracks,
            missed,
            notice,
            cover_url: None,
        });
    }

    // Plain TXT (or unknown extension): one song query / link per line.
    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        match resolve_file_entry(core, line, &base_dir, default_source, bili, cache, None) {
            Some(track) => {
                if seen_track_keys.insert(track.key()) {
                    tracks.push(track);
                }
            }
            None => missed.push(line.to_string()),
        }
    }
    let notice = missed_file_notice(missed.len(), tracks.len());
    let name = requested_name.unwrap_or(file_stem);
    Ok(Outcome {
        name: Some(name),
        source: default_source.to_string(),
        tracks,
        missed,
        notice,
        cover_url: None,
    })
}

fn missed_file_notice(missed_count: usize, imported: usize) -> Option<String> {
    if missed_count == 0 {
        None
    } else {
        Some(format!("文件内共导入 {imported} 首，另有 {missed_count} 行未匹配或路径/链接不可用（可展开下方未匹配列表查看）"))
    }
}

#[allow(clippy::too_many_arguments)]
fn resolve_file_entry(
    core: &Core,
    raw: &str,
    base_dir: &Path,
    default_source: &str,
    bili: &Bilibili,
    cache: &Cache,
    extinf_title: Option<&str>,
) -> Option<Track> {
    let entry = raw.trim();
    if entry.is_empty() {
        return None;
    }
    let lower = entry.to_lowercase();
    // Remote URLs / BV ids.
    if lower.starts_with("http://") || lower.starts_with("https://") {
        if lower.contains("bilibili.com/video/") || lower.contains("b23.tv/") || extract_bvid(entry).is_some() {
            return resolve_query(core, entry, entry, "bilibili", bili).ok().flatten();
        }
        if platform_for_url(entry).is_some() {
            if let Ok(ext) = core.music_playlists().fetch(entry) {
                if let Some(song) = ext.songs.first() {
                    if let Some(track) = direct_external_track(ext.platform, &ext.cover_url, song) {
                        return Some(apply_extinf_title(track, extinf_title));
                    }
                }
            }
        }
        return None;
    }
    if lower.starts_with("file://") {
        let p = entry.trim_start_matches("file://");
        let path = percent_decode(p);
        return probe_local(Path::new(&path), cache)
            .ok()
            .map(|t| apply_extinf_title(t, extinf_title));
    }
    if extract_bvid(entry).is_some() && !entry.contains('/') {
        return resolve_query(core, entry, entry, "bilibili", bili).ok().flatten();
    }
    // Local file path: absolute, relative to the playlist, or ~/...
    let expanded = expand_tilde(entry);
    let candidates = if Path::new(&expanded).is_absolute() {
        vec![PathBuf::from(&expanded)]
    } else {
        vec![base_dir.join(&expanded), PathBuf::from(&expanded)]
    };
    for cand in candidates {
        if cand.is_file() {
            if let Ok(t) = probe_local(&cand, cache) {
                return Some(apply_extinf_title(t, extinf_title));
            }
        }
    }
    // Looks like a local audio path that does not exist → report as missed.
    let ext = Path::new(entry).extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    if AUDIO_EXTS.contains(&ext.as_str()) || entry.contains('/') || entry.contains('\\') {
        return None;
    }
    // Otherwise treat as a song query.
    resolve_query(core, entry, entry, default_source, bili).ok().flatten()
}

fn apply_extinf_title(mut track: Track, extinf_title: Option<&str>) -> Track {
    if let Some(title) = extinf_title {
        let title = title.trim();
        if !title.is_empty() {
            let stem = Path::new(&track.id)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("");
            // Only let the M3U annotation fill in files that carry no usable tags.
            let untagged = track.title == stem || track.title == "未命名曲目" || track.artist == "未知艺人";
            if untagged {
                if let Some((artist, song)) = title.split_once(" - ") {
                    track.artist = artist.trim().to_string();
                    track.title = song.trim().to_string();
                } else {
                    track.title = title.to_string();
                }
            }
        }
    }
    track
}

fn resolve_query(
    core: &Core,
    target: &str,
    query: &str,
    source: &str,
    bili: &Bilibili,
) -> Result<Option<Track>, String> {
    let target_lower = target.to_lowercase();
    // Direct Bilibili links inside text lines.
    if let Some(bvid) = extract_bvid(target) {
        let (_, tracks) = bili.video_tracks(&bvid)?;
        return Ok(tracks.into_iter().next());
    }
    if target_lower.starts_with("http://") || target_lower.starts_with("https://") {
        return Ok(None);
    }
    let q = query.trim();
    if q.is_empty() {
        return Ok(None);
    }
    if source == "all" || source.is_empty() {
        let resp = core.search("all", q, 5)?;
        return Ok(resp.tracks.into_iter().next());
    }
    if is_lx_platform(source) {
        let tracks = core.search_lx(source, q, 5)?;
        return Ok(pick_best_lx(tracks, q, 0));
    }
    let tracks = bili.search(q, 5)?;
    Ok(pick_best_bilibili(tracks, q))
}

/// Rank LX-platform search results for a song title (optionally with a
/// duration hint). Results that are not relevant to `title` are rejected.
pub fn pick_best_lx(tracks: Vec<Track>, title: &str, duration_ms: i64) -> Option<Track> {
    if tracks.is_empty() {
        return None;
    }
    let target = title.trim().to_lowercase();
    if target.is_empty() {
        return None;
    }
    let mut scored: Vec<(i32, usize, Track)> = Vec::new();
    for (i, t) in tracks.into_iter().enumerate() {
        let hay = format!("{} {}", t.title, t.artist);
        if !title_relevant(&hay, title) {
            continue;
        }
        let name = t.title.to_lowercase();
        let mut score = 0i32;
        if name == target {
            score += 10;
        } else if name.contains(&target) || target.contains(&name) {
            score += 5;
        }
        if duration_ms > 0 && t.duration_ms > 0 {
            let diff = (t.duration_ms - duration_ms).abs();
            if diff <= 4_000 {
                score += 4;
            } else if diff <= 12_000 {
                score += 2;
            } else if diff > 45_000 {
                score -= 3;
            }
        }
        for bad in ["伴奏", "ktv", "dj", "铃声", "纯音乐", "翻唱", "remix", "片段"] {
            if name.contains(bad) && !target.contains(bad) {
                score -= 5;
            }
        }
        if t.duration_ms > 0 && t.duration_ms < 45_000 {
            score -= 4;
        }
        if t.preview {
            score -= 6;
        }
        scored.push((score, i, t));
    }
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    scored.into_iter().next().map(|(_, _, t)| t)
}

/// Build the curated LX-source playlist seeded on first launch.
pub fn curated_lx_playlist(core: &Core, queries: &[&str]) -> Option<Playlist> {
    let mut picked: Vec<Track> = Vec::new();
    std::thread::scope(|scope| {
        let handles: Vec<_> = queries
            .iter()
            .map(|q| {
                scope.spawn(move || {
                    core.search_lx("netease", q, 5)
                        .ok()
                        .and_then(|tracks| pick_best_lx(tracks, q, 0))
                })
            })
            .collect();
        for handle in handles {
            if let Ok(Some(track)) = handle.join() {
                picked.push(track);
            }
        }
    });
    picked.retain(|t| !t.title.is_empty());
    let mut seen = std::collections::HashSet::new();
    picked.retain(|t| seen.insert(t.key()));
    if picked.is_empty() {
        return None;
    }
    Some(Playlist {
        id: String::new(),
        name: "华语热歌 · 音乐源精选".into(),
        source: "netease".into(),
        tracks: picked,
        created_at: now_millis(),
        note: None,
        cover_url: None,
    })
}

/// Heuristic ranking for text-import search results: prefer normal-length songs,
/// lossless / official uploads, and discourage hour-long compilations.
pub fn pick_best_bilibili(tracks: Vec<Track>, query: &str) -> Option<Track> {
    if tracks.is_empty() {
        return None;
    }
    let lower_q = query.to_lowercase();
    let song_token = lower_q.split_whitespace().last().unwrap_or("").to_string();
    let tokens: Vec<String> = if song_token.is_empty() {
        Vec::new()
    } else {
        vec![song_token]
    };
    pick_best_scored(tracks, &tokens, "", None)
}

/// Rank Bilibili search results for a song coming from an external playlist,
/// using the original title and duration as hints.
pub fn pick_best_bilibili_song(tracks: Vec<Track>, title: &str, duration_ms: i64) -> Option<Track> {
    if tracks.is_empty() {
        return None;
    }
    // Never import an unrelated upload just because it scored well on duration.
    let tracks: Vec<Track> = tracks
        .into_iter()
        .filter(|t| title_relevant(&format!("{} {}", t.title, t.artist), title))
        .collect();
    if tracks.is_empty() {
        return None;
    }
    let lower_title = title.trim().to_lowercase();
    let tokens: Vec<String> = lower_title
        .split(|c: char| {
            c.is_whitespace()
                || matches!(
                    c,
                    '(' | ')' | '（' | '）' | '[' | ']' | '【' | '】' | '/' | '\\' | '·' | '-' | '–' | '—' | '_' | '|' | '｜' | ':' | '：' | '&' | ',' | '，' | '.' | '、'
                )
        })
        .filter(|s| s.chars().count() >= 2)
        .map(|s| s.to_string())
        .collect();
    let hint = if duration_ms > 0 { Some(duration_ms) } else { None };
    pick_best_scored(tracks, &tokens, &lower_title, hint)
}

fn pick_best_scored(
    tracks: Vec<Track>,
    title_tokens: &[String],
    full_title: &str,
    duration_hint: Option<i64>,
) -> Option<Track> {
    let mut scored: Vec<(i32, usize, Track)> = Vec::new();
    for (i, t) in tracks.into_iter().enumerate() {
        let title = t.title.to_lowercase();
        let mut score = 0i32;
        if (90_000..=420_000).contains(&t.duration_ms) {
            score += 4;
        } else if t.duration_ms > 480_000 || (t.duration_ms > 0 && t.duration_ms < 45_000) {
            score -= 5;
        } else if t.duration_ms == 0 {
            score -= 1;
        }
        for kw in ["无损", "hi-res", "hires", "高音质", "高清", "官方", "mv", "歌词", "完整版", "原版"] {
            if title.contains(kw) {
                score += 2;
                break;
            }
        }
        for bad in ["合集", "循环", "小时", "串烧", "playlist", "精选集", "催眠", "纯音乐", "伴奏", "dj版", "remix", "翻唱", " Reactions", "reaction"] {
            if title.contains(bad) {
                score -= 4;
                break;
            }
        }
        if title_tokens.iter().any(|tok| title.contains(tok.as_str())) {
            score += 1;
        }
        if !full_title.is_empty() && title.contains(full_title) {
            score += 2;
        }
        if let Some(hint) = duration_hint {
            if t.duration_ms > 0 && hint > 0 {
                let diff = (t.duration_ms - hint).abs();
                if diff <= 4_000 {
                    score += 3;
                } else if diff <= 12_000 {
                    score += 1;
                } else if diff > 45_000 {
                    score -= 2;
                }
            }
        }
        if t.preview {
            score -= 6;
        }
        scored.push((score, i, t));
    }
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    scored.into_iter().next().map(|(_, _, t)| t)
}

fn string_array(v: &serde_json::Value) -> Vec<String> {
    v.as_array()
        .map(|arr| arr.iter().filter_map(|x| x.as_str().map(|s| s.trim().to_string())).filter(|s| !s.is_empty()).collect())
        .unwrap_or_default()
}

pub fn extract_bvid(input: &str) -> Option<String> {
    static RE: std::sync::OnceLock<Option<regex::Regex>> = std::sync::OnceLock::new();
    let re = RE
        .get_or_init(|| regex::Regex::new(r"(?i)\b(BV[0-9A-Za-z]{10})\b").ok())
        .as_ref()?;
    re.captures(input).map(|c| {
        let s = c.get(1).unwrap().as_str();
        format!("BV{}", &s[2..])
    })
}

fn extract_fid(input: &str) -> Option<String> {
    static RE_FID: std::sync::OnceLock<Option<regex::Regex>> = std::sync::OnceLock::new();
    static RE_ML: std::sync::OnceLock<Option<regex::Regex>> = std::sync::OnceLock::new();
    let re_fid = RE_FID.get_or_init(|| regex::Regex::new(r"[?&]fid=(\d+)").ok());
    if let Some(re) = re_fid {
        if let Some(c) = re.captures(input) {
            return Some(c.get(1).unwrap().as_str().to_string());
        }
    }
    let re_ml = RE_ML.get_or_init(|| regex::Regex::new(r"(?i)(?:detail/ml|list/ml)(\d+)").ok());
    re_ml
        .as_ref()
        .and_then(|re| re.captures(input))
        .map(|c| c.get(1).unwrap().as_str().to_string())
}

fn expand_tilde(path: &str) -> String {
    if let Some(rest) = path.strip_prefix("~/") {
        if let Ok(home) = std::env::var("HOME") {
            return format!("{home}/{rest}");
        }
    }
    path.to_string()
}

fn percent_decode(s: &str) -> String {
    url::form_urlencoded::parse(format!("x={s}").as_bytes())
        .next()
        .map(|(_, v)| v.into_owned())
        .unwrap_or_else(|| s.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_bilibili_fav_ids_from_common_links() {
        assert_eq!(extract_fid("https://space.bilibili.com/1/favlist?fid=1305184197"), Some("1305184197".into()));
        assert_eq!(extract_fid("https://www.bilibili.com/medialist/detail/ml1305423397"), Some("1305423397".into()));
        assert_eq!(extract_fid("https://www.bilibili.com/list/ml12345678?spm_id_from=333"), Some("12345678".into()));
    }

    #[test]
    fn relevance_rejects_unrelated_fallback() {
        assert!(!title_relevant("【Live2D模型展示】社畜の深夜电台 绀野裕太", "青花瓷 (Live)"));
        assert!(!title_relevant("曹杨 Feat .派伟俊 「玩家」CD完整试听➕MV", "我要夏天 (Live)(with派伟俊)"));
        assert!(title_relevant("周杰伦《青花瓷》无损", "青花瓷 (Live)"));
        assert!(title_relevant("周杰伦《NOW YOU SEE ME》现场", "Now You See Me (Live)"));
        assert!(title_relevant("Medley 大笨钟 暗号", "大笨钟 + 暗号 + 彩虹 + 龙卷风 (Live)"));
        assert!(!title_relevant("完全无关的视频", "青花瓷"));
    }
}

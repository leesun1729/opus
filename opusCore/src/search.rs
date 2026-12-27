//! Unified aggregated search across music catalogs, Bilibili Hi-Res uploads,
//! and the AMLL curated TTML lyrics index.
//!
//! Results from every source are deduplicated into canonical tracks, enriched
//! with cross-source playback & lyrics hints (`TrackHints` inside `Track.extra`),
//! and ranked so versions with high audio quality (Lossless / Hi-Res) AND
//! curated AMLL word-by-word lyrics always surface first.

use std::collections::{HashMap, HashSet};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use crate::lyrics::{self, AmllIndexEntry};
use crate::model::{
    fold_styled_ascii, has_hires_or_lossless_tag, normalize_url, SearchResponse, Track, TrackHints,
};
use crate::Core;

const HARD_REJECT_BILI: &[&str] = &[
    "伴奏", "纯伴奏", "消音", "伴唱", "karaoke", "ktv", "卡拉ok",
    "合集", "串烧", "medley", "单曲循环", "循环播放", "循环歌曲", "循环歌单", "无限循环",
    "一小时", "1小时", "小时循环", "30分钟", "催眠",
    "教学", "教程", "乐谱", "总谱", "鼓谱", "吉他谱", "钢琴谱", "简谱", "指弹教学",
    "reaction", "音高测量", "打法", "攻略", "解说", "盘点", "排行",
];

const VARIANT_PENALTY_WORDS: &[&str] = &[
    "dj", "remix", "翻唱", "cover", "伴奏", "纯音乐", "钢琴版", "吉他版",
    "升调", "降调", "倍速", "0.8x", "0.9x", "1.2x", "1.5x", "sped up", "slowed",
    "片段", "铃声", "高潮版",
];

const LIVE_WORDS: &[&str] = &["live", "现场", "演唱会"];

const BILI_ZONE_ALBUMS: &[&str] = &[
    "音乐综合", "MV", "原创音乐", "音乐现场", "音频", "音乐", "翻唱", "演奏",
    "VOCALOID·UTAU", "音乐教学", "乐评盘点", "其他",
];

#[derive(Default)]
struct SongGroup {
    title_norm: String,
    artist_norm: String,
    qq: Option<Track>,
    netease: Option<Track>,
    kugou: Option<Track>,
    bilibili: Option<(Track, bool, i32)>, // (cleaned track, is_hires, quality_score)
    amll: Option<AmllIndexEntry>,
}

/// Run an aggregated parallel search across QQ, NetEase, Kugou, Bilibili, and
/// AMLL TTML index, deduplicating and ranking by relevance + AMLL lyrics +
/// audio quality potential.
pub fn aggregate_search(core: &Core, query: &str, limit: usize) -> Result<SearchResponse, String> {
    let raw_query = query.trim();
    let limit = limit.clamp(1, 30);
    if raw_query.is_empty() {
        return Ok(SearchResponse {
            source: "all".into(),
            query: String::new(),
            tracks: Vec::new(),
            notice: None,
        });
    }

    let clean_query = strip_quality_tokens(raw_query);
    let catalog_query = if clean_query.is_empty() { raw_query } else { clean_query.as_str() };

    let cache_key = format!("{}|{}", raw_query.to_lowercase(), limit);
    if let Some(cached) = core.cached_search(&cache_key) {
        return Ok(cached);
    }

    enum WorkerMsg {
        Qq(Result<Vec<Track>, String>),
        Netease(Result<Vec<Track>, String>),
        Kugou(Result<Vec<Track>, String>),
        Bilibili(Result<Vec<Track>, String>),
        Amll(Vec<AmllIndexEntry>),
    }

    let (tx, rx) = mpsc::channel::<WorkerMsg>();
    {
        let core = core.clone();
        let q = catalog_query.to_string();
        let tx = tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(WorkerMsg::Qq(core.search_lx("qq", &q, 20)));
        });
    }
    {
        let core = core.clone();
        let q = catalog_query.to_string();
        let tx = tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(WorkerMsg::Netease(core.search_lx("netease", &q, 20)));
        });
    }
    {
        let core = core.clone();
        let q = catalog_query.to_string();
        let tx = tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(WorkerMsg::Kugou(core.search_lx("kugou", &q, 12)));
        });
    }
    {
        let core = core.clone();
        let q = raw_query.to_string();
        let tx = tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(WorkerMsg::Bilibili(core.bilibili().search(&q, 15)));
        });
    }
    {
        let client = core.http_client().clone();
        let q = catalog_query.to_string();
        let tx = tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(WorkerMsg::Amll(lyrics::search_amll_index(&client, &q)));
        });
    }
    drop(tx);

    let mut qq_res: Option<Result<Vec<Track>, String>> = None;
    let mut ne_res: Option<Result<Vec<Track>, String>> = None;
    let mut kg_res: Option<Result<Vec<Track>, String>> = None;
    let mut bili_res: Option<Result<Vec<Track>, String>> = None;
    let mut amll_entries: Vec<AmllIndexEntry> = Vec::new();
    let mut amll_done = false;
    let mut remaining_workers = 5usize;

    // Wait for QQ + AMLL (the primary lossless + curated-lyrics pillars) before
    // applying the 2.6s soft cutoff on slower stragglers; hard cap at 3.8s.
    let soft_deadline = Instant::now() + Duration::from_millis(2600);
    let hard_deadline = Instant::now() + Duration::from_millis(3800);

    while remaining_workers > 0 {
        let has_core = qq_res.is_some()
            && amll_done
            && (qq_res.as_ref().is_some_and(|r| r.as_ref().is_ok_and(|v| !v.is_empty()))
                || ne_res.as_ref().is_some_and(|r| r.as_ref().is_ok_and(|v| !v.is_empty())));
        let deadline = if has_core { soft_deadline } else { hard_deadline };
        let wait = deadline.saturating_duration_since(Instant::now());
        if wait.is_zero() {
            break;
        }
        match rx.recv_timeout(wait) {
            Ok(WorkerMsg::Qq(r)) => {
                qq_res = Some(r);
                remaining_workers -= 1;
            }
            Ok(WorkerMsg::Netease(r)) => {
                ne_res = Some(r);
                remaining_workers -= 1;
            }
            Ok(WorkerMsg::Kugou(r)) => {
                kg_res = Some(r);
                remaining_workers -= 1;
            }
            Ok(WorkerMsg::Bilibili(r)) => {
                bili_res = Some(r);
                remaining_workers -= 1;
            }
            Ok(WorkerMsg::Amll(list)) => {
                amll_entries = list;
                amll_done = true;
                remaining_workers -= 1;
            }
            Err(_) => break,
        }
    }

    let qq_tracks = qq_res.as_ref().and_then(|r| r.as_ref().ok()).cloned().unwrap_or_default();
    let ne_tracks = ne_res.as_ref().and_then(|r| r.as_ref().ok()).cloned().unwrap_or_default();
    let kg_tracks = kg_res.as_ref().and_then(|r| r.as_ref().ok()).cloned().unwrap_or_default();
    let bili_tracks = bili_res.as_ref().and_then(|r| r.as_ref().ok()).cloned().unwrap_or_default();

    let any_ok = [&qq_res, &ne_res, &kg_res, &bili_res]
        .iter()
        .any(|r| r.as_ref().is_some_and(|res| res.is_ok()));
    if !any_ok {
        return Err("暂时无法连接搜索服务，请检查网络后重试".into());
    }

    let tracks = fuse_and_rank(
        catalog_query,
        qq_tracks,
        ne_tracks,
        kg_tracks,
        bili_tracks,
        amll_entries,
        limit,
    );

    let response = SearchResponse {
        source: "all".into(),
        query: raw_query.to_string(),
        tracks,
        notice: None,
    };
    if !response.tracks.is_empty() {
        core.store_search_cache(cache_key, response.clone());
    }
    Ok(response)
}

/// Core deduplication, cross-platform fusion, AMLL enrichment, and ranking logic.
/// Separated from network I/O so it is directly unit-testable.
pub(crate) fn fuse_and_rank(
    query: &str,
    qq_tracks: Vec<Track>,
    ne_tracks: Vec<Track>,
    kg_tracks: Vec<Track>,
    bili_tracks: Vec<Track>,
    amll_entries: Vec<AmllIndexEntry>,
    limit: usize,
) -> Vec<Track> {
    let q_lower = fold_styled_ascii(query).to_lowercase();
    let q_tokens = split_query_tokens(&q_lower);

    // Collect known canonical artist names from catalog tracks + AMLL so we can
    // disambiguate `Title - Artist` vs `Artist - Title` on Bilibili uploads.
    let mut known_artists: HashSet<String> = HashSet::new();
    for t in qq_tracks.iter().chain(ne_tracks.iter()).chain(kg_tracks.iter()) {
        for a in split_artist_parts(&t.artist) {
            let n = normalize_key(&a);
            if n.chars().count() >= 2 {
                known_artists.insert(n);
            }
        }
    }
    for e in &amll_entries {
        for a in &e.artist_names {
            let n = normalize_key(a);
            if n.chars().count() >= 2 {
                known_artists.insert(n);
            }
        }
    }

    // Build AMLL lookup indices by NCM ID, QQ ID, and (title_norm, artist_norm).
    let mut amll_by_ncm: HashMap<String, usize> = HashMap::new();
    let mut amll_by_qq: HashMap<String, usize> = HashMap::new();
    for (idx, entry) in amll_entries.iter().enumerate() {
        for id in &entry.ncm_ids {
            amll_by_ncm.entry(id.clone()).or_insert(idx);
        }
        for id in &entry.qq_ids {
            amll_by_qq.entry(id.clone()).or_insert(idx);
        }
    }

    let mut groups: Vec<SongGroup> = Vec::new();
    let mut key_to_group: HashMap<(String, String), usize> = HashMap::new();

    // Helper: insert a catalog track (QQ / NetEase / Kugou).
    let mut ingest_catalog = |platform: &str, list: Vec<Track>| {
        for mut track in list {
            track.cover_url = normalize_url(&track.cover_url);
            let t_norm = normalize_core_title(&track.title);
            if t_norm.is_empty() {
                continue;
            }
            let a_norm = primary_artist_norm(&track.artist);
            let amll_idx = match_amll_entry(
                platform,
                &track.id,
                &t_norm,
                &track.artist,
                &amll_entries,
                &amll_by_ncm,
                &amll_by_qq,
            );

            // Try matching an existing group by exact key, or via the same AMLL entry,
            // or by exact title + overlapping artist alias + close duration.
            let existing = key_to_group
                .get(&(t_norm.clone(), a_norm.clone()))
                .copied()
                .or_else(|| {
                    if let Some(ai) = amll_idx {
                        groups.iter().position(|g| {
                            g.amll.as_ref().is_some_and(|ga| {
                                ga.filename.is_some() && ga.filename == amll_entries[ai].filename
                            })
                        })
                    } else {
                        None
                    }
                })
                .or_else(|| {
                    groups.iter().position(|g| {
                        g.title_norm == t_norm
                            && artists_compatible(&g.artist_norm, &a_norm)
                            && durations_compatible(group_duration_ms(g), track.duration_ms)
                    })
                });

            let g_idx = if let Some(idx) = existing {
                idx
            } else {
                let idx = groups.len();
                groups.push(SongGroup {
                    title_norm: t_norm.clone(),
                    artist_norm: a_norm.clone(),
                    ..SongGroup::default()
                });
                key_to_group.insert((t_norm, a_norm), idx);
                idx
            };

            let g = &mut groups[g_idx];
            if g.amll.is_none() {
                if let Some(ai) = amll_idx {
                    g.amll = Some(amll_entries[ai].clone());
                }
            }
            match platform {
                "qq" => {
                    if should_replace_slot(&g.qq, &track, &q_lower) {
                        g.qq = Some(track);
                    }
                }
                "netease" => {
                    if should_replace_slot(&g.netease, &track, &q_lower) {
                        g.netease = Some(track);
                    }
                }
                "kugou" => {
                    if should_replace_slot(&g.kugou, &track, &q_lower) {
                        g.kugou = Some(track);
                    }
                }
                _ => {}
            }
        }
    };

    ingest_catalog("qq", qq_tracks);
    ingest_catalog("netease", ne_tracks);
    ingest_catalog("kugou", kg_tracks);

    // Ingest Bilibili music uploads: reject compilations/tutorials/karaoke,
    // detect Hi-Res/无损/FLAC tags, clean titles/artists, and either fuse into
    // matching catalog groups OR add as clean high-quality Bilibili tracks.
    for mut raw_bili in bili_tracks {
        if !is_valid_bili_music_track(&raw_bili, &q_lower) {
            continue;
        }
        raw_bili.cover_url = normalize_url(&raw_bili.cover_url);
        let raw_title = raw_bili.title.clone();
        let is_hires = has_hires_or_lossless_tag(&raw_title);
        let bili_q_score = score_bili_upload(&raw_bili, is_hires, &q_lower);

        let (clean_title, clean_artist) =
            clean_bili_metadata(&raw_title, &raw_bili.artist, &known_artists, &q_tokens);
        let t_norm = normalize_core_title(&clean_title);
        if t_norm.is_empty() {
            continue;
        }
        let a_norm = primary_artist_norm(&clean_artist);

        let mut cleaned = raw_bili;
        cleaned.title = clean_title;
        cleaned.artist = clean_artist;
        if BILI_ZONE_ALBUMS.contains(&cleaned.album.trim()) {
            cleaned.album.clear();
        }

        // Try fusing into an existing catalog group first.
        let target_idx = key_to_group
            .get(&(t_norm.clone(), a_norm.clone()))
            .copied()
            .or_else(|| {
                groups.iter().position(|g| {
                    let title_hit = g.title_norm == t_norm
                        || (t_norm.chars().count() >= 2
                            && g.title_norm.chars().count() >= 2
                            && (g.title_norm.contains(&t_norm) || t_norm.contains(&g.title_norm))
                            && !a_norm.is_empty()
                            && artists_compatible(&g.artist_norm, &a_norm));
                    let artist_ok = if a_norm.is_empty() {
                        !g.artist_norm.is_empty()
                            && durations_compatible(group_duration_ms(g), cleaned.duration_ms)
                    } else {
                        artists_compatible(&g.artist_norm, &a_norm)
                    };
                    title_hit && artist_ok && durations_compatible(group_duration_ms(g), cleaned.duration_ms)
                })
            });

        if let Some(idx) = target_idx {
            let g = &mut groups[idx];
            let replace = g
                .bilibili
                .as_ref()
                .map(|(_, old_hr, old_sc)| (is_hires, bili_q_score) > (*old_hr, *old_sc))
                .unwrap_or(true);
            if replace {
                g.bilibili = Some((cleaned, is_hires, bili_q_score));
            }
        } else {
            // Standalone Bilibili music upload (e.g. indie, OST, live, exclusive Hi-Res).
            // Match against AMLL index so even standalone Bilibili tracks get instant AMLL lyrics!
            let amll_idx = match_amll_entry(
                "bilibili",
                &cleaned.id,
                &t_norm,
                &cleaned.artist,
                &amll_entries,
                &amll_by_ncm,
                &amll_by_qq,
            );
            let idx = groups.len();
            groups.push(SongGroup {
                title_norm: t_norm.clone(),
                artist_norm: a_norm.clone(),
                bilibili: Some((cleaned, is_hires, bili_q_score)),
                amll: amll_idx.map(|ai| amll_entries[ai].clone()),
                ..SongGroup::default()
            });
            key_to_group.insert((t_norm, a_norm), idx);
        }
    }

    // Materialize each SongGroup into one clean, enriched Track and score it.
    let mut ranked: Vec<(i32, usize, Track)> = Vec::with_capacity(groups.len());
    for (idx, group) in groups.into_iter().enumerate() {
        let Some((track, score)) = finalize_group(group, &q_lower, &q_tokens) else {
            continue;
        };
        if score <= 0 {
            continue;
        }
        ranked.push((score, idx, track));
    }

    ranked.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    ranked.into_iter().take(limit).map(|(_, _, t)| t).collect()
}

fn finalize_group(group: SongGroup, q_lower: &str, q_tokens: &[String]) -> Option<(Track, i32)> {
    let has_amll = group.amll.is_some();
    let bili_hires = group.bilibili.as_ref().map(|(_, hr, _)| *hr).unwrap_or(false);
    let bili_bvid = group.bilibili.as_ref().map(|(t, _, _)| t.id.clone());

    // Choose optimal primary playback track:
    //   1. QQ (direct `vkeys` Hi-Res 1644kbps / FLAC 无损 931kbps)
    //   2. NetEase (direct EAPI Hi-Res/FLAC + QQ cross-source + direct AMLL/YRC)
    //   3. Kugou (full-length; if Kugou is preview-only and Bilibili has Hi-Res, prefer Bilibili)
    //   4. Bilibili (clean Hi-Res / 无损 / high-quality music upload)
    let mut primary = if let Some(qq) = group.qq.clone() {
        qq
    } else if let Some(ne) = group.netease.clone() {
        ne
    } else if let Some(kg) = group.kugou.clone() {
        if kg.preview && bili_hires {
            group.bilibili.as_ref().map(|(b, _, _)| b.clone()).unwrap_or(kg)
        } else {
            kg
        }
    } else if let Some((bili, _, _)) = group.bilibili.clone() {
        bili
    } else {
        return None;
    };

    // Merge best studio metadata (prefer official catalog title/artist/album/square cover).
    let meta_sources: Vec<&Track> = [
        group.qq.as_ref(),
        group.netease.as_ref(),
        group.kugou.as_ref(),
        group.bilibili.as_ref().map(|(t, _, _)| t),
    ]
    .into_iter()
    .flatten()
    .collect();

    if primary.album.trim().is_empty() {
        if let Some(alb) = meta_sources
            .iter()
            .map(|t| t.album.trim())
            .find(|a| !a.is_empty() && !BILI_ZONE_ALBUMS.contains(a))
        {
            primary.album = alb.to_string();
        }
    }
    if primary.artist.trim().is_empty() {
        if let Some(art) = meta_sources.iter().map(|t| t.artist.trim()).find(|a| !a.is_empty()) {
            primary.artist = art.to_string();
        }
    }
    if primary.cover_url.trim().is_empty() {
        if let Some(cov) = meta_sources.iter().map(|t| t.cover_url.trim()).find(|c| !c.is_empty()) {
            primary.cover_url = cov.to_string();
        }
    }
    if primary.duration_ms <= 0 {
        if let Some(d) = meta_sources.iter().map(|t| t.duration_ms).find(|&d| d > 0) {
            primary.duration_ms = d;
        }
    }

    // Build cross-source hints inside `primary.extra` (preserving `raw` extra).
    let mut hints = TrackHints::parse(primary.extra.as_deref());
    if let Some(qq) = &group.qq {
        hints.qq_mid = Some(qq.id.clone());
    } else if let Some(amll) = &group.amll {
        // AMLL `qqMusicIds` often contains both numeric songid and 14-char songmid.
        if let Some(mid) = amll
            .qq_ids
            .iter()
            .find(|id| id.len() >= 10 && id.chars().any(|c| c.is_ascii_alphabetic()))
        {
            hints.qq_mid = Some(mid.clone());
        }
    }
    if let Some(ne) = &group.netease {
        hints.ncm_id = Some(ne.id.clone());
    } else if let Some(amll) = &group.amll {
        if let Some(id) = amll
            .ncm_ids
            .iter()
            .find(|id| !id.is_empty() && id.chars().all(|c| c.is_ascii_digit()))
        {
            hints.ncm_id = Some(id.clone());
        }
    }
    if let Some(bvid) = bili_bvid {
        hints.bili_bvid = Some(bvid);
    }
    if bili_hires {
        hints.bili_hires = Some(true);
    }
    if let Some(amll) = &group.amll {
        hints.has_amll = Some(true);
        if let Some(file) = &amll.filename {
            hints.amll_file = Some(file.clone());
        }
    }
    if primary.source == "bilibili" {
        hints.clean_meta = Some(true);
    }
    primary.extra = hints.encode();

    // If a full-length alternative exists, do not mark the fused track as preview-only.
    let has_full_backup = group.qq.as_ref().is_some_and(|t| !t.preview)
        || group.netease.as_ref().is_some_and(|t| !t.preview)
        || group.bilibili.is_some();
    if primary.preview && has_full_backup {
        primary.preview = false;
    }

    // ── Scoring ──
    let relevance = compute_relevance(&primary, q_lower, q_tokens);
    if relevance <= 0 {
        return None;
    }
    let mut score = relevance;

    // 1. AMLL curated word-by-word lyrics priority.
    if has_amll {
        score += 42;
    }

    // 2. Audio quality potential priority (Lossless / Hi-Res first).
    let has_qq_lossless_path = hints.qq_mid.is_some();
    let has_ne_path = hints.ncm_id.is_some();
    if has_qq_lossless_path {
        score += 22;
    }
    if has_ne_path {
        score += 10;
    }
    if bili_hires {
        score += if primary.source == "bilibili" { 20 } else { 10 };
    } else if primary.source == "bilibili" {
        score -= 4;
    }

    // Multi-platform consensus (studio canonical release signal).
    let platform_count = [
        group.qq.is_some(),
        group.netease.is_some(),
        group.kugou.is_some(),
        group.bilibili.is_some(),
    ]
    .into_iter()
    .filter(|&b| b)
    .count();
    if platform_count >= 3 {
        score += 10;
    } else if platform_count == 2 {
        score += 6;
    }

    if !primary.album.trim().is_empty() {
        score += 4;
    }
    if primary.preview {
        score -= 26;
    }

    // Prefer original studio versions unless the query asks for Live / Remix / Cover.
    let title_lower = fold_styled_ascii(&primary.title).to_lowercase();
    let artist_lower = fold_styled_ascii(&primary.artist).to_lowercase();
    for bad in VARIANT_PENALTY_WORDS {
        if (title_lower.contains(bad) || artist_lower.contains(bad)) && !q_lower.contains(bad) {
            score -= 26;
            break;
        }
    }
    for spam in ["微博台", "音乐库", "电台", "搬运", "bootleg", "harddance"] {
        if (title_lower.contains(spam) || artist_lower.contains(spam)) && !q_lower.contains(spam) {
            score -= 65;
            break;
        }
    }
    for live in LIVE_WORDS {
        if title_lower.contains(live) && !q_lower.contains(live) {
            score -= 12;
            break;
        }
    }
    if primary.duration_ms > 0 && primary.duration_ms < 50_000 {
        score -= 20;
    }
    if let Some(plays) = primary.play_count {
        if plays >= 500_000 {
            score += 4;
        } else if plays >= 50_000 {
            score += 2;
        }
    }

    Some((primary, score))
}

fn compute_relevance(track: &Track, q_lower: &str, q_tokens: &[String]) -> i32 {
    let title_lower = fold_styled_ascii(&track.title).to_lowercase();
    let artist_lower = fold_styled_ascii(&track.artist).to_lowercase();
    let album_lower = fold_styled_ascii(&track.album).to_lowercase();
    let title_norm = normalize_core_title(&track.title);
    let q_norm = normalize_key(q_lower);
    let joined = format!("{title_lower} {artist_lower} {album_lower}");

    let mut score = 0i32;
    if !q_norm.is_empty() && title_norm == q_norm {
        score += 72;
    } else if !q_norm.is_empty() && normalize_key(&artist_lower) == q_norm {
        score += 46;
    } else if !q_lower.is_empty() && title_lower.contains(q_lower) {
        score += 34;
    }

    let mut matched_tokens = 0usize;
    for tok in q_tokens {
        let mut hit = false;
        if title_lower.contains(tok.as_str()) {
            score += 14;
            hit = true;
            if title_norm == normalize_key(tok) {
                score += 22;
            }
        }
        if artist_lower.contains(tok.as_str()) {
            score += 16;
            hit = true;
            if split_artist_parts(&artist_lower)
                .iter()
                .any(|a| normalize_key(a) == normalize_key(tok))
            {
                score += 12;
            }
        }
        if !hit && album_lower.contains(tok.as_str()) {
            score += 5;
            hit = true;
        }
        if hit {
            matched_tokens += 1;
        }
    }

    if !q_tokens.is_empty() && matched_tokens == q_tokens.len() {
        score += 32;
    } else if q_tokens.len() >= 2 && matched_tokens == 0 {
        return 0;
    }

    // Guard against totally unrelated results when tokens are CJK / multi-char.
    if score == 0 && !q_norm.is_empty() && normalize_key(&joined).contains(&q_norm) {
        score += 16;
    }
    score
}

fn match_amll_entry(
    platform: &str,
    id: &str,
    title_norm: &str,
    artist_raw: &str,
    entries: &[AmllIndexEntry],
    by_ncm: &HashMap<String, usize>,
    by_qq: &HashMap<String, usize>,
) -> Option<usize> {
    if platform == "netease" {
        if let Some(&idx) = by_ncm.get(id) {
            return Some(idx);
        }
    }
    if platform == "qq" {
        if let Some(&idx) = by_qq.get(id) {
            return Some(idx);
        }
    }
    if title_norm.is_empty() {
        return None;
    }
    let artist_parts: Vec<String> = split_artist_parts(artist_raw)
        .into_iter()
        .map(|a| normalize_key(&a))
        .filter(|a| !a.is_empty())
        .collect();

    for (idx, entry) in entries.iter().enumerate() {
        let title_hit = entry
            .music_names
            .iter()
            .any(|n| normalize_core_title(n) == title_norm);
        if !title_hit {
            continue;
        }
        if artist_parts.is_empty() {
            return Some(idx);
        }
        let artist_hit = entry.artist_names.iter().any(|ea| {
            let ean = normalize_key(ea);
            !ean.is_empty()
                && artist_parts
                    .iter()
                    .any(|pa| pa == &ean || pa.contains(&ean) || ean.contains(pa))
        });
        if artist_hit {
            return Some(idx);
        }
    }
    None
}

fn is_valid_bili_music_track(track: &Track, q_lower: &str) -> bool {
    let title_lower = fold_styled_ascii(&track.title).to_lowercase();
    if HARD_REJECT_BILI
        .iter()
        .any(|kw| title_lower.contains(kw) && !q_lower.contains(kw))
    {
        return false;
    }
    if track.duration_ms > 0 && (track.duration_ms < 45_000 || track.duration_ms > 720_000) {
        let allows_long = q_lower.contains("合集") || q_lower.contains("演唱会") || q_lower.contains("串烧");
        if !allows_long {
            return false;
        }
    }
    true
}

fn score_bili_upload(track: &Track, is_hires: bool, q_lower: &str) -> i32 {
    let title_lower = fold_styled_ascii(&track.title).to_lowercase();
    let mut score = 0i32;
    if is_hires {
        score += 30;
    }
    for kw in ["无损", "hi-res", "hires", "flac", "母带", "24bit", "原版", "纯享", "完整版"] {
        if title_lower.contains(kw) {
            score += 4;
        }
    }
    if matches!(track.album.trim(), "音乐综合" | "MV" | "原创音乐" | "音频" | "音乐") {
        score += 6;
    } else if matches!(track.album.trim(), "翻唱" | "演奏")
        && !q_lower.contains("翻唱")
        && !q_lower.contains("演奏")
    {
        score -= 10;
    }
    for bad in VARIANT_PENALTY_WORDS {
        if title_lower.contains(bad) && !q_lower.contains(bad) {
            score -= 14;
            break;
        }
    }
    if let Some(plays) = track.play_count {
        if plays >= 100_000 {
            score += 4;
        } else if plays >= 10_000 {
            score += 2;
        }
    }
    score
}

/// Parse noisy Bilibili upload title into clean `(song_title, artist)` for UI display
/// and cross-platform deduplication.
pub(crate) fn clean_bili_metadata(
    raw_title: &str,
    raw_author: &str,
    known_artists: &HashSet<String>,
    q_tokens: &[String],
) -> (String, String) {
    let Some((parsed_song, parsed_hint)) = lyrics::parse_bilibili_title(raw_title) else {
        return (raw_title.trim().to_string(), String::new());
    };
    if !parsed_hint.is_empty() {
        return (parsed_song, parsed_hint);
    }
    if let Some((left, right)) = lyrics::split_dash_pair(&parsed_song) {
        let ln = normalize_key(&left);
        let rn = normalize_key(&right);
        let left_is_artist = !ln.is_empty() && known_artists.contains(&ln);
        let right_is_artist = !rn.is_empty() && known_artists.contains(&rn);
        if left_is_artist && !right_is_artist {
            return (right, left);
        }
        if right_is_artist && !left_is_artist {
            return (left, right);
        }
        // Check if uploader name matches one side (official artist channel).
        let author_n = normalize_key(raw_author);
        if !author_n.is_empty() {
            if !ln.is_empty() && author_n.contains(&ln) {
                return (right, left);
            }
            if !rn.is_empty() && author_n.contains(&rn) {
                return (left, right);
            }
        }
        // Heuristic: in C-pop Bilibili uploads, "歌手 - 歌名" is slightly more common
        // when the first token matches the first query token in "Artist Song" queries,
        // while "歌名 - 歌手" happens when first token is song. Keep clean split either way.
        if q_tokens.len() >= 2 && normalize_key(&q_tokens[0]) == ln {
            return (right, left);
        }
        return (left, right);
    }
    // Check if the author is actually a known artist (e.g. official channel upload).
    let author_n = normalize_key(raw_author);
    let artist = if !author_n.is_empty() && known_artists.contains(&author_n) {
        raw_author.trim().to_string()
    } else {
        String::new()
    };
    (parsed_song, artist)
}

fn should_replace_slot(existing: &Option<Track>, candidate: &Track, q_lower: &str) -> bool {
    let Some(old) = existing else { return true };
    if old.preview && !candidate.preview {
        return true;
    }
    if !old.preview && candidate.preview {
        return false;
    }
    // Prefer studio version over live/remix when both map to the same core title.
    let old_variant = has_unrequested_variant(&old.title, q_lower);
    let new_variant = has_unrequested_variant(&candidate.title, q_lower);
    if old_variant && !new_variant {
        return true;
    }
    if !old_variant && new_variant {
        return false;
    }
    old.cover_url.trim().is_empty() && !candidate.cover_url.trim().is_empty()
}

fn has_unrequested_variant(title: &str, q_lower: &str) -> bool {
    let lower = fold_styled_ascii(title).to_lowercase();
    VARIANT_PENALTY_WORDS
        .iter()
        .chain(LIVE_WORDS.iter())
        .any(|kw| lower.contains(kw) && !q_lower.contains(kw))
}

fn group_duration_ms(g: &SongGroup) -> i64 {
    g.qq.as_ref()
        .or(g.netease.as_ref())
        .or(g.kugou.as_ref())
        .or_else(|| g.bilibili.as_ref().map(|(t, _, _)| t))
        .map(|t| t.duration_ms)
        .unwrap_or(0)
}

fn durations_compatible(a: i64, b: i64) -> bool {
    if a <= 0 || b <= 0 {
        return true;
    }
    let diff = (a - b).abs();
    diff <= 18_000 || (diff as f64 / a.max(b) as f64) <= 0.12
}

fn artists_compatible(a: &str, b: &str) -> bool {
    if a.is_empty() || b.is_empty() {
        return false;
    }
    a == b || a.contains(b) || b.contains(a)
}

fn strip_quality_tokens(query: &str) -> String {
    let folded = fold_styled_ascii(query);
    let kept: Vec<&str> = folded
        .split_whitespace()
        .filter(|tok| {
            !matches!(
                tok.to_lowercase().as_str(),
                "hi-res" | "hires" | "无损" | "无损音质" | "flac" | "母带" | "高音质" | "hifi" | "sq" | "24bit"
            )
        })
        .collect();
    kept.join(" ")
}

fn split_query_tokens(q_lower: &str) -> Vec<String> {
    q_lower
        .split(|c: char| c.is_whitespace() || matches!(c, ',' | '，' | '、' | '/' | '|' | '·' | '-' | '—'))
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect()
}

fn split_artist_parts(artist: &str) -> Vec<String> {
    let mut out = Vec::new();
    for part in artist.split(|c: char| matches!(c, '/' | '、' | ',' | '，' | '&' | ';' | '；' | '+' | '|' | '｜')) {
        let p = part.trim();
        if !p.is_empty() {
            out.push(p.to_string());
        }
    }
    out
}

fn primary_artist_norm(artist: &str) -> String {
    split_artist_parts(artist)
        .into_iter()
        .next()
        .map(|a| normalize_key(&a))
        .unwrap_or_default()
}

fn normalize_core_title(title: &str) -> String {
    let folded = fold_styled_ascii(title);
    let t = folded.trim();
    let mut end = t.len();
    for pat in [" (", "（", " - ", " – ", " — ", " [", "【"] {
        if let Some(idx) = t.find(pat) {
            if idx > 0 && idx < end {
                end = idx;
            }
        }
    }
    normalize_key(&t[..end])
}

fn normalize_key(s: &str) -> String {
    fold_styled_ascii(s)
        .chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(|c| c.to_lowercase())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mk(source: &str, id: &str, title: &str, artist: &str, album: &str, dur_s: i64) -> Track {
        Track {
            id: id.into(),
            source: source.into(),
            title: title.into(),
            artist: artist.into(),
            album: album.into(),
            duration_ms: dur_s * 1000,
            cover_url: format!("https://example.com/{id}.jpg"),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        }
    }

    #[test]
    fn fuses_multi_platform_and_bilibili_hires_with_amll_priority() {
        let qq = vec![
            mk("qq", "0039MnYb0qxYhV", "晴天", "周杰伦", "叶惠美", 269),
            mk("qq", "000Cover12345", "晴天 (翻唱版)", "某网红", "单曲", 268),
        ];
        let ne = vec![mk("netease", "186016", "晴天", "周杰伦", "叶惠美", 269)];
        let bili = vec![
            mk("bilibili", "BV1BZbSzZEGT", "【𝐇𝐢-𝐑𝐞𝐬无损音质】｜《晴天》- 周杰伦 -‘故事的小黄花’", "VV音乐局", "音乐综合", 270),
            mk("bilibili", "BV1loop12345", "【无损音质】周杰伦歌曲精选100首合集", "合集号", "音乐综合", 25142),
        ];
        let amll = vec![AmllIndexEntry {
            music_names: vec!["晴天".into()],
            artist_names: vec!["周杰伦".into()],
            ncm_ids: vec!["186016".into()],
            qq_ids: vec!["0039MnYb0qxYhV".into()],
            filename: Some("1730652389036-69615623-d1511ea9.ttml".into()),
        }];

        let results = fuse_and_rank("晴天 周杰伦", qq, ne, vec![], bili, amll, 10);
        // Compilation video rejected; duplicate QQ+NetEase+Bilibili fused into 1 entry at #1.
        assert_eq!(results.len(), 2);
        let top = &results[0];
        assert_eq!(top.title, "晴天");
        assert_eq!(top.artist, "周杰伦");
        assert_eq!(top.source, "qq");
        let hints = TrackHints::parse(top.extra.as_deref());
        assert_eq!(hints.qq_mid.as_deref(), Some("0039MnYb0qxYhV"));
        assert_eq!(hints.ncm_id.as_deref(), Some("186016"));
        assert_eq!(hints.bili_bvid.as_deref(), Some("BV1BZbSzZEGT"));
        assert_eq!(hints.bili_hires, Some(true));
        assert_eq!(hints.has_amll, Some(true));
        assert_eq!(hints.amll_file.as_deref(), Some("1730652389036-69615623-d1511ea9.ttml"));
    }

    #[test]
    fn ranks_amll_and_bilibili_hires_above_plain_uploads() {
        let bili = vec![
            mk("bilibili", "BV1plain", "偏爱 - 张芸京", "普通UP", "音乐综合", 214),
            mk("bilibili", "BV1hires", "偏爱 - 张芸京【Hi-Res无损音质】", "知己音乐", "音乐综合", 214),
        ];
        let amll = vec![AmllIndexEntry {
            music_names: vec!["偏爱".into()],
            artist_names: vec!["张芸京".into()],
            ncm_ids: vec!["29850683".into()],
            qq_ids: vec!["003xY1abcde123".into()],
            filename: Some("pianai.ttml".into()),
        }];
        let results = fuse_and_rank("偏爱 张芸京", vec![], vec![], vec![], bili, amll, 10);
        assert_eq!(results.len(), 1);
        let top = &results[0];
        assert_eq!(top.source, "bilibili");
        assert_eq!(top.id, "BV1hires");
        assert_eq!(top.title, "偏爱");
        assert_eq!(top.artist, "张芸京");
        assert!(top.album.is_empty());
        let hints = TrackHints::parse(top.extra.as_deref());
        assert_eq!(hints.bili_hires, Some(true));
        assert_eq!(hints.ncm_id.as_deref(), Some("29850683"));
        assert_eq!(hints.qq_mid.as_deref(), Some("003xY1abcde123"));
        assert_eq!(hints.amll_file.as_deref(), Some("pianai.ttml"));
        assert_eq!(hints.clean_meta, Some(true));
    }
}

//! Tiny CLI for exercising AuraCore without the macOS app.
//!
//! Usage:
//!   aura-cli --data <dir> search <bilibili|netease|qq|kugou|kuwo|migu> <query> [limit]
//!   aura-cli --data <dir> resolve <source> <id> [title] [artist] [duration_ms] [extra]
//!   aura-cli --data <dir> import <link|text|file> <payload> [name] [source]
//!   aura-cli --data <dir> library
//!   aura-cli --data <dir> queue
//!   aura-cli --data <dir> cache [stats|clear <what>]
//!   aura-cli --data <dir> bootstrap
//!   aura-cli --data <dir> warmup
//!   aura-cli --data <dir> cover <url>
//!   aura-cli --data <dir> lyrics <title> [artist] [duration_ms] [source]
//!   aura-cli --data <dir> waveform <path>

use std::path::PathBuf;

use auracore::model::*;
use auracore::Core;

fn main() {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let mut data_dir = default_data_dir();
    if args.len() >= 2 && args[0] == "--data" {
        data_dir = PathBuf::from(&args[1]);
        args.drain(0..2);
    }
    if args.is_empty() {
        eprintln!("usage: aura-cli [--data <dir>] <search|resolve|import|library|queue|cache|bootstrap|warmup|waveform|cover|lyrics> ...");
        std::process::exit(2);
    }
    let core = Core::new(data_dir);
    if let Err(e) = run(&core, &args) {
        eprintln!("error: {e}");
        std::process::exit(1);
    }
}

fn run(core: &Core, args: &[String]) -> Result<(), String> {
    let cmd = args[0].as_str();
    match cmd {
        "version" => {
            println!("opus-core {}", Core::version());
            Ok(())
        }
        "search" => {
            let source = args.get(1).cloned().unwrap_or_else(|| "bilibili".into());
            let query = args.get(2).cloned().unwrap_or_default();
            let limit: u32 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(10);
            let resp = core.search(&source, &query, limit)?;
            if let Some(n) = &resp.notice {
                eprintln!("notice: {n}");
            }
            for (i, t) in resp.tracks.iter().enumerate() {
                println!(
                    "{:>2}. [{}] {} — {} ({:.0}s) {} id={} cover={}",
                    i + 1,
                    t.source,
                    t.title,
                    t.artist,
                    t.duration_ms as f64 / 1000.0,
                    if t.preview { "PREVIEW" } else { "" },
                    t.id,
                    if t.cover_url.is_empty() { "-" } else { &t.cover_url }
                );
            }
            Ok(())
        }
        "resolve" => {
            let source = args.get(1).cloned().unwrap_or_else(|| "bilibili".into());
            let id = args.get(2).cloned().unwrap_or_default();
            let title = args.get(3).cloned().unwrap_or_default();
            let artist = args.get(4).cloned().unwrap_or_default();
            let duration_ms: i64 = args.get(5).and_then(|s| s.parse().ok()).unwrap_or(0);
            let extra = args.get(6).cloned().filter(|s| !s.trim().is_empty());
            let track = Track {
                id,
                source,
                title,
                artist,
                album: String::new(),
                duration_ms,
                cover_url: String::new(),
                local_path: None,
                artwork_path: None,
                preview: false,
                play_count: None,
                extra,
            };
            let resp = core.resolve(&track)?;
            println!("{}", serde_json::to_string_pretty(&resp).unwrap());
            eprintln!(
                "resolved: {:.1}s {} {} preview={} cached={} path={}",
                resp.duration_ms as f64 / 1000.0,
                resp.quality,
                resp.format,
                resp.preview,
                resp.cached,
                resp.local_path
            );
            Ok(())
        }
        "import" => {
            let mode = args.get(1).cloned().unwrap_or_else(|| "link".into());
            let payload = args.get(2).cloned().unwrap_or_default();
            let name = args.get(3).cloned().filter(|s| !s.trim().is_empty());
            let source = args.get(4).cloned().filter(|s| !s.trim().is_empty());
            let req = ImportRequest {
                mode,
                payload,
                source,
                name,
            };
            let resp = core.import_playlist(&req)?;
            println!("playlist: {} ({} tracks)", resp.playlist.name, resp.playlist.tracks.len());
            for (i, t) in resp.playlist.tracks.iter().enumerate() {
                println!("{:>2}. {} — {} ({:.0}s) id={}", i + 1, t.title, t.artist, t.duration_ms as f64 / 1000.0, t.id);
            }
            if !resp.missed.is_empty() {
                println!("missed ({}): {}", resp.missed.len(), resp.missed.join(" | "));
            }
            if let Some(n) = resp.notice {
                println!("notice: {n}");
            }
            Ok(())
        }
        "library" => {
            let state = core.library_state();
            println!(
                "playlists={} favorites={} recent={}",
                state.playlists.len(),
                state.favorites.len(),
                state.recent.len()
            );
            for p in &state.playlists {
                println!(" - {} [{}] {} tracks", p.name, p.source, p.tracks.len());
            }
            Ok(())
        }
        "queue" => {
            let q = core.queue_state();
            println!(
                "current={:?} index={:?} total={} shuffle={} repeat={} at_end={}",
                q.current.as_ref().map(|t| &t.title),
                q.current_index,
                q.total,
                q.shuffle,
                q.repeat_mode,
                q.at_end
            );
            for (i, t) in q.up_next.iter().enumerate() {
                println!("  up_next[{}] {} — {}", i, t.title, t.artist);
            }
            Ok(())
        }
        "cache" => {
            let sub = args.get(1).cloned().unwrap_or_else(|| "stats".into());
            let stats = if sub == "clear" {
                let what = args.get(2).cloned().unwrap_or_else(|| "all".into());
                core.cache_clear(&what)
            } else {
                core.cache_stats()
            };
            println!("{}", serde_json::to_string_pretty(&stats).unwrap());
            Ok(())
        }
        "bootstrap" => {
            let state = core.bootstrap();
            println!(
                "playlists={} favorites={} recent={}",
                state.playlists.len(),
                state.favorites.len(),
                state.recent.len()
            );
            for p in &state.playlists {
                println!(" - {} [{}] {} tracks", p.name, p.source, p.tracks.len());
                for t in p.tracks.iter().take(12) {
                    println!("     {} — {} ({:.0}s) id={}", t.title, t.artist, t.duration_ms as f64 / 1000.0, t.id);
                }
            }
            Ok(())
        }
        "warmup" => {
            let started = std::time::Instant::now();
            core.warmup()?;
            println!("warmup ok in {:.2}s", started.elapsed().as_secs_f64());
            Ok(())
        }
        "cover" => {
            let url = args.get(1).cloned().unwrap_or_default();
            let res = core.fetch_cover(&url, "")?;
            println!("{}", res.path);
            Ok(())
        }
        "lyrics" => {
            // lyrics <title> [artist] [duration_ms]
            let title = args.get(1).cloned().unwrap_or_default();
            let artist = args.get(2).cloned().unwrap_or_default();
            let duration_ms: i64 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(0);
            let source = args.get(4).cloned().unwrap_or_else(|| "cli".into());
            let track = Track {
                id: format!("cli-{title}"),
                source,
                title,
                artist,
                album: String::new(),
                duration_ms,
                cover_url: String::new(),
                local_path: None,
                artwork_path: None,
                preview: false,
                play_count: None,
                extra: None,
            };
            let res = core.fetch_lyrics(&track)?;
            println!(
                "source={} synced={} lines={} matched={} — {}",
                res.source,
                res.synced,
                res.lines.len(),
                res.matched_title.as_deref().unwrap_or("-"),
                res.matched_artist.as_deref().unwrap_or("-")
            );
            if let Some(n) = &res.notice {
                println!("notice: {n}");
            }
            for l in res.lines.iter().take(14) {
                println!(
                    "  [{:>6.2}] {}{}",
                    l.time_ms as f64 / 1000.0,
                    l.text,
                    l.translation.as_ref().map(|t| format!("  /  {t}")).unwrap_or_default()
                );
            }
            Ok(())
        }
        "waveform" => {
            let path = args.get(1).cloned().unwrap_or_default();
            let res = core.waveform(&path, None)?;
            println!("{} peaks", res.peaks.len());
            println!("{}", serde_json::to_string(&res.peaks).unwrap());
            Ok(())
        }
        "accounts" => {
            let state = core.accounts_state();
            println!("{}", serde_json::to_string_pretty(&state).unwrap());
            Ok(())
        }
        "qr-create" => {
            let platform = args.get(1).cloned().unwrap_or_else(|| "netease".into());
            let start = core.account_qr_create(&platform)?;
            println!("{}", serde_json::to_string_pretty(&start).unwrap());
            Ok(())
        }
        "discover" => {
            let feed = core.discover_home();
            println!(
                "daily={} radar={} rec_songs={} rec_playlists={} ne_playlists={} kg_playlists={}",
                feed.daily_songs.len(),
                feed.radar_songs.len(),
                feed.recommended_songs.len(),
                feed.recommended_playlists.len(),
                feed.netease_playlists.len(),
                feed.kugou_playlists.len()
            );
            for p in feed.recommended_playlists.iter().take(6) {
                println!("  [{}] {} ({}首, id={})", p.source, p.name, p.track_count, p.id);
            }
            for t in feed.recommended_songs.iter().take(6) {
                println!("  ♪ [{}] {} — {}", t.source, t.title, t.artist);
            }
            Ok(())
        }
        "remote-playlist" => {
            let source = args.get(1).cloned().unwrap_or_else(|| "netease".into());
            let id = args.get(2).cloned().unwrap_or_default();
            let detail = core.fetch_remote_playlist(&source, &id)?;
            println!(
                "playlist: [{}] {} ({} tracks)",
                detail.playlist.source,
                detail.playlist.name,
                detail.tracks.len()
            );
            for t in detail.tracks.iter().take(6) {
                println!("  ♪ {} — {} (id={})", t.title, t.artist, t.id);
            }
            Ok(())
        }
        other => Err(format!("unknown command: {other}")),
    }
}

fn default_data_dir() -> PathBuf {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    PathBuf::from(home).join("Library/Application Support/AuraMusic")
}

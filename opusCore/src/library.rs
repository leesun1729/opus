use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use crate::cache::{atomic_write, now_millis};
use crate::model::{LibraryState, Playlist, Track};

static ID_COUNTER: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
pub struct LibraryPersist {
    #[serde(default)]
    pub playlists: Vec<Playlist>,
    #[serde(default)]
    pub favorites: Vec<Track>,
    #[serde(default)]
    pub recent: Vec<Track>,
    #[serde(default)]
    pub bootstrapped: bool,
}

impl LibraryPersist {
    pub fn to_state(&self) -> LibraryState {
        LibraryState {
            playlists: self.playlists.clone(),
            favorites: self.favorites.clone(),
            recent: self.recent.clone(),
        }
    }
}

enum SaveMsg {
    Wake,
    Shutdown,
}

struct LibraryShared {
    state: Mutex<LibraryPersist>,
    file: PathBuf,
}

pub struct Library {
    shared: Arc<LibraryShared>,
    tx: Option<mpsc::Sender<SaveMsg>>,
    worker: Option<JoinHandle<()>>,
}

impl Library {
    pub fn new(data_dir: PathBuf) -> Self {
        let file = data_dir.join("library.json");
        let mut persist = std::fs::read(&file)
            .ok()
            .and_then(|d| serde_json::from_slice::<LibraryPersist>(&d).ok())
            .unwrap_or_default();
        if migrate_legacy_sources(&mut persist) {
            if let Ok(bytes) = serde_json::to_vec(&persist) {
                let _ = atomic_write(&file, &bytes);
            }
        }
        let shared = Arc::new(LibraryShared {
            state: Mutex::new(persist),
            file,
        });
        let (tx, rx) = mpsc::channel();
        let worker_shared = Arc::clone(&shared);
        let worker = std::thread::Builder::new()
            .name("library-save".into())
            .spawn(move || run_saver_loop(rx, &worker_shared))
            .ok();
        Library {
            shared,
            tx: Some(tx),
            worker,
        }
    }

    pub(crate) fn request_save(&self) {
        if let Some(tx) = &self.tx {
            let _ = tx.send(SaveMsg::Wake);
        }
    }

    /// Synchronously persist current state (used by tests and shutdown flush).
    pub fn flush(&self) {
        flush_now(&self.shared);
    }

    pub fn state(&self) -> LibraryState {
        self.shared.state.lock().unwrap().to_state()
    }

    pub fn create_playlist(&self, name: &str) -> Result<Playlist, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = Playlist {
            id: new_playlist_id(),
            name: name.to_string(),
            source: "user".into(),
            tracks: Vec::new(),
            created_at: now_millis(),
            note: None,
            cover_url: None,
        };
        guard.playlists.push(playlist.clone());
        drop(guard);
        self.request_save();
        Ok(playlist)
    }

    /// Used by importers: push a fully formed playlist and return the saved copy.
    pub fn add_playlist(&self, mut playlist: Playlist) -> Result<Playlist, String> {
        let mut guard = self.shared.state.lock().unwrap();
        if playlist.id.is_empty() {
            playlist.id = new_playlist_id();
        }
        guard.playlists.push(playlist.clone());
        let saved = playlist;
        drop(guard);
        self.request_save();
        Ok(saved)
    }

    pub fn delete_playlist(&self, id: &str) -> Result<(), String> {
        let mut guard = self.shared.state.lock().unwrap();
        let before = guard.playlists.len();
        guard.playlists.retain(|p| p.id != id);
        if guard.playlists.len() == before {
            return Err("歌单不存在".into());
        }
        drop(guard);
        self.request_save();
        Ok(())
    }

    pub fn rename_playlist(&self, id: &str, name: &str) -> Result<Playlist, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or("歌单不存在")?;
        playlist.name = name.to_string();
        let updated = playlist.clone();
        drop(guard);
        self.request_save();
        Ok(updated)
    }

    pub fn set_playlist_cover(&self, id: &str, cover_url: &str) -> Result<Playlist, String> {
        let normalized = crate::model::normalize_url(cover_url);
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or("歌单不存在")?;
        playlist.cover_url = (!normalized.is_empty()).then_some(normalized);
        let updated = playlist.clone();
        drop(guard);
        self.request_save();
        Ok(updated)
    }

    pub fn add_tracks(&self, playlist_id: &str, tracks: Vec<Track>) -> Result<Playlist, String> {
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or("歌单不存在")?;
        let mut existing: HashSet<String> = playlist.tracks.iter().map(|t| t.key()).collect();
        for t in tracks {
            if existing.insert(t.key()) {
                playlist.tracks.push(t);
            }
        }
        let updated = playlist.clone();
        drop(guard);
        self.request_save();
        Ok(updated)
    }

    pub fn remove_track(&self, playlist_id: &str, track_key: &str) -> Result<Playlist, String> {
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or("歌单不存在")?;
        if let Some(pos) = playlist.tracks.iter().position(|t| t.key() == track_key) {
            playlist.tracks.remove(pos);
        } else {
            return Err("歌单中没有这首歌曲".into());
        }
        let updated = playlist.clone();
        drop(guard);
        self.request_save();
        Ok(updated)
    }

    pub fn move_track(&self, playlist_id: &str, from: usize, to: usize) -> Result<Playlist, String> {
        let mut guard = self.shared.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or("歌单不存在")?;
        if from >= playlist.tracks.len() || to >= playlist.tracks.len() {
            return Err("无效的歌单位置".into());
        }
        let item = playlist.tracks.remove(from);
        playlist.tracks.insert(to, item);
        let updated = playlist.clone();
        drop(guard);
        self.request_save();
        Ok(updated)
    }

    pub fn toggle_favorite(&self, track: Track) -> Vec<Track> {
        let mut guard = self.shared.state.lock().unwrap();
        let key = track.key();
        if let Some(pos) = guard.favorites.iter().position(|t| t.key() == key) {
            guard.favorites.remove(pos);
        } else {
            guard.favorites.insert(0, track);
        }
        let favorites = guard.favorites.clone();
        drop(guard);
        self.request_save();
        favorites
    }

    pub fn record_play(&self, track: Track) -> Vec<Track> {
        let mut guard = self.shared.state.lock().unwrap();
        let key = track.key();
        guard.recent.retain(|t| t.key() != key);
        guard.recent.insert(0, track);
        guard.recent.truncate(40);
        let recent = guard.recent.clone();
        drop(guard);
        self.request_save();
        recent
    }

    /// Snapshot guard helpers for bootstrap (which mutates playlists directly).
    pub fn lock(&self) -> std::sync::MutexGuard<'_, LibraryPersist> {
        self.shared.state.lock().unwrap()
    }
}

impl Drop for Library {
    fn drop(&mut self) {
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(SaveMsg::Shutdown);
            drop(tx);
        }
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        } else {
            flush_now(&self.shared);
        }
    }
}

fn flush_now(shared: &LibraryShared) {
    let snapshot = shared.state.lock().unwrap().clone();
    if let Ok(bytes) = serde_json::to_vec(&snapshot) {
        let _ = atomic_write(&shared.file, &bytes);
    }
}

/// Single background writer per library. Bursts of mutations (e.g. rapid track
/// changes triggering `record_play`) coalesce into at most a few writes instead
/// of rewriting the whole `library.json` on every action on the caller thread.
fn run_saver_loop(rx: mpsc::Receiver<SaveMsg>, shared: &LibraryShared) {
    'outer: while let Ok(msg) = rx.recv() {
        match msg {
            SaveMsg::Shutdown => break 'outer,
            SaveMsg::Wake => {
                let burst_start = Instant::now();
                loop {
                    match rx.recv_timeout(Duration::from_millis(200)) {
                        Ok(SaveMsg::Wake) => {
                            if burst_start.elapsed() >= Duration::from_millis(1200) {
                                break;
                            }
                        }
                        Ok(SaveMsg::Shutdown) => break 'outer,
                        Err(mpsc::RecvTimeoutError::Timeout) => break,
                        Err(mpsc::RecvTimeoutError::Disconnected) => break 'outer,
                    }
                }
                flush_now(shared);
            }
        }
    }
    flush_now(shared);
}

fn new_playlist_id() -> String {
    let n = ID_COUNTER.fetch_add(1, Ordering::Relaxed);
    format!("pl_{:x}_{:x}", now_millis(), n)
}

fn is_legacy_track(t: &Track) -> bool {
    t.source.eq_ignore_ascii_case("douyin") || t.source.eq_ignore_ascii_case("qishui")
}

/// Drop Douyin / Qishui tracks from libraries created by older versions. If a
/// whole playlist was removed, clear `bootstrapped` so the LX-source curated
/// playlist gets seeded on the next launch.
fn migrate_legacy_sources(state: &mut LibraryPersist) -> bool {
    let mut changed = false;
    let mut removed_playlist = false;
    let mut kept: Vec<Playlist> = Vec::with_capacity(state.playlists.len());
    for mut p in std::mem::take(&mut state.playlists) {
        let legacy_source =
            p.source.eq_ignore_ascii_case("douyin") || p.source.eq_ignore_ascii_case("qishui");
        let before = p.tracks.len();
        p.tracks.retain(|t| !is_legacy_track(t));
        if p.tracks.len() != before {
            changed = true;
        }
        if legacy_source && p.tracks.is_empty() {
            removed_playlist = true;
            changed = true;
            continue;
        }
        kept.push(p);
    }
    state.playlists = kept;
    for list in [&mut state.favorites, &mut state.recent] {
        let before = list.len();
        list.retain(|t| !is_legacy_track(t));
        if list.len() != before {
            changed = true;
        }
    }
    if removed_playlist {
        state.bootstrapped = false;
    }
    changed
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(id: &str) -> Track {
        Track {
            id: id.into(),
            source: "bilibili".into(),
            title: format!("T{id}"),
            artist: "A".into(),
            album: String::new(),
            duration_ms: 0,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        }
    }

    #[test]
    fn playlist_crud_and_persistence() {
        let dir = std::env::temp_dir().join(format!("aura_lib_test_{}", now_millis()));
        let _ = std::fs::create_dir_all(&dir);
        let lib = Library::new(dir.clone());
        let created = lib.create_playlist("我的歌单").unwrap();
        let pid = created.id;
        lib.add_tracks(&pid, vec![track("1"), track("2"), track("1")]).unwrap();
        lib.move_track(&pid, 0, 1).unwrap();
        lib.remove_track(&pid, "bilibili:2").unwrap();
        lib.toggle_favorite(track("9"));
        lib.record_play(track("1"));
        let st = lib.state();
        assert_eq!(st.playlists[0].tracks.len(), 1);
        assert_eq!(st.playlists[0].tracks[0].id, "1");
        assert_eq!(st.favorites.len(), 1);
        assert_eq!(st.recent[0].id, "1");
        lib.rename_playlist(&pid, "新名字").unwrap();
        // Flush background writer before opening a second reader in-process.
        lib.flush();
        let lib2 = Library::new(dir);
        let st2 = lib2.state();
        assert_eq!(st2.playlists[0].name, "新名字");
        assert_eq!(st2.recent[0].id, "1");
        lib2.delete_playlist(&pid).unwrap();
        assert!(lib2.state().playlists.is_empty());
    }
}

use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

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

pub struct Library {
    state: Mutex<LibraryPersist>,
    file: PathBuf,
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
        Library {
            state: Mutex::new(persist),
            file,
        }
    }

    pub fn save_locked(&self, state: &LibraryPersist) {
        if let Ok(bytes) = serde_json::to_vec(state) {
            let _ = atomic_write(&self.file, &bytes);
        }
    }

    pub fn state(&self) -> LibraryState {
        self.state.lock().unwrap().to_state()
    }

    pub fn create_playlist(&self, name: &str) -> Result<LibraryState, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let mut guard = self.state.lock().unwrap();
        guard.playlists.push(Playlist {
            id: new_playlist_id(),
            name: name.to_string(),
            source: "user".into(),
            tracks: Vec::new(),
            created_at: now_millis(),
        });
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    /// Used by importers: push a fully formed playlist and return its id.
    pub fn add_playlist(&self, mut playlist: Playlist) -> Result<(LibraryState, String), String> {
        let mut guard = self.state.lock().unwrap();
        if playlist.id.is_empty() {
            playlist.id = new_playlist_id();
        }
        let id = playlist.id.clone();
        guard.playlists.push(playlist);
        self.save_locked(&guard);
        Ok((guard.to_state(), id))
    }

    pub fn delete_playlist(&self, id: &str) -> Result<LibraryState, String> {
        let mut guard = self.state.lock().unwrap();
        let before = guard.playlists.len();
        guard.playlists.retain(|p| p.id != id);
        if guard.playlists.len() == before {
            return Err("歌单不存在".into());
        }
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    pub fn rename_playlist(&self, id: &str, name: &str) -> Result<LibraryState, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("歌单名称不能为空".into());
        }
        let mut guard = self.state.lock().unwrap();
        let playlist = guard.playlists.iter_mut().find(|p| p.id == id).ok_or("歌单不存在")?;
        playlist.name = name.to_string();
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    pub fn add_tracks(&self, playlist_id: &str, tracks: Vec<Track>) -> Result<LibraryState, String> {
        let mut guard = self.state.lock().unwrap();
        let playlist = guard
            .playlists
            .iter_mut()
            .find(|p| p.id == playlist_id)
            .ok_or("歌单不存在")?;
        let mut added = 0usize;
        for t in tracks {
            if playlist.tracks.iter().any(|x| x.key() == t.key()) {
                continue;
            }
            playlist.tracks.push(t);
            added += 1;
        }
        if added == 0 && !playlist.tracks.is_empty() {
            return Ok(guard.to_state());
        }
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    pub fn remove_track(&self, playlist_id: &str, track_key: &str) -> Result<LibraryState, String> {
        let mut guard = self.state.lock().unwrap();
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
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    pub fn move_track(&self, playlist_id: &str, from: usize, to: usize) -> Result<LibraryState, String> {
        let mut guard = self.state.lock().unwrap();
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
        self.save_locked(&guard);
        Ok(guard.to_state())
    }

    pub fn toggle_favorite(&self, track: Track) -> LibraryState {
        let mut guard = self.state.lock().unwrap();
        if let Some(pos) = guard.favorites.iter().position(|t| t.key() == track.key()) {
            guard.favorites.remove(pos);
        } else {
            guard.favorites.insert(0, track);
        }
        self.save_locked(&guard);
        guard.to_state()
    }

    pub fn record_play(&self, track: Track) -> LibraryState {
        let mut guard = self.state.lock().unwrap();
        guard.recent.retain(|t| t.key() != track.key());
        guard.recent.insert(0, track);
        guard.recent.truncate(40);
        self.save_locked(&guard);
        guard.to_state()
    }

    /// Snapshot guard helpers for bootstrap (which mutates playlists directly).
    pub fn lock(&self) -> std::sync::MutexGuard<'_, LibraryPersist> {
        self.state.lock().unwrap()
    }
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
        let state = lib.create_playlist("我的歌单").unwrap();
        let pid = state.playlists[0].id.clone();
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
        let lib2 = Library::new(dir);
        let st2 = lib2.state();
        assert_eq!(st2.playlists[0].name, "新名字");
        lib2.delete_playlist(&pid).unwrap();
        assert!(lib2.state().playlists.is_empty());
    }
}

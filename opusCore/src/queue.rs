use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

use crate::cache::{atomic_write, now_millis};
use crate::model::{QueueView, Track};

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
struct QueuePersist {
    #[serde(default)]
    tracks: Vec<Track>,
    #[serde(default)]
    order: Vec<usize>,
    #[serde(default)]
    current_pos: Option<usize>,
    #[serde(default)]
    shuffle: bool,
    #[serde(default = "default_repeat")]
    repeat_mode: String,
}

fn default_repeat() -> String {
    "off".into()
}

pub struct Queue {
    state: Mutex<QueuePersist>,
    file: PathBuf,
}

impl Queue {
    pub fn new(data_dir: PathBuf) -> Self {
        let file = data_dir.join("queue.json");
        let mut persist = std::fs::read(&file)
            .ok()
            .and_then(|d| serde_json::from_slice::<QueuePersist>(&d).ok())
            .unwrap_or_default();
        if persist.repeat_mode.is_empty() {
            persist.repeat_mode = "off".into();
        }
        sanitize(&mut persist);
        Queue {
            state: Mutex::new(persist),
            file,
        }
    }

    fn save(&self, state: &QueuePersist) {
        if let Ok(bytes) = serde_json::to_vec(state) {
            let _ = atomic_write(&self.file, &bytes);
        }
    }

    fn view(persist: &QueuePersist, at_end: bool) -> QueueView {
        let current_pos = persist.current_pos.filter(|&p| p < persist.order.len());
        let current_index = current_pos.and_then(|p| persist.order.get(p).copied());
        let current = current_index.and_then(|i| persist.tracks.get(i).cloned());
        let up_start = match current_pos {
            Some(p) => p + 1,
            None => 0,
        };
        let up_next_indices: Vec<usize> = persist
            .order
            .iter()
            .skip(up_start)
            .copied()
            .filter(|&i| i < persist.tracks.len())
            .collect();
        let up_next: Vec<Track> = up_next_indices
            .iter()
            .filter_map(|&i| persist.tracks.get(i).cloned())
            .collect();
        QueueView {
            tracks: persist.tracks.clone(),
            current,
            current_index,
            up_next,
            up_next_indices,
            shuffle: persist.shuffle,
            repeat_mode: persist.repeat_mode.clone(),
            at_end,
            total: persist.tracks.len(),
        }
    }

    pub fn state(&self) -> QueueView {
        let guard = self.state.lock().unwrap();
        Self::view(&guard, false)
    }

    /// Replace the queue and start at `start_index`.
    pub fn play(&self, tracks: Vec<Track>, start_index: usize) -> Result<QueueView, String> {
        if tracks.is_empty() {
            return Err("播放列表为空".into());
        }
        let start = start_index.min(tracks.len() - 1);
        let n = tracks.len();
        let (shuffle, repeat_mode) = {
            let guard = self.state.lock().unwrap();
            (guard.shuffle, guard.repeat_mode.clone())
        };
        let mut persist = QueuePersist {
            tracks,
            order: (0..n).collect(),
            current_pos: Some(start),
            shuffle,
            repeat_mode,
        };
        if persist.shuffle {
            let mut rest: Vec<usize> = (0..n).filter(|&i| i != start).collect();
            shuffle_in_place(&mut rest);
            let mut order = vec![start];
            order.extend(rest);
            persist.order = order;
            persist.current_pos = Some(0);
        }
        let view = Self::view(&persist, false);
        self.save(&persist);
        *self.state.lock().unwrap() = persist;
        Ok(view)
    }

    pub fn enqueue(&self, track: Track) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        let new_index = guard.tracks.len();
        guard.tracks.push(track);
        guard.order.push(new_index);
        if guard.current_pos.is_none() {
            // Queue was idle: point at the first item in play order.
            guard.current_pos = Some(0);
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }

    pub fn play_next(&self, track: Track) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        let new_index = guard.tracks.len();
        guard.tracks.push(track);
        match guard.current_pos {
            Some(cp) if cp < guard.order.len() => {
                let insert_at = (cp + 1).min(guard.order.len());
                guard.order.insert(insert_at, new_index);
            }
            _ => {
                guard.order.push(new_index);
                if guard.current_pos.is_none() {
                    guard.current_pos = Some(0);
                }
            }
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }

    pub fn jump(&self, index: usize) -> Result<QueueView, String> {
        let mut guard = self.state.lock().unwrap();
        if index >= guard.tracks.len() {
            return Err("曲目不存在".into());
        }
        let pos = guard.order.iter().position(|&i| i == index);
        guard.current_pos = pos;
        let view = Self::view(&guard, false);
        self.save(&guard);
        Ok(view)
    }

    pub fn remove(&self, index: usize) -> Result<QueueView, String> {
        let mut guard = self.state.lock().unwrap();
        if index >= guard.tracks.len() {
            return Err("曲目不存在".into());
        }
        guard.tracks.remove(index);
        let removed_pos = guard.order.iter().position(|&i| i == index);
        guard.order.retain(|&i| i != index);
        for i in guard.order.iter_mut() {
            if *i > index {
                *i -= 1;
            }
        }
        if let (Some(rp), Some(cp)) = (removed_pos, guard.current_pos) {
            if rp < cp {
                guard.current_pos = Some(cp - 1);
            } else if rp == cp {
                // Current track removed: `cp` now points at the next track, or
                // becomes out of range when the last track was playing.
                if cp >= guard.order.len() {
                    guard.current_pos = None;
                }
            }
        }
        if guard.order.is_empty() {
            guard.current_pos = None;
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        Ok(view)
    }

    /// Reorder an entry inside the visible "up next" list. `from`/`to` are
    /// positions in the up-next list (0-based, excluding the current track).
    pub fn move_upcoming(&self, from: usize, to: usize) -> Result<QueueView, String> {
        let mut guard = self.state.lock().unwrap();
        let base = match guard.current_pos {
            Some(cp) => cp + 1,
            None => 0,
        };
        let up_len = guard.order.len().saturating_sub(base);
        if from >= up_len || to >= up_len {
            return Err("无效的队列位置".into());
        }
        let item = guard.order.remove(base + from);
        guard.order.insert(base + to, item);
        let view = Self::view(&guard, false);
        self.save(&guard);
        Ok(view)
    }

    /// Advance. `ended = true` means the current track finished naturally, so
    /// repeat-one applies. Returns `at_end = true` when nothing follows.
    pub fn next(&self, ended: bool) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        let Some(cp) = guard.current_pos.filter(|&p| p < guard.order.len()) else {
            return Self::view(&guard, true);
        };
        if ended && guard.repeat_mode == "one" {
            return Self::view(&guard, false);
        }
        if cp + 1 < guard.order.len() {
            guard.current_pos = Some(cp + 1);
        } else if guard.repeat_mode == "all" && !guard.order.is_empty() {
            guard.current_pos = Some(0);
        } else {
            return Self::view(&guard, true);
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }

    pub fn previous(&self) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        let Some(cp) = guard.current_pos.filter(|&p| p < guard.order.len()) else {
            return Self::view(&guard, false);
        };
        if cp > 0 {
            guard.current_pos = Some(cp - 1);
        } else if guard.repeat_mode == "all" && !guard.order.is_empty() {
            guard.current_pos = Some(guard.order.len() - 1);
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }

    pub fn set_shuffle(&self, shuffle: bool) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        if guard.shuffle == shuffle {
            return Self::view(&guard, false);
        }
        guard.shuffle = shuffle;
        let n = guard.tracks.len();
        let current_track = guard
            .current_pos
            .and_then(|p| guard.order.get(p).copied());
        if let Some(cur) = current_track {
            if shuffle {
                let mut rest: Vec<usize> = (0..n).filter(|&i| i != cur).collect();
                shuffle_in_place(&mut rest);
                let mut order = vec![cur];
                order.extend(rest);
                guard.order = order;
                guard.current_pos = Some(0);
            } else {
                guard.order = (0..n).collect();
                guard.current_pos = guard.order.iter().position(|&i| i == cur);
            }
        } else {
            let mut order: Vec<usize> = (0..n).collect();
            if shuffle {
                shuffle_in_place(&mut order);
            }
            guard.order = order;
            guard.current_pos = None;
        }
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }

    pub fn set_repeat(&self, mode: &str) -> Result<QueueView, String> {
        let mode = mode.trim().to_lowercase();
        if !matches!(mode.as_str(), "off" | "all" | "one") {
            return Err("repeat 模式只能是 off / all / one".into());
        }
        let mut guard = self.state.lock().unwrap();
        guard.repeat_mode = mode;
        let view = Self::view(&guard, false);
        self.save(&guard);
        Ok(view)
    }

    pub fn clear(&self) -> QueueView {
        let mut guard = self.state.lock().unwrap();
        let shuffle = guard.shuffle;
        let repeat = guard.repeat_mode.clone();
        *guard = QueuePersist {
            shuffle,
            repeat_mode: repeat,
            ..Default::default()
        };
        let view = Self::view(&guard, false);
        self.save(&guard);
        view
    }
}

fn sanitize(persist: &mut QueuePersist) {
    let n = persist.tracks.len();
    let mut seen = HashSet::new();
    let mut order: Vec<usize> = persist
        .order
        .iter()
        .copied()
        .filter(|&i| i < n && seen.insert(i))
        .collect();
    for i in 0..n {
        if seen.insert(i) {
            order.push(i);
        }
    }
    persist.order = order;
    if let Some(cp) = persist.current_pos {
        if cp >= persist.order.len() {
            persist.current_pos = None;
        }
    }
    if !matches!(persist.repeat_mode.as_str(), "off" | "all" | "one") {
        persist.repeat_mode = "off".into();
    }
}

fn shuffle_in_place(items: &mut [usize]) {
    // Deterministic-seed xorshift; sufficient for queue shuffle.
    let mut seed = (now_millis() as u64) ^ 0x9E37_79B9_7F4A_7C15;
    if seed == 0 {
        seed = 0x2545_F491_4F6C_DD1D;
    }
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };
    for i in (1..items.len()).rev() {
        let j = (next() as usize) % (i + 1);
        items.swap(i, j);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(id: &str) -> Track {
        Track {
            id: id.into(),
            source: "bilibili".into(),
            title: format!("Track {id}"),
            artist: "artist".into(),
            album: String::new(),
            duration_ms: 1000,
            cover_url: String::new(),
            local_path: None,
            artwork_path: None,
            preview: false,
            play_count: None,
            extra: None,
        }
    }

    fn temp_queue(name: &str) -> Queue {
        let dir = std::env::temp_dir().join(format!("aura_queue_test_{name}_{}", now_millis()));
        let _ = std::fs::create_dir_all(&dir);
        Queue::new(dir)
    }

    #[test]
    fn play_next_previous_and_repeat() {
        let q = temp_queue("basic");
        let tracks = vec![track("a"), track("b"), track("c")];
        let v = q.play(tracks, 1).unwrap();
        assert_eq!(v.current.unwrap().id, "b");
        assert_eq!(v.up_next.len(), 1);
        assert_eq!(v.up_next[0].id, "c");
        // manual next moves to c
        let v = q.next(false);
        assert_eq!(v.current.unwrap().id, "c");
        // natural end at c with repeat off
        let v = q.next(true);
        assert!(v.at_end);
        assert_eq!(v.current.unwrap().id, "c");
        // previous goes back to b
        let v = q.previous();
        assert_eq!(v.current.unwrap().id, "b");
        // repeat all wraps
        q.set_repeat("all").unwrap();
        let v = q.next(false);
        let v = q.next(true);
        assert_eq!(v.current.unwrap().id, "a");
        // repeat one keeps current on natural end
        q.set_repeat("one").unwrap();
        let v = q.next(true);
        assert_eq!(v.current.unwrap().id, "a");
        // manual next still advances with repeat one
        let v = q.next(false);
        assert_eq!(v.current.unwrap().id, "b");
    }

    #[test]
    fn play_next_inserts_after_current() {
        let q = temp_queue("playnext");
        let v = q.play(vec![track("a"), track("b")], 0).unwrap();
        assert_eq!(v.up_next.len(), 1);
        let v = q.play_next(track("x"));
        assert_eq!(v.up_next.len(), 2);
        assert_eq!(v.up_next[0].id, "x");
        assert_eq!(v.up_next[1].id, "b");
        let v = q.next(false);
        assert_eq!(v.current.unwrap().id, "x");
        let v = q.next(false);
        assert_eq!(v.current.unwrap().id, "b");
    }

    #[test]
    fn remove_and_move_upcoming() {
        let q = temp_queue("remove");
        let v = q.play(vec![track("a"), track("b"), track("c"), track("d")], 0).unwrap();
        assert_eq!(v.up_next_indices, vec![1, 2, 3]);
        let v = q.move_upcoming(2, 0).unwrap();
        assert_eq!(v.up_next_indices, vec![3, 1, 2]);
        let v = q.next(false);
        assert_eq!(v.current.unwrap().id, "d");
        let v = q.remove(3).unwrap();
        assert_eq!(v.current.unwrap().id, "b");
        assert_eq!(v.up_next.len(), 1);
        assert_eq!(v.up_next[0].id, "c");
        // removing current advances to following
        let v = q.remove(1).unwrap();
        assert_eq!(v.current.unwrap().id, "c");
        let v = q.remove(1).unwrap();
        assert!(v.current.is_none());
    }

    #[test]
    fn shuffle_keeps_current_and_covers_all() {
        let q = temp_queue("shuffle");
        let v = q.play(vec![track("a"), track("b"), track("c"), track("d")], 2).unwrap();
        assert_eq!(v.current.unwrap().id, "c");
        let v = q.set_shuffle(true);
        assert!(v.shuffle);
        assert_eq!(v.current.unwrap().id, "c");
        assert_eq!(v.current_index, Some(2));
        assert_eq!(v.up_next.len(), 3);
        let mut ids: Vec<String> = v.up_next.iter().map(|t| t.id.clone()).collect();
        ids.sort();
        assert_eq!(ids, vec!["a", "b", "d"]);
        // turning shuffle off restores list order around the same current track
        let v = q.set_shuffle(false);
        assert_eq!(v.current.unwrap().id, "c");
        let next_ids: Vec<String> = v.up_next.iter().map(|t| t.id.clone()).collect();
        assert_eq!(next_ids, vec!["d"]);
    }

    #[test]
    fn persists_to_disk() {
        let dir = std::env::temp_dir().join(format!("aura_queue_persist_{}", now_millis()));
        let _ = std::fs::create_dir_all(&dir);
        {
            let q = Queue::new(dir.clone());
            q.play(vec![track("a"), track("b")], 0).unwrap();
            q.set_repeat("all").unwrap();
            q.next(false);
        }
        let q2 = Queue::new(dir);
        let v = q2.state();
        assert_eq!(v.current.unwrap().id, "b");
        assert_eq!(v.repeat_mode, "all");
    }
}

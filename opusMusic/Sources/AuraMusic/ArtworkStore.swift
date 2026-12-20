import AppKit
import Observation
import SwiftUI

/// Loads and memoises cover art. Remote covers are fetched (with platform
/// Referer headers) and cached on disk by AuraCore, then decoded off the main thread.
@MainActor
@Observable
final class ArtworkStore {
    static let shared = ArtworkStore()

    private(set) var images: [String: NSImage] = [:]
    private var loading: Set<String> = []
    private var failed: Set<String> = []

    static func cacheKey(for track: Track) -> String {
        let fm = FileManager.default
        if let path = track.artworkPath, !path.isEmpty, fm.fileExists(atPath: path) {
            return "file:" + path
        }
        let url = track.normalizedCoverUrl
        if !url.isEmpty {
            return "url:" + url
        }
        if let path = track.artworkPath, !path.isEmpty {
            return "file:" + path
        }
        return ""
    }

    func image(for track: Track) -> NSImage? {
        images[ArtworkStore.cacheKey(for: track)]
    }

    func image(forKey key: String) -> NSImage? {
        images[key]
    }

    /// Kick off a load if needed. Safe to call from `onAppear` / `.task`.
    func load(for track: Track) {
        let key = ArtworkStore.cacheKey(for: track)
        guard !key.isEmpty, images[key] == nil, !loading.contains(key), !failed.contains(key) else { return }
        load(key: key, artworkPath: track.artworkPath ?? "", remote: track.normalizedCoverUrl)
    }

    func load(forKey key: String, artworkPath: String = "", remote: String) {
        guard !key.isEmpty, images[key] == nil, !loading.contains(key), !failed.contains(key) else { return }
        load(key: key, artworkPath: artworkPath, remote: remote)
    }

    private func load(key: String, artworkPath: String, remote: String) {
        loading.insert(key)
        Task { [key] in
            let decoded: NSImage? = await Task.detached(priority: .utility) { () -> NSImage? in
                if !artworkPathIsEmpty(artworkPath), let local = NSImage(contentsOfFile: artworkPath) {
                    return local
                }
                if !remote.isEmpty {
                    if case .success(let result) = CoreBridge.shared.fetchCover(url: remote, key: key) {
                        if let img = NSImage(contentsOfFile: result.path) {
                            return img
                        }
                    }
                }
                return nil
            }.value
            self.loading.remove(key)
            if let decoded {
                self.images[key] = decoded
            } else {
                self.failed.insert(key)
            }
        }
    }
}

private func artworkPathIsEmpty(_ s: String) -> Bool { s.isEmpty }

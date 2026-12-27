import Darwin
import Foundation
import CAuraCore

private struct Envelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
}

struct WarmupResult: Codable, Sendable {
    var warm: Bool
}

/// Thin Swift wrapper over the AuraCore C ABI. Every call is synchronous and
/// blocking; call it from a background `Task` for anything that touches the network.
final class CoreBridge: @unchecked Sendable {
    static let shared = CoreBridge()

    private let handle: OpaquePointer?

    private init() {
        let dir = CoreBridge.dataDirectory()
        handle = dir.withCString { aura_core_new($0) }
    }

    deinit {
        if let handle {
            aura_core_free(handle)
        }
    }

    static func dataDirectory() -> String {
        if let override = ProcessInfo.processInfo.environment["AURA_DATA_DIR"], !override.isEmpty {
            try? FileManager.default.createDirectory(atPath: override, withIntermediateDirectories: true)
            return override
        }
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("AuraMusic", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    // MARK: - Plumbing

    private func decode<T: Decodable>(_ type: T.Type, from raw: UnsafeMutablePointer<CChar>?) -> Result<T, CoreError> {
        guard let raw else {
            return .failure(CoreError("AuraCore 返回空指针"))
        }
        defer { aura_string_free(raw) }
        // Copy UTF-8 bytes once into Data instead of C string -> String -> Data.
        let byteCount = Int(strlen(raw))
        let data = Data(bytes: raw, count: byteCount)
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let env = try decoder.decode(Envelope<T>.self, from: data)
            if env.ok, let payload = env.data {
                return .success(payload)
            }
            return .failure(CoreError(env.error ?? "未知错误"))
        } catch {
            let text = String(cString: raw)
            let preview = String(text.prefix(160))
            return .failure(CoreError("解析核心响应失败: \(error.localizedDescription) · \(preview)"))
        }
    }

    private func call<T: Decodable>(_ body: (OpaquePointer) -> UnsafeMutablePointer<CChar>?) -> Result<T, CoreError> {
        guard let handle else { return .failure(CoreError("AuraCore 未初始化")) }
        return decode(T.self, from: body(handle))
    }

    private func encode<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Search / resolve / media

    func search(source: String, query: String, limit: Int = 20) -> Result<SearchResponse, CoreError> {
        call { aura_search($0, source, query, Int32(limit)) }
    }

    func resolve(_ track: Track) -> Result<ResolveResponse, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_resolve($0, json) }
    }

    func fetchCover(url: String, key: String) -> Result<CoverResult, CoreError> {
        call { aura_fetch_cover($0, url, key) }
    }

    func fetchLyrics(_ track: Track) -> Result<LyricsResult, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_fetch_lyrics($0, json) }
    }

    func waveform(path: String, key: String?) -> Result<WaveformResult, CoreError> {
        call { aura_waveform($0, path, key) }
    }

    // MARK: - Queue

    func queueState() -> Result<QueueView, CoreError> {
        call { aura_queue_state($0) }
    }

    func queuePlay(tracks: [Track], startIndex: Int) -> Result<QueueView, CoreError> {
        guard let json = encode(tracks) else { return .failure(CoreError("队列编码失败")) }
        return call { aura_queue_play($0, json, Int32(startIndex)) }
    }

    func queueEnqueue(_ track: Track) -> Result<QueueView, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_queue_enqueue($0, json) }
    }

    func queuePlayNext(_ track: Track) -> Result<QueueView, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_queue_play_next($0, json) }
    }

    func queueJump(index: Int) -> Result<QueueView, CoreError> {
        call { aura_queue_jump($0, Int32(index)) }
    }

    func queueRemove(index: Int) -> Result<QueueView, CoreError> {
        call { aura_queue_remove($0, Int32(index)) }
    }

    func queueMoveUpcoming(from: Int, to: Int) -> Result<QueueView, CoreError> {
        call { aura_queue_move_upcoming($0, Int32(from), Int32(to)) }
    }

    func queueNext(ended: Bool) -> Result<QueueView, CoreError> {
        call { aura_queue_next($0, ended ? 1 : 0) }
    }

    func queuePrevious() -> Result<QueueView, CoreError> {
        call { aura_queue_previous($0) }
    }

    func queueSetShuffle(_ on: Bool) -> Result<QueueView, CoreError> {
        call { aura_queue_set_shuffle($0, on ? 1 : 0) }
    }

    func queueSetRepeat(_ mode: String) -> Result<QueueView, CoreError> {
        call { aura_queue_set_repeat($0, mode) }
    }

    func queueClear() -> Result<QueueView, CoreError> {
        call { aura_queue_clear($0) }
    }

    // MARK: - Library

    func libraryState() -> Result<LibraryState, CoreError> {
        call { aura_library_state($0) }
    }

    func createPlaylist(name: String) -> Result<Playlist, CoreError> {
        call { aura_library_create_playlist($0, name) }
    }

    func deletePlaylist(id: String) -> Result<DeletedPlaylistResult, CoreError> {
        call { aura_library_delete_playlist($0, id) }
    }

    func renamePlaylist(id: String, name: String) -> Result<Playlist, CoreError> {
        call { aura_library_rename_playlist($0, id, name) }
    }

    func setPlaylistCover(playlistId: String, coverUrl: String) -> Result<Playlist, CoreError> {
        call { aura_library_set_playlist_cover($0, playlistId, coverUrl) }
    }

    func addTracks(playlistId: String, tracks: [Track]) -> Result<Playlist, CoreError> {
        guard let json = encode(tracks) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_library_add_tracks($0, playlistId, json) }
    }

    func removeTrack(playlistId: String, trackKey: String) -> Result<Playlist, CoreError> {
        call { aura_library_remove_track($0, playlistId, trackKey) }
    }

    func moveTrack(playlistId: String, from: Int, to: Int) -> Result<Playlist, CoreError> {
        call { aura_library_move_track($0, playlistId, Int32(from), Int32(to)) }
    }

    func toggleFavorite(_ track: Track) -> Result<FavoritesResult, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_library_toggle_favorite($0, json) }
    }

    func recordPlay(_ track: Track) -> Result<RecentResult, CoreError> {
        guard let json = encode(track) else { return .failure(CoreError("曲目编码失败")) }
        return call { aura_library_record_play($0, json) }
    }

    func importPlaylist(_ request: ImportRequest) -> Result<ImportResponse, CoreError> {
        guard let json = encode(request) else { return .failure(CoreError("导入请求编码失败")) }
        return call { aura_import_playlist($0, json) }
    }

    // MARK: - Bootstrap / cache

    func bootstrap() -> Result<LibraryState, CoreError> {
        call { aura_bootstrap($0) }
    }

    func warmup() -> Result<WarmupResult, CoreError> {
        call { aura_warmup($0) }
    }

    func cacheStats() -> Result<CacheStats, CoreError> {
        call { aura_cache_stats($0) }
    }

    func cacheClear(what: String) -> Result<CacheStats, CoreError> {
        call { aura_cache_clear($0, what) }
    }

    // MARK: - Accounts & Discovery

    func accountsState() -> Result<AccountsState, CoreError> {
        call { aura_accounts_state($0) }
    }

    func accountQrCreate(platform: String) -> Result<QrLoginStart, CoreError> {
        call { aura_account_qr_create($0, platform) }
    }

    func accountQrPoll(platform: String, key: String) -> Result<QrLoginPoll, CoreError> {
        call { aura_account_qr_poll($0, platform, key) }
    }

    func accountLoginCookie(platform: String, rawCookie: String) -> Result<AccountProfile, CoreError> {
        call { aura_account_login_cookie($0, platform, rawCookie) }
    }

    func accountLogout(platform: String) -> Result<AccountsState, CoreError> {
        call { aura_account_logout($0, platform) }
    }

    func accountRefresh(platform: String) -> Result<AccountProfile, CoreError> {
        call { aura_account_refresh($0, platform) }
    }

    func discoverHome() -> Result<DiscoveryFeed, CoreError> {
        call { aura_discover_home($0) }
    }

    func fetchRemotePlaylist(source: String, playlistId: String) -> Result<RemotePlaylistDetail, CoreError> {
        call { aura_fetch_remote_playlist($0, source, playlistId) }
    }
}

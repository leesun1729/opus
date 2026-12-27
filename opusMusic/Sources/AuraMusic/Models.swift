import Foundation

// These models mirror the serde structs in AuraCore. JSON is decoded with
// `.convertFromSnakeCase`, so `cover_url` → `coverUrl`, `duration_ms` → `durationMs`, etc.

struct Track: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var source: String
    var title: String
    var artist: String = ""
    var album: String = ""
    var durationMs: Int = 0
    var coverUrl: String = ""
    var localPath: String?
    var artworkPath: String?
    var preview: Bool = false
    var playCount: Int64?
    /// Platform-specific hint (e.g. QQ media mid) passed back to the Rust core on resolve.
    var extra: String? = nil

    var key: String { "\(source):\(id)" }
    /// Identity comparison without allocating `"source:id"` strings.
    func sameIdentity(as other: Track) -> Bool { id == other.id && source == other.source }
    var durationSeconds: Double { max(0, Double(durationMs) / 1000.0) }
    var isLocal: Bool { source == "local" }

    var normalizedCoverUrl: String {
        let u = coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var sourceLabel: String {
        source == "local" ? "本地音乐" : "未知艺人"
    }
}

struct SearchResponse: Codable, Sendable {
    var source: String
    var query: String
    var tracks: [Track]
    var notice: String?
}

struct ResolveResponse: Codable, Sendable {
    var track: Track
    var localPath: String
    var durationMs: Int
    var preview: Bool
    var quality: String
    var bitrate: Int?
    var format: String
    var waveform: [Float]?
    var cached: Bool
    var notice: String?

    /// Standard audiophile quality tier label: Hi-Res / 无损 / 高品 / 标准 / 流畅 / 试听.
    func qualityTierLabel(isEnglish: Bool) -> String {
        if preview {
            return isEnglish ? "Preview" : "试听"
        }
        let q = quality.lowercased()
        let f = format.lowercased()
        let kbps = normalizedKbps

        if q.contains("hi-res") || q.contains("hires") || q.contains("24bit")
            || q.contains("master") || q.contains("atmos") || q.contains("全景声")
            || kbps >= 1411
        {
            return "Hi-Res"
        }
        if f == "flac" || f == "alac" || f == "wav" || f == "ape" || f == "aiff"
            || q.contains("无损") || q.contains("lossless") || q.contains("flac") || q.contains("sq")
            || kbps >= 700
        {
            return isEnglish ? "Lossless" : "无损"
        }
        if kbps >= 256
            || q.contains("320") || q.contains("hq") || q.contains("高品")
            || q.contains("极高") || q.contains("高音质") || q.contains("高码")
        {
            return isEnglish ? "HQ" : "高品"
        }
        if kbps >= 96 || kbps == 0
            || q.contains("128") || q.contains("192") || q.contains("标准")
        {
            return isEnglish ? "Standard" : "标准"
        }
        return isEnglish ? "Low" : "流畅"
    }

    var isHiResOrLossless: Bool {
        if preview { return false }
        let q = quality.lowercased()
        let f = format.lowercased()
        let kbps = normalizedKbps
        return q.contains("hi-res") || q.contains("hires") || q.contains("无损")
            || q.contains("lossless") || f == "flac" || f == "alac" || f == "wav" || kbps >= 700
    }

    /// Detailed codec + bitrate string shown in tooltips.
    var technicalSummary: String {
        var parts: [String] = []
        if !format.isEmpty { parts.append(format.uppercased()) }
        if normalizedKbps > 0 { parts.append("\(normalizedKbps) kbps") }
        if !quality.isEmpty { parts.append(quality) }
        return parts.joined(separator: " · ")
    }

    private var normalizedKbps: Int {
        guard let b = bitrate, b > 0 else { return 0 }
        return b > 10_000 ? b / 1000 : b
    }
}

struct Playlist: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var source: String = ""
    var tracks: [Track] = []
    var createdAt: Int64 = 0
    var note: String? = nil
    var coverUrl: String? = nil

    var normalizedCoverUrl: String {
        let u = (coverUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var totalDurationMs: Int { tracks.reduce(0) { $0 + max(0, $1.durationMs) } }

    var sourceDisplayName: String {
        switch source {
        case "json", "m3u", "m3u8": return "导入歌单"
        default: return "歌单"
        }
    }
}

struct LibraryState: Codable, Sendable {
    var playlists: [Playlist]
    var favorites: [Track]
    var recent: [Track]

    init(playlists: [Playlist] = [], favorites: [Track] = [], recent: [Track] = []) {
        self.playlists = playlists
        self.favorites = favorites
        self.recent = recent
    }
}

struct QueueView: Codable, Sendable {
    var tracks: [Track]
    var current: Track?
    var currentIndex: Int?
    var upNext: [Track]
    var upNextIndices: [Int]
    var shuffle: Bool
    var repeatMode: String
    var atEnd: Bool
    var total: Int

    enum CodingKeys: String, CodingKey {
        case tracks, current, currentIndex, upNextIndices, shuffle, repeatMode, atEnd, total
    }

    static let empty = QueueView(
        tracks: [], current: nil, currentIndex: nil, upNext: [], upNextIndices: [],
        shuffle: false, repeatMode: "all", atEnd: false, total: 0
    )

    func indexInTracks(of key: String) -> Int? {
        tracks.firstIndex { $0.key == key }
    }
}

extension QueueView {
    /// Rust skips serializing `up_next`; derive it from `tracks` + `upNextIndices`
    /// so each track list crosses the C ABI JSON bridge only once.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedTracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        let decodedIndices = try c.decodeIfPresent([Int].self, forKey: .upNextIndices) ?? []
        let decodedTotal = try c.decodeIfPresent(Int.self, forKey: .total) ?? decodedTracks.count
        tracks = decodedTracks
        current = try c.decodeIfPresent(Track.self, forKey: .current)
        currentIndex = try c.decodeIfPresent(Int.self, forKey: .currentIndex)
        upNextIndices = decodedIndices
        shuffle = try c.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        repeatMode = try c.decodeIfPresent(String.self, forKey: .repeatMode) ?? "all"
        atEnd = try c.decodeIfPresent(Bool.self, forKey: .atEnd) ?? false
        total = decodedTotal
        upNext = decodedIndices.compactMap { index in
            decodedTracks.indices.contains(index) ? decodedTracks[index] : nil
        }
    }
}

struct DeletedPlaylistResult: Decodable, Sendable {
    var id: String
}

struct FavoritesResult: Decodable, Sendable {
    var favorites: [Track]
}

struct RecentResult: Decodable, Sendable {
    var recent: [Track]
}

struct ImportRequest: Codable, Sendable {
    var mode: String
    var payload: String
    var source: String?
    var name: String?
}

struct ImportResponse: Codable, Sendable {
    var playlist: Playlist
    var missed: [String]
    var notice: String?
}

struct CacheStats: Codable, Sendable {
    var audioBytes: Int64
    var audioFiles: Int
    var coverBytes: Int64
    var coverFiles: Int
    var cacheDir: String
    var audioDir: String

    var totalBytes: Int64 { audioBytes + coverBytes }
}

struct CoverResult: Codable, Sendable {
    var path: String
}

struct WaveformResult: Codable, Sendable {
    var peaks: [Float]
}

// MARK: - Accounts & Discovery

struct AccountProfile: Codable, Hashable, Sendable {
    var platform: String
    var userId: String
    var nickname: String
    var avatarUrl: String = ""
    var signature: String = ""
    var vipLabel: String = ""
    var level: Int = 0
    var playlistCount: Int = 0

    var normalizedAvatarUrl: String {
        let u = avatarUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var platformTitle: String {
        switch platform {
        case "netease": return "网易云音乐"
        case "kugou": return "酷狗音乐"
        default: return platform
        }
    }
}

struct AccountsState: Codable, Hashable, Sendable {
    var netease: AccountProfile?
    var kugou: AccountProfile?

    var primaryProfile: AccountProfile? {
        netease ?? kugou
    }

    var loggedInCount: Int {
        (netease != nil ? 1 : 0) + (kugou != nil ? 1 : 0)
    }
}

struct QrLoginStart: Codable, Sendable {
    var platform: String
    var key: String
    var qrUrl: String
    var qrImageUrl: String?
}

struct QrLoginPoll: Codable, Sendable {
    var platform: String
    var status: String
    var message: String = ""
    var nickname: String?
    var avatarUrl: String?
    var profile: AccountProfile?
}

struct RemotePlaylistSummary: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var source: String
    var name: String
    var creator: String = ""
    var coverUrl: String = ""
    var trackCount: Int = 0
    var description: String = ""
    var isUserOwned: Bool = false
    var isFavorites: Bool = false

    var routeKey: String { "\(source):\(id)" }

    var normalizedCoverUrl: String {
        let u = coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var sourceLabel: String {
        switch source {
        case "netease": return "网易云音乐"
        case "kugou": return "酷狗音乐"
        default: return source
        }
    }
}

struct RemotePlaylistDetail: Codable, Sendable {
    var playlist: RemotePlaylistSummary
    var tracks: [Track]
}

struct DiscoveryFeed: Codable, Sendable {
    var dailySongs: [Track] = []
    var radarSongs: [Track] = []
    var recommendedSongs: [Track] = []
    var recommendedPlaylists: [RemotePlaylistSummary] = []
    var neteasePlaylists: [RemotePlaylistSummary] = []
    var kugouPlaylists: [RemotePlaylistSummary] = []
    var notice: String?

    static let empty = DiscoveryFeed()
}

struct ArtistSummary: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var coverUrl: String
    var tracks: [Track]
    var albums: [AlbumSummary]
}

struct AlbumSummary: Identifiable, Hashable, Sendable {
    var id: String { "\(name)::\(artist)" }
    var name: String
    var artist: String
    var coverUrl: String
    var tracks: [Track]
}

struct CoreError: LocalizedError, Sendable, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Formatting helpers

// MARK: - Lyrics

struct LyricLine: Codable, Hashable, Sendable {
    var timeMs: Int
    var endMs: Int?
    var text: String
    var translation: String?
    /// Word-level timestamps from the provider. Empty for ordinary LRC.
    var words: [LyricWord] = []
    var romanization: String? = nil
    var isBg: Bool? = nil
    var isDuet: Bool? = nil

    var timeSeconds: Double { Double(timeMs) / 1000.0 }
    var endSeconds: Double? { endMs.map { Double($0) / 1000.0 } }
    var hasWordTiming: Bool { words.contains { $0.endMs > $0.startMs } }
}

struct LyricWord: Codable, Hashable, Sendable {
    var startMs: Int
    var endMs: Int
    var text: String

    var startSeconds: Double { Double(startMs) / 1000.0 }
    var endSeconds: Double { Double(endMs) / 1000.0 }
}

struct LyricsResult: Codable, Hashable, Sendable {
    var lines: [LyricLine] = []
    var synced: Bool = false
    var source: String = ""
    var notice: String?
    var matchedTitle: String?
    var matchedArtist: String?
}

enum Fmt {
    static func duration(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    static func seconds(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        return duration(Int(seconds * 1000))
    }

    static func totalDuration(_ ms: Int) -> String {
        let minutes = max(0, ms / 60000)
        if minutes >= 60 {
            let h = minutes / 60
            let m = minutes % 60
            return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
        }
        if minutes >= 1 { return "\(minutes) 分钟" }
        return "不到 1 分钟"
    }

    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: value)
    }

    static func playCount(_ value: Int64) -> String {
        if value >= 100_000_000 { return String(format: "%.1f亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000) }
        return "\(value)"
    }
}

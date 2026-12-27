import CoreImage
import Foundation
import ImageIO

/// Loads and memoises cover art. Remote covers are fetched (with platform
/// Referer headers) and cached on disk by AuraCore, then decoded off the main thread
/// into size-appropriate thumbnails via ImageIO (never decoding full-size bitmaps
/// for list rows). Not `@Observable`: each view keeps its own image in local state
/// so one cover finishing never re-renders every visible row.
@MainActor
final class ArtworkStore {
    static let shared = ArtworkStore()

    private let cache = NSCache<NSString, PlatformImage>()
    private let backdropCache = NSCache<NSString, PlatformImage>()
    private var inflight: [String: Task<PlatformImage?, Never>] = [:]
    private var backdropInflight: [String: Task<PlatformImage?, Never>] = [:]
    private var cachedBackingScale: CGFloat = 2.0
    private var screenObserver: NSObjectProtocol?

    private nonisolated static let backdropCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
    ])

    private let maxConcurrentNetworkLoads = 6
    private var activeNetworkLoads = 0
    private var networkWaiters: [CheckedContinuation<Void, Never>] = []

    private init() {
        // Bounded memory footprint: 128 MB total decoded thumbnail pixels.
        cache.totalCostLimit = 128 * 1024 * 1024
        cache.countLimit = 800
        // Pre-blurred Now Playing backdrops are tiny (128x128); cap to 16 MB / 48 items.
        backdropCache.totalCostLimit = 16 * 1024 * 1024
        backdropCache.countLimit = 48
        cachedBackingScale = PlatformScreen.backingScale
        screenObserver = NotificationCenter.default.addObserver(
            forName: PlatformScreen.scaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cachedBackingScale = PlatformScreen.backingScale
            }
        }
    }

    static func cacheKey(for track: Track) -> String {
        // Pure string key: no synchronous `fileExists` stat on the main thread.
        // If a local file is missing, loading falls back to the remote URL.
        if let path = track.artworkPath, !path.isEmpty {
            return "file:" + path
        }
        let url = track.normalizedCoverUrl
        if !url.isEmpty {
            return "url:" + url
        }
        return "track:" + track.key
    }

    /// Bucket target pixel sizes (powers of two) so rows of 40/42/48 pt share
    /// the same cached thumbnail instead of keeping three copies.
    static func pixelBucket(for pointSize: CGFloat) -> Int {
        let scale = shared.cachedBackingScale
        let pixels = max(32, pointSize * scale)
        var bucket = 128
        while bucket < Int(pixels) && bucket < 1024 {
            bucket *= 2
        }
        return bucket
    }

    private func storageKey(for track: Track, maxPixel: Int) -> String {
        "\(Self.cacheKey(for: track))|px:\(maxPixel)"
    }

    func cachedImage(for track: Track, maxPixel: Int) -> PlatformImage? {
        cache.object(forKey: storageKey(for: track, maxPixel: maxPixel) as NSString)
    }

    func cachedImage(forURL url: String, maxPixel: Int) -> PlatformImage? {
        guard !url.isEmpty else { return nil }
        return cache.object(forKey: "url:\(url)|px:\(maxPixel)" as NSString)
    }

    func image(forURL url: String, maxPixel: Int) async -> PlatformImage? {
        guard !url.isEmpty else { return nil }
        let urlKey = "url:\(url)"
        let key = "\(urlKey)|px:\(maxPixel)"
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        if let existing = inflight[key] {
            return await existing.value
        }
        let task = Task { [weak self] () -> PlatformImage? in
            guard let self else { return nil }
            return await self.loadDecoded(
                storageKey: key,
                artworkPath: "",
                remote: url,
                urlKey: urlKey,
                maxPixel: maxPixel
            )
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        return result
    }

    func cachedBlurredBackdrop(for track: Track) -> PlatformImage? {
        backdropCache.object(forKey: Self.cacheKey(for: track) as NSString)
    }

    /// Returns a pre-blurred 128px backdrop texture rendered once off the main
    /// thread via Core Image, replacing expensive real-time full-window SwiftUI
    /// `.blur(radius: 72)` passes during resize, scroll, and crossfade animations.
    func blurredBackdrop(for track: Track) async -> PlatformImage? {
        let key = Self.cacheKey(for: track)
        if let cached = backdropCache.object(forKey: key as NSString) {
            return cached
        }
        if let existing = backdropInflight[key] {
            return await existing.value
        }
        let task = Task { [weak self] () -> PlatformImage? in
            guard let self else { return nil }
            guard let source = await self.image(for: track, maxPixel: 128) else { return nil }
            guard let cg = source.underlyingCGImage else { return source }
            let blurred = await Task.detached(priority: .utility) {
                Self.renderBlurredBackdrop(cgImage: cg)
            }.value
            let finalImage = blurred ?? source
            self.backdropCache.setObject(finalImage, forKey: key as NSString, cost: finalImage.estimatedPixelCost)
            return finalImage
        }
        backdropInflight[key] = task
        let result = await task.value
        backdropInflight[key] = nil
        return result
    }

    private nonisolated static func renderBlurredBackdrop(cgImage: CGImage) -> PlatformImage? {
        let input = CIImage(cgImage: cgImage)
        let extent = input.extent
        guard !extent.isEmpty else { return nil }
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        // Radius 14 on a 128px thumbnail matches a ~72pt full-window blur when
        // bilinear-scaled by the GPU, without dark edge falloff.
        filter.setValue(14.0, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent),
              let rendered = backdropCIContext.createCGImage(output, from: extent) else {
            return nil
        }
        return PlatformImage.from(cgImage: rendered)
    }

    func image(for track: Track, maxPixel: Int) async -> PlatformImage? {
        let key = storageKey(for: track, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        if let existing = inflight[key] {
            return await existing.value
        }
        let artworkPath = track.artworkPath ?? ""
        let remote = track.normalizedCoverUrl
        let urlKey = Self.cacheKey(for: track)
        let task = Task { [weak self] () -> PlatformImage? in
            guard let self else { return nil }
            return await self.loadDecoded(
                storageKey: key,
                artworkPath: artworkPath,
                remote: remote,
                urlKey: urlKey,
                maxPixel: maxPixel
            )
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        return result
    }

    private func loadDecoded(
        storageKey: String,
        artworkPath: String,
        remote: String,
        urlKey: String,
        maxPixel: Int
    ) async -> PlatformImage? {
        if !artworkPath.isEmpty {
            let local = await Task.detached(priority: .utility) {
                Self.decodeThumbnail(path: artworkPath, maxPixel: maxPixel)
            }.value
            if let local {
                storeInCache(local, forKey: storageKey)
                return local
            }
        }
        guard !remote.isEmpty else { return nil }

        await acquireNetworkSlot()
        defer { releaseNetworkSlot() }
        let downloadedPath: String? = await Task.detached(priority: .utility) {
            if case .success(let result) = CoreBridge.shared.fetchCover(url: remote, key: urlKey) {
                return result.path
            }
            return nil
        }.value
        guard let downloadedPath else { return nil }
        let decoded = await Task.detached(priority: .utility) {
            Self.decodeThumbnail(path: downloadedPath, maxPixel: maxPixel)
        }.value
        if let decoded {
            storeInCache(decoded, forKey: storageKey)
        }
        return decoded
    }

    private func storeInCache(_ image: PlatformImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: image.estimatedPixelCost)
    }

    private nonisolated static func decodeThumbnail(path: String, maxPixel: Int) -> PlatformImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return PlatformImage.from(cgImage: cg)
    }

    private func acquireNetworkSlot() async {
        if activeNetworkLoads < maxConcurrentNetworkLoads {
            activeNetworkLoads += 1
            return
        }
        await withCheckedContinuation { continuation in
            networkWaiters.append(continuation)
        }
    }

    private func releaseNetworkSlot() {
        if !networkWaiters.isEmpty {
            let next = networkWaiters.removeFirst()
            next.resume()
        } else {
            activeNetworkLoads = max(0, activeNetworkLoads - 1)
        }
    }
}

import SwiftUI

enum ArtworkPalette {
    private static let palettes: [[Color]] = [
        [Color(red: 0.96, green: 0.25, blue: 0.42), Color(red: 0.52, green: 0.18, blue: 0.74)],
        [Color(red: 0.20, green: 0.46, blue: 0.96), Color(red: 0.12, green: 0.16, blue: 0.58)],
        [Color(red: 0.98, green: 0.56, blue: 0.22), Color(red: 0.72, green: 0.16, blue: 0.30)],
        [Color(red: 0.14, green: 0.68, blue: 0.62), Color(red: 0.08, green: 0.24, blue: 0.46)],
        [Color(red: 0.62, green: 0.36, blue: 0.98), Color(red: 0.24, green: 0.14, blue: 0.62)],
        [Color(red: 0.94, green: 0.34, blue: 0.62), Color(red: 0.40, green: 0.12, blue: 0.54)],
    ]

    static func gradient(for seed: String) -> LinearGradient {
        var hash: UInt32 = 2_166_136_261
        for scalar in seed.unicodeScalars {
            hash = (hash &* 31 &+ scalar.value) & 0x7FFF_FFFF
        }
        let pair = palettes[Int(hash) % palettes.count]
        return LinearGradient(colors: pair, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct ArtworkPlaceholder: View {
    let seed: String
    var cornerRadius: CGFloat = 10
    var symbolScale: CGFloat = 0.34

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ArtworkPalette.gradient(for: seed)
                Image(systemName: "music.note")
                    .font(.system(size: min(geo.size.width, geo.size.height) * symbolScale, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.82))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct ArtworkView: View {
    let track: Track?
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 10
    var shadow: Bool = false

    @AuraState private var loadedImage: PlatformImage? = nil
    @AuraState private var loadedKey: String = ""

    private var baseLoadID: String {
        guard let track else { return "none" }
        return "\(track.key)|\(track.artworkPath ?? "")|\(track.normalizedCoverUrl)"
    }

    var body: some View {
        let px = ArtworkStore.pixelBucket(for: size)
        let taskKey = "\(baseLoadID)|px:\(px)"
        let image: PlatformImage? = {
            if loadedKey == taskKey, let loadedImage {
                return loadedImage
            }
            guard let track else { return nil }
            return ArtworkStore.shared.cachedImage(for: track, maxPixel: px)
        }()
        ZStack {
            if let track, image == nil {
                ArtworkPlaceholder(seed: track.title.isEmpty ? track.id : track.title, cornerRadius: cornerRadius)
            } else if track == nil {
                OpusLogo(size: size, cornerRadius: cornerRadius)
            }
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .background {
            if shadow {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.auraSurface)
                    .shadow(color: Color.black.opacity(0.28), radius: min(14, size * 0.09), x: 0, y: min(7, size * 0.045))
            }
        }
        .task(id: taskKey) {
            guard let track else {
                loadedImage = nil
                loadedKey = taskKey
                return
            }
            let store = ArtworkStore.shared
            if let cached = store.cachedImage(for: track, maxPixel: px) {
                loadedImage = cached
                loadedKey = taskKey
                return
            }
            let decoded = await store.image(for: track, maxPixel: px)
            if !Task.isCancelled, let decoded {
                loadedImage = decoded
                loadedKey = taskKey
            }
        }
    }
}

/// Loads any remote artwork or avatar URL through `ArtworkStore` so it benefits
/// from bounded memory caching, disk caching, downsampling, and platform headers.
struct RemoteCoverView: View {
    let url: String
    let seed: String
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 10
    var isCircle: Bool = false
    var shadow: Bool = false
    var placeholderSymbol: String = "music.note"

    @AuraState private var loadedImage: PlatformImage? = nil
    @AuraState private var loadedKey: String = ""

    private var normalizedURL: String {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var body: some View {
        let px = ArtworkStore.pixelBucket(for: size)
        let normURL = normalizedURL
        let taskKey = "remote|\(normURL)|px:\(px)"
        let image: PlatformImage? = {
            if loadedKey == taskKey, let loadedImage { return loadedImage }
            return ArtworkStore.shared.cachedImage(forURL: normURL, maxPixel: px)
        }()

        ZStack {
            if image == nil {
                ZStack {
                    ArtworkPalette.gradient(for: seed)
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                }
            }
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            }
        }
        .frame(width: size, height: size)
        .clipShape(isCircle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
        .background {
            if shadow {
                if isCircle {
                    Circle()
                        .fill(Color.auraSurface)
                        .shadow(color: Color.black.opacity(0.22), radius: min(12, max(6, size * 0.07)), x: 0, y: min(6, max(3, size * 0.035)))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.auraSurface)
                        .shadow(color: Color.black.opacity(0.22), radius: min(12, max(6, size * 0.07)), x: 0, y: min(6, max(3, size * 0.035)))
                }
            }
        }
        .task(id: taskKey) {
            guard !normURL.isEmpty else {
                loadedImage = nil
                loadedKey = taskKey
                return
            }
            let store = ArtworkStore.shared
            if let cached = store.cachedImage(forURL: normURL, maxPixel: px) {
                loadedImage = cached
                loadedKey = taskKey
                return
            }
            let decoded = await store.image(forURL: normURL, maxPixel: px)
            if !Task.isCancelled, let decoded {
                loadedImage = decoded
                loadedKey = taskKey
            }
        }
    }
}

/// Aspect-preserving full-bleed remote image view for wide/editorial banners
/// (such as Artist headers). Always fills its proposed frame via `.scaledToFill()`
/// without distorting aspect ratio or leaving square cutouts.
struct FillRemoteArtworkView: View {
    let url: String
    let seed: String
    var maxPixel: Int = 512

    @AuraState private var loadedImage: PlatformImage? = nil
    @AuraState private var loadedKey: String = ""

    private var normalizedURL: String {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var body: some View {
        let normURL = normalizedURL
        let taskKey = "fill|\(normURL)|px:\(maxPixel)"
        let image: PlatformImage? = {
            if loadedKey == taskKey, let loadedImage { return loadedImage }
            return ArtworkStore.shared.cachedImage(forURL: normURL, maxPixel: maxPixel)
        }()

        ZStack {
            ArtworkPalette.gradient(for: seed)
            if let image {
                Color.clear
                    .overlay {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            }
        }
        .clipped()
        .task(id: taskKey) {
            guard !normURL.isEmpty else {
                loadedImage = nil
                loadedKey = taskKey
                return
            }
            let store = ArtworkStore.shared
            if let cached = store.cachedImage(forURL: normURL, maxPixel: maxPixel) {
                loadedImage = cached
                loadedKey = taskKey
                return
            }
            let decoded = await store.image(forURL: normURL, maxPixel: maxPixel)
            if !Task.isCancelled, let decoded {
                loadedImage = decoded
                loadedKey = taskKey
            }
        }
    }
}

/// Circular account avatar button matching Apple Music's top-right profile trigger.
struct AccountAvatarView: View {
    let profile: AccountProfile?
    var size: CGFloat = 34

    var body: some View {
        Group {
            if let profile, !profile.normalizedAvatarUrl.isEmpty {
                RemoteCoverView(
                    url: profile.normalizedAvatarUrl,
                    seed: profile.nickname,
                    size: size,
                    isCircle: true,
                    placeholderSymbol: "person.fill"
                )
            } else if let profile {
                ZStack {
                    Circle().fill(LinearGradient.auraAccentGradient)
                    Text(String(profile.nickname.prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .bold))
                        .foregroundStyle(Color.white)
                }
                .frame(width: size, height: size)
            } else {
                ZStack {
                    Circle().fill(Color.auraSurface)
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: size * 0.64, weight: .regular))
                        .foregroundStyle(Color.auraAccentSoft)
                }
                .frame(width: size, height: size)
            }
        }
        .overlay(
            Circle()
                .strokeBorder(Color.auraStroke, lineWidth: 0.7)
        )
    }
}

struct PlaylistArtwork: View {
    let playlist: Playlist
    var size: CGFloat = 180
    var cornerRadius: CGFloat = 16

    private var tracks: [Track] { Array(playlist.tracks.prefix(4)) }

    var body: some View {
        if !playlist.normalizedCoverUrl.isEmpty {
            RemoteCoverView(
                url: playlist.normalizedCoverUrl,
                seed: playlist.name,
                size: size,
                cornerRadius: cornerRadius,
                shadow: true
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                    .allowsHitTesting(false)
            )
        } else {
            collageBody
        }
    }

    private var collageBody: some View {
        let gap: CGFloat = 1
        let half = (size - gap) / 2
        return ZStack {
            if tracks.isEmpty {
                OpusLogo(size: size, cornerRadius: 0)
                    .frame(width: size, height: size)
            } else if tracks.count == 1 {
                ArtworkView(track: tracks[0], size: size, cornerRadius: 0)
            } else {
                VStack(spacing: gap) {
                    HStack(spacing: gap) {
                        tile(0, side: half)
                        tile(1, side: half)
                    }
                    HStack(spacing: gap) {
                        tile(2, side: half)
                        tile(3, side: half)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.auraSurface)
                .shadow(color: .black.opacity(0.24), radius: 12, x: 0, y: 6)
        )
    }

    @ViewBuilder
    private func tile(_ index: Int, side: CGFloat) -> some View {
        if index < tracks.count {
            ArtworkView(track: tracks[index], size: side, cornerRadius: 0)
        } else {
            ArtworkPlaceholder(seed: playlist.name + "\(index)", cornerRadius: 0)
                .frame(width: side, height: side)
        }
    }
}

struct EqualizerBars: View {
    var isAnimating: Bool
    var color: Color = .auraAccentSoft

    @AuraState private var pulse = false
    private let heights: [CGFloat] = [12, 6, 14, 8, 11]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<heights.count, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 2.4, height: isAnimating && pulse ? heights[index] : 3.5)
                    .animation(
                        isAnimating
                            ? .easeInOut(duration: 0.42).repeatForever(autoreverses: true).delay(Double(index) * 0.09)
                            : .easeOut(duration: 0.2),
                        value: pulse
                    )
            }
        }
        .frame(width: 18, height: 16)
        .onAppear {
            if isAnimating { pulse = true }
        }
        .onChange(of: isAnimating) { _, playing in
            pulse = playing
        }
    }
}

struct Scrubber: View {
    var value: Double
    var duration: Double
    var onSeek: (Double) -> Void

    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0
    @AuraState private var hovering = false

    private var fraction: Double {
        if dragging { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(max(value / duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let barHeight: CGFloat = (hovering || dragging) ? 6 : 4
            let knob: CGFloat = dragging ? 14 : 11
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.20))
                    .frame(width: width, height: barHeight)
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.88))
                    .frame(width: max(0, width * fraction), height: barHeight)
                Circle()
                    .fill(Color.primary)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .opacity(hovering || dragging ? 1 : 0)
                    .offset(x: max(0, min(width, width * fraction)) - knob / 2)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        dragging = true
                        dragFraction = min(max(gesture.location.x / width, 0), 1)
                    }
                    .onEnded { gesture in
                        let f = min(max(gesture.location.x / width, 0), 1)
                        dragging = false
                        onSeek(f * max(duration, 0))
                    }
            )
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.easeOut(duration: 0.12), value: dragging)
    }
}

struct WaveformBars: View {
    let peaks: [Float]
    var color: Color
    var barSpacing: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let count = max(peaks.count, 1)
            let width = geo.size.width
            let spacing = barSpacing
            let barWidth = max(1, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<count, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(color)
                        .frame(width: barWidth, height: max(3, CGFloat(index < peaks.count ? peaks[index] : 0.15) * geo.size.height))
                }
            }
            .frame(width: width, height: geo.size.height, alignment: .center)
        }
    }
}

struct WaveformScrubber: View {
    var peaks: [Float]
    var value: Double
    var duration: Double
    var onSeek: (Double) -> Void

    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0
    @AuraState private var hovering = false

    static let fallback: [Float] = (0..<72).map { index in
        let t = Double(index) / 71.0
        let envelope = sin(t * .pi)
        let wave = 0.55 + 0.38 * sin(t * 21.0) * cos(t * 7.0 + 0.6)
        return Float(min(max(envelope * wave + 0.12, 0.08), 1))
    }

    private var data: [Float] { peaks.isEmpty ? Self.fallback : peaks }

    private var progress: Double {
        if dragging { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(max(value / duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = geo.size.height
            ZStack(alignment: .leading) {
                WaveformBars(peaks: data, color: Color.primary.opacity(0.22))
                    .frame(width: width, height: height)
                WaveformBars(peaks: data, color: Color.primary)
                    .frame(width: width, height: height)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: max(0, width * progress), height: height)
                    }
                Circle()
                    .fill(Color.primary)
                    .frame(width: 7, height: 7)
                    .shadow(color: .white.opacity(0.7), radius: 6)
                    .offset(x: max(0, min(width, width * progress)) - 3.5)
                    .opacity(hovering || dragging ? 1 : 0)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        dragging = true
                        dragFraction = min(max(gesture.location.x / width, 0), 1)
                    }
                    .onEnded { gesture in
                        let f = min(max(gesture.location.x / width, 0), 1)
                        dragging = false
                        onSeek(f * max(duration, 0))
                    }
            )
        }
        .frame(height: 68)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Full-Screen Cover Backdrop & Smoothstep Dissolve Components

struct ImmersiveScrollMetrics {
    static let fadeStartDistance: CGFloat = 150
    static let fadeSpanDistance: CGFloat = 330
    static let maxBlurRadius: CGFloat = 52
    static let parallaxFactor: CGFloat = 0.55

    let fadeProgress: CGFloat
    let blurRadius: CGFloat
    let opacity: Double
    let parallaxOffset: CGFloat

    init(scrollDistance: CGFloat, reduceMotion: Bool) {
        let upward = max(0, scrollDistance)
        let progress = min(1, max(0, (upward - Self.fadeStartDistance) / Self.fadeSpanDistance))
        self.fadeProgress = progress
        self.blurRadius = reduceMotion ? 0 : Self.maxBlurRadius * progress
        self.opacity = Double(1 - progress)
        self.parallaxOffset = reduceMotion ? 0 : upward * Self.parallaxFactor
    }
}

/// 33-stop smoothstep fade so the cover edge dissolves with zero visible seam.
struct SmoothstepBackdropFade: View {
    let color: Color
    var startLocation: Double = 0.48
    var endLocation: Double = 1.0

    var body: some View {
        let span = max(0.01, endLocation - startLocation)
        let stops = (0...32).map { index -> Gradient.Stop in
            let t = Double(index) / 32.0
            let opacity = t * t * (3.0 - 2.0 * t)
            return Gradient.Stop(color: color.opacity(opacity), location: startLocation + span * t)
        }
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

/// Pinned full-bleed cover hero behind a `ScrollView` with pull-down stretch,
/// upward parallax/blur/fade, and zero GPU overhead once scrolled past.
struct ImmersiveFullBleedBackdrop<ArtworkContent: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scrollOffset: CGFloat
    let heroHeight: CGFloat
    let pageBackground: Color
    var softBlur: Bool = false
    var useSquareWidthAspect: Bool = false
    var fadeStart: Double = 0.48
    @ViewBuilder let artwork: () -> ArtworkContent

    var body: some View {
        let pull = max(0, scrollOffset)
        let magnification: CGFloat = reduceMotion ? 1.0 : (1.0 + pull / 440.0)
        let metrics = ImmersiveScrollMetrics(scrollDistance: -scrollOffset, reduceMotion: reduceMotion)

        GeometryReader { geo in
            let resolvedHeroHeight = useSquareWidthAspect ? (geo.size.width * 1.16) : heroHeight
            ZStack(alignment: .top) {
                pageBackground
                    .frame(width: geo.size.width, height: geo.size.height)

                if metrics.opacity > 0.001 {
                    artwork()
                        .frame(width: geo.size.width, height: resolvedHeroHeight)
                        .clipped()
                        .scaleEffect(softBlur ? 1.08 : 1.0)
                        .blur(radius: softBlur ? 26 : 0)
                        .clipped()
                        .overlay {
                            SmoothstepBackdropFade(color: pageBackground, startLocation: fadeStart)
                        }
                        .blur(radius: metrics.blurRadius)
                        .opacity(metrics.opacity)
                        .scaleEffect(magnification, anchor: .top)
                        .offset(y: min(0, scrollOffset) + metrics.parallaxOffset)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Displays a pre-rendered progressively softened full-bleed cover image from
/// `ArtworkStore` so the lower edge dissolves smoothly into the page palette.
struct SoftenedCoverHeroImage: View {
    let url: String
    let seed: String
    var heroHeight: CGFloat = 460
    var isWide: Bool = false

    @AuraState private var loadedImage: PlatformImage? = nil
    @AuraState private var loadedKey: String = ""

    private var normalizedURL: String {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var body: some View {
        let normURL = normalizedURL
        let bucketW = isWide ? 1024 : 1080
        let coverH = bucketW
        let totalH = Int((Double(bucketW) * 1.16).rounded())
        let taskKey = "radial3|\(normURL)|\(bucketW)x\(totalH)"
        let image: PlatformImage? = {
            if loadedKey == taskKey, let loadedImage { return loadedImage }
            return ArtworkStore.shared.cachedSoftenedCover(forURL: normURL, bucketWidth: bucketW, coverHeight: coverH)
        }()

        ZStack {
            ArtworkPalette.gradient(for: seed)
            if let image {
                Color.clear
                    .overlay {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
            }
        }
        .clipped()
        .task(id: taskKey) {
            guard !normURL.isEmpty else {
                loadedImage = nil
                loadedKey = taskKey
                return
            }
            if let cached = ArtworkStore.shared.cachedSoftenedCover(forURL: normURL, bucketWidth: bucketW, coverHeight: coverH) {
                loadedImage = cached
                loadedKey = taskKey
                return
            }
            let rendered = await ArtworkStore.shared.softenedCover(
                forURL: normURL,
                bucketWidth: bucketW,
                coverHeight: coverH,
                totalHeight: totalH
            )
            if !Task.isCancelled, let rendered {
                withAnimation(.easeOut(duration: 0.28)) {
                    loadedImage = rendered
                    loadedKey = taskKey
                }
            }
        }
    }
}

// MARK: - Full-Window Atmospheric Cover Backdrop (macOS & iOS/iPadOS)

struct ActiveDetailBackdrop: Equatable {
    enum Preset: Equatable {
        case cover(url: String, seed: String)
        case dailyMix
        case radarMix
        case favorites
        case recent
    }

    let color: CoverBackdropColor
    let preset: Preset
    var dimFactor: Double = 1.0
}

struct ActiveDetailBackdropKey: PreferenceKey {
    static let defaultValue: ActiveDetailBackdrop? = nil
    static func reduce(value: inout ActiveDetailBackdrop?, nextValue: () -> ActiveDetailBackdrop?) {
        if let next = nextValue() {
            value = next
        }
    }
}

/// Renders a crisp, non-pixelated full-screen / full-window ambient cover
/// backdrop with smoothstep dissolution into the extracted palette color.
struct AmbientCoverBackdropLayer: View {
    let backdrop: ActiveDetailBackdrop
    var heroHeight: CGFloat = 420
    var scrollOffset: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let baseFill = backdrop.color.dimmed(by: backdrop.dimFactor)
        let pull = max(0, scrollOffset)
        let magnification: CGFloat = reduceMotion ? 1.0 : (1.0 + pull / 520.0)
        let upward = max(0, -scrollOffset)
        let opacity = max(0.0, 1.0 - Double(upward) / 560.0)

        GeometryReader { geo in
            ZStack(alignment: .top) {
                baseFill
                    .frame(width: geo.size.width, height: geo.size.height)

                if opacity > 0.01 {
                    ambientWash(baseFill: baseFill)
                        .frame(width: geo.size.width, height: min(geo.size.height, heroHeight))
                        .clipped()
                        .overlay {
                            SmoothstepBackdropFade(color: baseFill, startLocation: 0.16, endLocation: 1.0)
                        }
                        .scaleEffect(magnification, anchor: .top)
                        .offset(y: min(0, scrollOffset) * 0.45)
                        .opacity(opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ambientWash(baseFill: Color) -> some View {
        switch backdrop.preset {
        case .dailyMix:
            DailyMixHeroBackground()
                .opacity(0.82)
        case .radarMix:
            RadarHeroBackground()
                .opacity(0.82)
        case .favorites:
            LinearGradient(
                colors: [
                    Color(red: 0.99, green: 0.25, blue: 0.45),
                    Color(red: 0.72, green: 0.14, blue: 0.40),
                    baseFill,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .opacity(0.88)
        case .recent:
            LinearGradient(
                colors: [
                    Color(red: 0.22, green: 0.48, blue: 0.98),
                    Color(red: 0.14, green: 0.28, blue: 0.72),
                    baseFill,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .opacity(0.88)
        case .cover(let url, let seed):
            AmbientBlurredCoverTexture(url: url, seed: seed)
        }
    }
}

private struct AmbientBlurredCoverTexture: View {
    let url: String
    let seed: String
    @AuraState private var loadedImage: PlatformImage? = nil
    @AuraState private var loadedKey: String = ""

    private var normalizedURL: String {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var body: some View {
        let norm = normalizedURL
        let taskKey = "ambient|\(norm)"
        let image: PlatformImage? = {
            if loadedKey == taskKey, let loadedImage { return loadedImage }
            return ArtworkStore.shared.cachedImage(forURL: norm, maxPixel: 256)
        }()

        ZStack {
            ArtworkPalette.gradient(for: seed)
                .opacity(0.55)
            if let image {
                Color.clear
                    .overlay {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .scaleEffect(1.22)
                    .saturation(1.38)
                    .blur(radius: 44)
                    .clipped()
                    .opacity(0.82)
                    .drawingGroup()
                    .transition(.opacity)
            }
        }
        .clipped()
        .task(id: taskKey) {
            guard !norm.isEmpty else { return }
            if let cached = ArtworkStore.shared.cachedImage(forURL: norm, maxPixel: 256) {
                loadedImage = cached
                loadedKey = taskKey
                return
            }
            let decoded = await ArtworkStore.shared.image(forURL: norm, maxPixel: 256)
            if !Task.isCancelled, let decoded {
                withAnimation(.easeOut(duration: 0.30)) {
                    loadedImage = decoded
                    loadedKey = taskKey
                }
            }
        }
    }
}

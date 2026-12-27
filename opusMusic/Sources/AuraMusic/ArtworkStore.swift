import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import SwiftUI

// MARK: - Perceptual Color Math (sRGB / Linear / OKLab / APCA)

enum CoverColorMath {
    static func sRGBToLinear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    static func linearToSRGB(_ value: Double) -> Double {
        let v = min(max(value, 0), 1)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055
    }

    static func linearToOKLab(r: Double, g: Double, b: Double) -> (l: Double, a: Double, b: Double) {
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    static func oklabToLinearSRGB(l: Double, a: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let lRoot = l + 0.3963377774 * a + 0.2158037573 * b
        let mRoot = l - 0.1055613458 * a - 0.0638541728 * b
        let sRoot = l - 0.0894841775 * a - 1.2914855480 * b
        let l3 = lRoot * lRoot * lRoot
        let m3 = mRoot * mRoot * mRoot
        let s3 = sRoot * sRoot * sRoot
        return (
            r: 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
            g: -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
            b: -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
        )
    }

    static func apcaLuminance(linearRed r: Double, green g: Double, blue b: Double) -> Double {
        let rc = pow(linearToSRGB(r), 2.4)
        let gc = pow(linearToSRGB(g), 2.4)
        let bc = pow(linearToSRGB(b), 2.4)
        return 0.2126729 * rc + 0.7151522 * gc + 0.0721750 * bc
    }

    static func apcaContrast(text: Double, background: Double) -> Double {
        func clamp(_ y: Double) -> Double {
            let clamped = max(0, y)
            return clamped > 0.022 ? clamped : clamped + pow(0.022 - clamped, 1.414)
        }
        let yText = clamp(text)
        let yBg = clamp(background)
        guard abs(yBg - yText) >= 0.0005 else { return 0 }
        if yBg > yText {
            let sapc = (pow(yBg, 0.56) - pow(yText, 0.57)) * 1.14
            return sapc < 0.1 ? 0 : (sapc - 0.027) * 100
        }
        let sapc = (pow(yBg, 0.65) - pow(yText, 0.62)) * 1.14
        return sapc > -0.1 ? 0 : (sapc + 0.027) * 100
    }
}

struct CoverBackdropColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    static let dailyMix = CoverBackdropColor(red: 223.0 / 255.0, green: 79.0 / 255.0, blue: 130.0 / 255.0)
    static let radarMix = CoverBackdropColor(red: 247.0 / 255.0, green: 83.0 / 255.0, blue: 45.0 / 255.0)
    static let favorites = CoverBackdropColor(red: 204.0 / 255.0, green: 42.0 / 255.0, blue: 86.0 / 255.0)
    static let recent = CoverBackdropColor(red: 36.0 / 255.0, green: 74.0 / 255.0, blue: 172.0 / 255.0)

    private static let fallbackSeeds: [CoverBackdropColor] = [
        CoverBackdropColor(red: 0.24, green: 0.20, blue: 0.34),
        CoverBackdropColor(red: 0.14, green: 0.22, blue: 0.36),
        CoverBackdropColor(red: 0.34, green: 0.18, blue: 0.24),
        CoverBackdropColor(red: 0.14, green: 0.28, blue: 0.28),
        CoverBackdropColor(red: 0.28, green: 0.22, blue: 0.18),
        CoverBackdropColor(red: 0.22, green: 0.18, blue: 0.30),
    ]

    static func fallback(seed: String) -> CoverBackdropColor {
        var hash: UInt32 = 2_166_136_261
        for scalar in seed.unicodeScalars {
            hash = (hash &* 31 &+ scalar.value) & 0x7FFF_FFFF
        }
        return fallbackSeeds[Int(hash) % fallbackSeeds.count]
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    var linearRGB: (Double, Double, Double) {
        (
            CoverColorMath.sRGBToLinear(red),
            CoverColorMath.sRGBToLinear(green),
            CoverColorMath.sRGBToLinear(blue)
        )
    }

    var chroma: Double {
        max(red, green, blue) - min(red, green, blue)
    }

    /// Uses APCA perceptual contrast so saturated mid-tones keep crisp white text.
    var colorScheme: ColorScheme {
        let (r, g, b) = linearRGB
        let bg = CoverColorMath.apcaLuminance(linearRed: r, green: g, blue: b)
        let white = abs(CoverColorMath.apcaContrast(text: 1, background: bg))
        let black = abs(CoverColorMath.apcaContrast(text: 0, background: bg))
        return white >= black ? .dark : .light
    }

    func dimmed(by factor: Double) -> Color {
        let (r, g, b) = linearRGB
        let linearFactor = pow(max(0, factor), 2.2)
        return Color(.sRGBLinear, red: r * linearFactor, green: g * linearFactor, blue: b * linearFactor)
    }

    struct Cluster: Sendable {
        let color: CoverBackdropColor
        let weight: Double
    }

    nonisolated static func clusters(from cgImage: CGImage, context: CIContext) -> [Cluster] {
        autoreleasepool {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
            let input = CIImage(cgImage: cgImage)
            let maxDim = max(input.extent.width, input.extent.height)
            guard maxDim > 0 else { return [] }
            let scale = min(1, 128.0 / maxDim)
            let reduced = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let filter = CIFilter.kMeans()
            filter.inputImage = reduced
            filter.extent = reduced.extent
            filter.count = 8
            filter.passes = 10
            filter.perceptual = false
            guard let output = filter.outputImage else { return [] }
            var weighted = [Float](repeating: 0, count: 32)
            context.render(output, toBitmap: &weighted, rowBytes: 128,
                           bounds: output.extent, format: .RGBAf, colorSpace: space)
            var colors = [Float](repeating: 0, count: 32)
            context.render(output.settingAlphaOne(in: output.extent), toBitmap: &colors, rowBytes: 128,
                           bounds: output.extent, format: .RGBAf, colorSpace: space)
            return (0..<8).compactMap { idx in
                let base = idx * 4
                let w = Double(weighted[base + 3])
                guard w > 0 else { return nil }
                let c = CoverBackdropColor(
                    red: min(1, max(0, Double(colors[base]))),
                    green: min(1, max(0, Double(colors[base + 1]))),
                    blue: min(1, max(0, Double(colors[base + 2])))
                )
                return Cluster(color: c, weight: w)
            }
        }
    }

    nonisolated static func extractDominant(from cgImage: CGImage, context: CIContext) -> CoverBackdropColor? {
        clusters(from: cgImage, context: context).max { $0.weight < $1.weight }?.color
    }

    nonisolated static func extractArtistTheme(from cgImage: CGImage, context: CIContext) -> CoverBackdropColor? {
        let all = clusters(from: cgImage, context: context)
        let accents = all.filter { $0.weight >= 0.04 && $0.color.chroma >= 0.10 }
        let selected = accents.max { $0.weight * $0.color.chroma < $1.weight * $1.color.chroma }
            ?? all.max { $0.weight < $1.weight }
        guard let color = selected?.color else { return nil }
        let (r, g, b) = color.linearRGB
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let scale = luminance > 0.14 ? 0.14 / luminance : 1.0
        return CoverBackdropColor(
            red: CoverColorMath.linearToSRGB(r * scale),
            green: CoverColorMath.linearToSRGB(g * scale),
            blue: CoverColorMath.linearToSRGB(b * scale)
        )
    }
}

struct CoverPagePalette: Equatable, Sendable {
    let backdrop: CoverBackdropColor
    let isDark: Bool
    let colorScheme: ColorScheme
    let background: Color
    let primaryText: Color
    let secondaryText: Color
    let iconColor: Color
    let separator: Color
    let controlFill: Color
    let highlight: Color
    let playButtonBackground: Color
    let playButtonForeground: Color

    init(backdrop: CoverBackdropColor, forceDark: Bool = false) {
        self.backdrop = backdrop
        let dark = forceDark || (backdrop.colorScheme == .dark)
        self.isDark = dark
        self.colorScheme = dark ? .dark : .light
        self.background = backdrop.color
        self.primaryText = dark ? Color.white : Color(white: 0.07)
        self.playButtonBackground = dark ? Color.white : Color(white: 0.08)
        self.playButtonForeground = backdrop.color

        let (lr, lg, lb) = backdrop.linearRGB
        let lab = CoverColorMath.linearToOKLab(r: lr, g: lg, b: lb)
        let bgY = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb

        let textChroma = 0.28
        let perceptualSecL = dark ? (lab.l + (1 - lab.l) * 0.64) : (lab.l * 0.56)
        let contrastSecL = Self.lightnessForContrast(target: 4.5, l0: lab.l, a0: lab.a, b0: lab.b, bgY: bgY, isDark: dark, chromaScale: textChroma)
        let secondaryL = dark ? min(0.92, max(perceptualSecL, contrastSecL)) : max(0.24, min(perceptualSecL, contrastSecL))
        self.secondaryText = Self.colorFromOKLab(l: secondaryL, a0: lab.a, b0: lab.b, chromaScale: textChroma)

        let iconChroma = 0.32
        let perceptualIconL = lab.l + (secondaryL - lab.l) * 0.80
        let contrastIconL = Self.lightnessForContrast(target: 3.1, l0: lab.l, a0: lab.a, b0: lab.b, bgY: bgY, isDark: dark, chromaScale: iconChroma)
        let iconL: Double = dark
            ? min(max(lab.l, secondaryL - 0.04), max(perceptualIconL, contrastIconL))
            : max(min(lab.l, secondaryL + 0.04), min(perceptualIconL, contrastIconL))
        self.iconColor = Self.colorFromOKLab(l: iconL, a0: lab.a, b0: lab.b, chromaScale: iconChroma)

        self.separator = Self.surfaceColor(delta: 0.11, darkBoost: 0.16, chromaScale: 0.65, lab: lab, isDark: dark)
        self.controlFill = Self.surfaceColor(delta: 0.08, darkBoost: 0.15, chromaScale: 0.72, lab: lab, isDark: dark)
        self.highlight = Self.surfaceColor(delta: 0.065, darkBoost: 0.13, chromaScale: 0.78, lab: lab, isDark: dark)
    }

    private static func surfaceColor(
        delta: Double,
        darkBoost: Double,
        chromaScale: Double,
        lab: (l: Double, a: Double, b: Double),
        isDark: Bool
    ) -> Color {
        let targetL: Double
        if isDark {
            let nearBlack = max(0, 1 - lab.l / 0.35)
            targetL = min(0.96, lab.l + delta + darkBoost * nearBlack)
        } else {
            targetL = max(0.04, lab.l - delta)
        }
        return colorFromOKLab(l: targetL, a0: lab.a, b0: lab.b, chromaScale: chromaScale)
    }

    private static func lightnessForContrast(
        target: Double,
        l0: Double,
        a0: Double,
        b0: Double,
        bgY: Double,
        isDark: Bool,
        chromaScale: Double
    ) -> Double {
        var low = isDark ? l0 : 0.0
        var high = isDark ? 1.0 : l0
        for _ in 0..<14 {
            let mid = (low + high) * 0.5
            let lin = inGamutLinear(l: mid, a: a0 * chromaScale, b: b0 * chromaScale)
            let y = 0.2126 * lin.r + 0.7152 * lin.g + 0.0722 * lin.b
            let cr = (max(y, bgY) + 0.05) / (min(y, bgY) + 0.05)
            if isDark {
                if cr < target { low = mid } else { high = mid }
            } else {
                if cr < target { high = mid } else { low = mid }
            }
        }
        return isDark ? high : low
    }

    private static func colorFromOKLab(l: Double, a0: Double, b0: Double, chromaScale: Double) -> Color {
        let lin = inGamutLinear(l: l, a: a0 * chromaScale, b: b0 * chromaScale)
        return Color(
            .sRGB,
            red: CoverColorMath.linearToSRGB(lin.r),
            green: CoverColorMath.linearToSRGB(lin.g),
            blue: CoverColorMath.linearToSRGB(lin.b)
        )
    }

    private static func inGamutLinear(l: Double, a: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let cl = min(1, max(0, l))
        let direct = CoverColorMath.oklabToLinearSRGB(l: cl, a: a, b: b)
        if direct.r >= 0 && direct.r <= 1 && direct.g >= 0 && direct.g <= 1 && direct.b >= 0 && direct.b <= 1 {
            return direct
        }
        var low = 0.0
        var high = 1.0
        for _ in 0..<12 {
            let mid = (low + high) * 0.5
            let c = CoverColorMath.oklabToLinearSRGB(l: cl, a: a * mid, b: b * mid)
            if c.r >= 0 && c.r <= 1 && c.g >= 0 && c.g <= 1 && c.b >= 0 && c.b <= 1 {
                low = mid
            } else {
                high = mid
            }
        }
        let m = CoverColorMath.oklabToLinearSRGB(l: cl, a: a * low, b: b * low)
        return (min(1, max(0, m.r)), min(1, max(0, m.g)), min(1, max(0, m.b)))
    }
}

private struct CoverPagePaletteKey: EnvironmentKey {
    static let defaultValue: CoverPagePalette? = nil
}

extension EnvironmentValues {
    var coverPagePalette: CoverPagePalette? {
        get { self[CoverPagePaletteKey.self] }
        set { self[CoverPagePaletteKey.self] = newValue }
    }
}

// MARK: - Progressive Lower-Edge Softened Cover Renderer

enum ArtworkSoftenedCoverRenderer {
    nonisolated static func renderSoftened(
        cgImage: CGImage,
        targetWidth: Int,
        coverHeight: Int,
        totalHeight: Int,
        context: CIContext
    ) -> PlatformImage? {
        guard targetWidth > 0, coverHeight > 0, totalHeight >= coverHeight,
              cgImage.width > 0, cgImage.height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let w = CGFloat(targetWidth)
        let h = CGFloat(totalHeight)
        let canvasRect = CGRect(x: 0, y: 0, width: w, height: h)

        // Preserve exact original aspect ratio inside a centered upper hero region
        // (zero cropping, zero zooming, zero distortion for 1:1, 16:9, 3:4, etc.).
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        let srcAspect = srcW / srcH
        let maxBoxW: CGFloat = srcAspect > 1.15 ? (w * 0.78) : (w * 0.63)
        let maxBoxH: CGFloat = h * 0.54
        let fit = min(maxBoxW / srcW, maxBoxH / srcH)
        let drawW = max(1, srcW * fit)
        let drawH = max(1, srcH * fit)
        let drawX = (w - drawW) * 0.5
        let centerFromTop = h * 0.415
        let topFromTop = centerFromTop - drawH * 0.5
        let drawY = h - topFromTop - drawH // CG bottom-left origin
        let coverRect = CGRect(x: drawX, y: drawY, width: drawW, height: drawH)

        guard let cgCtx = CGContext(
            data: nil,
            width: targetWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        cgCtx.interpolationQuality = .high

        // 5x5 seamless mirrored tiling around `coverRect` so all 4 sides and corners
        // radiate outward with C0 color continuity to every edge of the canvas.
        for iy in -2...2 {
            for ix in -2...2 {
                let tileRect = CGRect(
                    x: drawX + CGFloat(ix) * drawW,
                    y: drawY + CGFloat(iy) * drawH,
                    width: drawW,
                    height: drawH
                )
                guard tileRect.intersects(canvasRect) else { continue }
                cgCtx.saveGState()
                cgCtx.clip(to: tileRect)
                let flipX = (abs(ix) % 2) == 1
                let flipY = (abs(iy) % 2) == 1
                cgCtx.translateBy(
                    x: flipX ? tileRect.maxX : tileRect.minX,
                    y: flipY ? tileRect.maxY : tileRect.minY
                )
                cgCtx.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
                cgCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: drawW, height: drawH))
                cgCtx.restoreGState()
            }
        }

        guard let baseCG = cgCtx.makeImage() else { return nil }
        let input = CIImage(cgImage: baseCG)
        let extent = input.extent
        let scale = max(1.0, w / 390.0)

        func makeMask(insetFrac: CGFloat, cornerFrac: CGFloat, blurRadius: CGFloat) -> CIImage? {
            let graySpace = CGColorSpaceCreateDeviceGray()
            guard let maskCtx = CGContext(
                data: nil,
                width: targetWidth,
                height: totalHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return nil
            }
            maskCtx.setFillColor(gray: 1.0, alpha: 1.0)
            maskCtx.fill(canvasRect)

            let insetRect = coverRect.insetBy(dx: drawW * insetFrac, dy: drawH * insetFrac)
            if insetRect.width > 1 && insetRect.height > 1 {
                let corner = min(insetRect.width, insetRect.height) * cornerFrac
                let path = CGPath(
                    roundedRect: insetRect,
                    cornerWidth: corner,
                    cornerHeight: corner,
                    transform: nil
                )
                maskCtx.setFillColor(gray: 0.0, alpha: 1.0)
                maskCtx.addPath(path)
                maskCtx.fillPath()
            }
            guard let maskCG = maskCtx.makeImage() else { return nil }
            return CIImage(cgImage: maskCG)
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                .cropped(to: extent)
        }

        // 3-stage progressive optical blur gradient (0 -> 7 -> 19 -> 42pt) that gently
        // feathers ~5% of the cover's outer rim to completely dissolve rectangular edges
        // while keeping the core original cover sharp at its exact aspect ratio.
        guard let mask1 = makeMask(insetFrac: 0.05, cornerFrac: 0.10, blurRadius: 13.0 * scale),
              let mask2 = makeMask(insetFrac: 0.01, cornerFrac: 0.12, blurRadius: 20.0 * scale),
              let mask3 = makeMask(insetFrac: -0.04, cornerFrac: 0.16, blurRadius: 32.0 * scale) else {
            return PlatformImage.from(cgImage: baseCG)
        }

        let clamped = input.clampedToExtent()
        let blur1 = clamped
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 7.0 * scale])
            .cropped(to: extent)
        let blur2 = clamped
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 19.0 * scale])
            .cropped(to: extent)
        let blur3 = clamped
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 42.0 * scale])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.18])
            .cropped(to: extent)

        let stage1 = blur1.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: input,
            kCIInputMaskImageKey: mask1,
        ])
        let stage2 = blur2.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: stage1,
            kCIInputMaskImageKey: mask2,
        ])
        let composed = blur3.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: stage2,
            kCIInputMaskImageKey: mask3,
        ]).cropped(to: extent)

        guard let rendered = context.createCGImage(composed, from: extent) else {
            return PlatformImage.from(cgImage: baseCG)
        }
        return PlatformImage.from(cgImage: rendered)
    }
}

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
    private let softenedCoverCache = NSCache<NSString, PlatformImage>()
    private var dominantColors: [String: CoverBackdropColor] = [:]
    private var artistThemes: [String: CoverBackdropColor] = [:]
    private var inflight: [String: Task<PlatformImage?, Never>] = [:]
    private var backdropInflight: [String: Task<PlatformImage?, Never>] = [:]
    private var dominantInflight: [String: Task<CoverBackdropColor?, Never>] = [:]
    private var artistThemeInflight: [String: Task<CoverBackdropColor?, Never>] = [:]
    private var softenedInflight: [String: Task<PlatformImage?, Never>] = [:]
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
        // Full-bleed softened detail covers are bounded to 24 MB / 24 items.
        softenedCoverCache.totalCostLimit = 24 * 1024 * 1024
        softenedCoverCache.countLimit = 24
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

    // MARK: - Full-Screen Cover Backdrop Colors & Softened Hero Cache

    func cachedDominantColor(forURL url: String) -> CoverBackdropColor? {
        guard !url.isEmpty else { return nil }
        return dominantColors["url:" + url]
    }

    func cachedDominantColor(for track: Track) -> CoverBackdropColor? {
        dominantColors[Self.cacheKey(for: track)]
    }

    func dominantColor(forURL url: String) async -> CoverBackdropColor? {
        guard !url.isEmpty else { return nil }
        let key = "url:" + url
        if let cached = dominantColors[key] { return cached }
        if let existing = dominantInflight[key] { return await existing.value }
        let task = Task { [weak self] () -> CoverBackdropColor? in
            guard let self else { return nil }
            guard let source = await self.image(forURL: url, maxPixel: 128),
                  let cg = source.underlyingCGImage else { return nil }
            let color = await Task.detached(priority: .utility) {
                CoverBackdropColor.extractDominant(from: cg, context: Self.backdropCIContext)
            }.value
            if let color { self.dominantColors[key] = color }
            return color
        }
        dominantInflight[key] = task
        let result = await task.value
        dominantInflight[key] = nil
        return result
    }

    func dominantColor(for track: Track) async -> CoverBackdropColor? {
        let key = Self.cacheKey(for: track)
        if let cached = dominantColors[key] { return cached }
        if let existing = dominantInflight[key] { return await existing.value }
        let task = Task { [weak self] () -> CoverBackdropColor? in
            guard let self else { return nil }
            guard let source = await self.image(for: track, maxPixel: 128),
                  let cg = source.underlyingCGImage else { return nil }
            let color = await Task.detached(priority: .utility) {
                CoverBackdropColor.extractDominant(from: cg, context: Self.backdropCIContext)
            }.value
            if let color { self.dominantColors[key] = color }
            return color
        }
        dominantInflight[key] = task
        let result = await task.value
        dominantInflight[key] = nil
        return result
    }

    func cachedArtistTheme(forURL url: String) -> CoverBackdropColor? {
        guard !url.isEmpty else { return nil }
        return artistThemes["url:" + url]
    }

    func artistTheme(forURL url: String) async -> CoverBackdropColor? {
        guard !url.isEmpty else { return nil }
        let key = "url:" + url
        if let cached = artistThemes[key] { return cached }
        if let existing = artistThemeInflight[key] { return await existing.value }
        let task = Task { [weak self] () -> CoverBackdropColor? in
            guard let self else { return nil }
            guard let source = await self.image(forURL: url, maxPixel: 128),
                  let cg = source.underlyingCGImage else { return nil }
            let color = await Task.detached(priority: .utility) {
                CoverBackdropColor.extractArtistTheme(from: cg, context: Self.backdropCIContext)
            }.value
            if let color { self.artistThemes[key] = color }
            return color
        }
        artistThemeInflight[key] = task
        let result = await task.value
        artistThemeInflight[key] = nil
        return result
    }

    func cachedSoftenedCover(forURL url: String, bucketWidth: Int, coverHeight: Int) -> PlatformImage? {
        guard !url.isEmpty else { return nil }
        return softenedCoverCache.object(forKey: "radial3|\(url)|\(bucketWidth)x\(coverHeight)" as NSString)
    }

    func softenedCover(forURL url: String, bucketWidth: Int, coverHeight: Int, totalHeight: Int) async -> PlatformImage? {
        guard !url.isEmpty else { return nil }
        let key = "radial3|\(url)|\(bucketWidth)x\(coverHeight)"
        if let cached = softenedCoverCache.object(forKey: key as NSString) { return cached }
        if let existing = softenedInflight[key] { return await existing.value }
        let task = Task { [weak self] () -> PlatformImage? in
            guard let self else { return nil }
            let fetchPx = min(1280, max(768, bucketWidth))
            guard let source = await self.image(forURL: url, maxPixel: fetchPx),
                  let cg = source.underlyingCGImage else { return nil }
            let rendered = await Task.detached(priority: .utility) {
                ArtworkSoftenedCoverRenderer.renderSoftened(
                    cgImage: cg,
                    targetWidth: bucketWidth,
                    coverHeight: coverHeight,
                    totalHeight: totalHeight,
                    context: Self.backdropCIContext
                )
            }.value
            if let rendered {
                self.softenedCoverCache.setObject(rendered, forKey: key as NSString, cost: rendered.estimatedPixelCost)
            }
            return rendered
        }
        softenedInflight[key] = task
        let result = await task.value
        softenedInflight[key] = nil
        return result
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

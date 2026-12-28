import AppKit
import CoreGraphics
import CoreImage
import CoreText
import Foundation

// Native macOS CoreGraphics + CoreText + AppKit 60fps compositor for Opus launch film & README stills.
// Usage:
//   ./promo_render --stills --shots promo/work/shots --icon opusMusic/Resources/OpusIcon.png --media docs/media
//   ./promo_render --movie  --shots promo/work/shots --icon opusMusic/Resources/OpusIcon.png --out promo/work/picture.mp4

let W = 1920
let H = 1080
let FPS = 60
let DURATION = 26.0
let TOTAL_FRAMES = Int(DURATION * Double(FPS)) // 1560
let BPM = 118.0
let BEAT_SEC = 60.0 / BPM

// MARK: - Easing & Math

@inline(__always) func clamp(_ x: Double, _ a: Double = 0.0, _ b: Double = 1.0) -> Double {
    min(b, max(a, x))
}

@inline(__always) func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}

@inline(__always) func prog(_ t: Double, _ t0: Double, _ t1: Double) -> Double {
    clamp((t - t0) / max(1e-6, t1 - t0))
}

@inline(__always) func easeOutCubic(_ x: Double) -> Double {
    let u = 1.0 - clamp(x)
    return 1.0 - u * u * u
}

@inline(__always) func easeInOutCubic(_ x: Double) -> Double {
    let u = clamp(x)
    return u < 0.5 ? 4.0 * u * u * u : 1.0 - pow(-2.0 * u + 2.0, 3.0) / 2.0
}

@inline(__always) func easeOutQuint(_ x: Double) -> Double {
    let u = 1.0 - clamp(x)
    return 1.0 - u * u * u * u * u
}

@inline(__always) func easeOutBack(_ x: Double, _ s: Double = 1.25) -> Double {
    let u = clamp(x) - 1.0
    return 1.0 + u * u * ((s + 1.0) * u + s)
}

@inline(__always) func beatPhase(_ t: Double) -> Double {
    let f = (t / BEAT_SEC).truncatingRemainder(dividingBy: 1.0)
    return f < 0 ? f + 1.0 : f
}

@inline(__always) func beatPulse(_ t: Double, decay: Double = 5.5) -> Double {
    exp(-beatPhase(t) * decay)
}

// MARK: - Image Loading

func loadCGImage(_ path: String) -> CGImage? {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func makeSoftAuraImage(width: Int, height: Int, blobs: [(cx: Double, cy: Double, r: Double, rCol: Double, gCol: Double, bCol: Double, a: Double)]) -> CGImage? {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setFillColor(red: 0.035, green: 0.035, blue: 0.052, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    for b in blobs {
        let colors = [
            CGColor(red: b.rCol, green: b.gCol, blue: b.bCol, alpha: b.a),
            CGColor(red: b.rCol, green: b.gCol, blue: b.bCol, alpha: b.a * 0.28),
            CGColor(red: b.rCol, green: b.gCol, blue: b.bCol, alpha: 0.0)
        ] as CFArray
        let locs: [CGFloat] = [0.0, 0.48, 1.0]
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locs) {
            let center = CGPoint(x: b.cx * Double(width), y: b.cy * Double(height))
            ctx.drawRadialGradient(
                grad, startCenter: center, startRadius: 0,
                endCenter: center, endRadius: b.r * Double(max(width, height)),
                options: [.drawsAfterEndLocation]
            )
        }
    }
    return ctx.makeImage()
}

// MARK: - Drawing Primitives (Top-Left Logical Coordinates via flipped helper)

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawImageFill(_ ctx: CGContext, img: CGImage, in rect: CGRect, radius: CGFloat = 0, alpha: Double = 1.0) {
    guard alpha > 0.002 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))
    if radius > 0 {
        ctx.addPath(roundedPath(rect, radius: radius))
        ctx.clip()
    }
    ctx.interpolationQuality = .high
    let iw = CGFloat(img.width)
    let ih = CGFloat(img.height)
    let scale = max(rect.width / max(1, iw), rect.height / max(1, ih))
    let dw = iw * scale
    let dh = ih * scale
    let dx = rect.midX - dw * 0.5
    let dy = rect.midY - dh * 0.5
    ctx.draw(img, in: CGRect(x: dx, y: dy, width: dw, height: dh))
    ctx.restoreGState()
}

func drawImageFit(_ ctx: CGContext, img: CGImage, in rect: CGRect, radius: CGFloat = 0, alpha: Double = 1.0) {
    guard alpha > 0.002 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))
    if radius > 0 {
        ctx.addPath(roundedPath(rect, radius: radius))
        ctx.clip()
    }
    ctx.interpolationQuality = .high
    let iw = CGFloat(img.width)
    let ih = CGFloat(img.height)
    let scale = min(rect.width / max(1, iw), rect.height / max(1, ih))
    let dw = iw * scale
    let dh = ih * scale
    let dx = rect.midX - dw * 0.5
    let dy = rect.midY - dh * 0.5
    ctx.draw(img, in: CGRect(x: dx, y: dy, width: dw, height: dh))
    ctx.restoreGState()
}

func drawTextCentered(
    _ ctx: CGContext,
    _ text: String,
    centerX: CGFloat,
    centerY: CGFloat,
    size: CGFloat,
    weight: NSFont.Weight = .semibold,
    color: CGColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1),
    alpha: Double = 1.0,
    tracking: CGFloat = -0.02
) {
    guard alpha > 0.002 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(cgColor: color) ?? NSColor.white,
        .kern: size * tracking
    ]
    let astr = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(astr)
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    let x = centerX - width * 0.5
    let baselineY = centerY - (ascent - descent) * 0.5
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x, y: baselineY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawGlassWindowFrame(
    _ ctx: CGContext,
    img: CGImage,
    centerX: CGFloat,
    centerY: CGFloat,
    width: CGFloat,
    radius: CGFloat = 22,
    alpha: Double = 1.0,
    shadowOpacity: Double = 0.55,
    shadowRadius: CGFloat = 55,
    glowColor: (Double, Double, Double)? = nil,
    glowAlpha: Double = 0.0
) {
    guard alpha > 0.002 else { return }
    let aspect = CGFloat(img.height) / CGFloat(max(1, img.width))
    let h = width * aspect
    let rect = CGRect(x: centerX - width * 0.5, y: centerY - h * 0.5, width: width, height: h)

    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))

    // Optional tinted ambient halo behind window
    if let gc = glowColor, glowAlpha > 0.01 {
        let colors = [
            CGColor(red: gc.0, green: gc.1, blue: gc.2, alpha: glowAlpha),
            CGColor(red: gc.0, green: gc.1, blue: gc.2, alpha: 0.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: sRGB, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                grad, startCenter: CGPoint(x: rect.midX, y: rect.midY), startRadius: width * 0.12,
                endCenter: CGPoint(x: rect.midX, y: rect.midY), endRadius: width * 0.72,
                options: [.drawsAfterEndLocation]
            )
        }
    }

    // Soft studio drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: shadowRadius, color: CGColor(red: 0, green: 0, blue: 0, alpha: shadowOpacity))
    ctx.setFillColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.0)
    ctx.addPath(roundedPath(rect, radius: radius))
    ctx.fillPath()
    ctx.restoreGState()

    // Window artwork
    drawImageFill(ctx, img: img, in: rect, radius: radius, alpha: 1.0)

    // Crisp specular glass rim
    ctx.addPath(roundedPath(rect.insetBy(dx: 0.75, dy: 0.75), radius: radius - 0.75))
    ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.24)
    ctx.setLineWidth(1.5)
    ctx.strokePath()

    ctx.restoreGState()
}

func drawPhoneFrame(
    _ ctx: CGContext,
    img: CGImage,
    centerX: CGFloat,
    centerY: CGFloat,
    screenWidth: CGFloat,
    angleRad: CGFloat = 0,
    alpha: Double = 1.0,
    shadowOpacity: Double = 0.6
) {
    guard alpha > 0.002 else { return }
    let aspect = CGFloat(img.height) / CGFloat(max(1, img.width))
    let screenH = screenWidth * aspect
    let bezel: CGFloat = max(7, screenWidth * 0.032)
    let outerW = screenWidth + bezel * 2
    let outerH = screenH + bezel * 2
    let outerR = outerW * 0.148
    let innerR = outerR - bezel * 0.82

    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))
    ctx.translateBy(x: centerX, y: centerY)
    ctx.rotate(by: angleRad)

    let outerRect = CGRect(x: -outerW * 0.5, y: -outerH * 0.5, width: outerW, height: outerH)
    let innerRect = CGRect(x: -screenWidth * 0.5, y: -screenH * 0.5, width: screenWidth, height: screenH)

    // Grounded shadow + titanium chassis
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 52, color: CGColor(red: 0, green: 0, blue: 0, alpha: shadowOpacity))
    ctx.setFillColor(red: 0.09, green: 0.095, blue: 0.11, alpha: 1.0)
    ctx.addPath(roundedPath(outerRect, radius: outerR))
    ctx.fillPath()
    ctx.restoreGState()

    // Outer metallic highlight rim
    ctx.addPath(roundedPath(outerRect.insetBy(dx: 1.0, dy: 1.0), radius: outerR - 1.0))
    ctx.setStrokeColor(red: 0.85, green: 0.88, blue: 0.94, alpha: 0.42)
    ctx.setLineWidth(2.2)
    ctx.strokePath()

    // Black glass inner bezel
    ctx.setFillColor(red: 0.015, green: 0.015, blue: 0.02, alpha: 1.0)
    ctx.addPath(roundedPath(outerRect.insetBy(dx: 3.0, dy: 3.0), radius: outerR - 3.0))
    ctx.fillPath()

    // Screenshot
    drawImageFill(ctx, img: img, in: innerRect, radius: innerR, alpha: 1.0)

    // Subtle top gloss sheen on screen
    ctx.saveGState()
    ctx.addPath(roundedPath(innerRect, radius: innerR))
    ctx.clip()
    let sheenColors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.07),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
    ] as CFArray
    if let sg = CGGradient(colorsSpace: sRGB, colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            sg,
            start: CGPoint(x: innerRect.minX, y: innerRect.maxY),
            end: CGPoint(x: innerRect.maxX, y: innerRect.midY),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.restoreGState()
}

func drawIPadFrame(
    _ ctx: CGContext,
    img: CGImage,
    centerX: CGFloat,
    centerY: CGFloat,
    screenHeight: CGFloat,
    angleRad: CGFloat = 0,
    alpha: Double = 1.0
) {
    guard alpha > 0.002 else { return }
    let aspect = CGFloat(img.width) / CGFloat(max(1, img.height))
    let screenWidth = screenHeight * aspect
    let bezel: CGFloat = max(12, min(screenWidth, screenHeight) * 0.028)
    let outerW = screenWidth + bezel * 2
    let outerH = screenHeight + bezel * 2
    let outerR: CGFloat = min(screenWidth, screenHeight) * 0.048
    let innerR: CGFloat = outerR - bezel * 0.55

    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))
    ctx.translateBy(x: centerX, y: centerY)
    ctx.rotate(by: angleRad)

    let outerRect = CGRect(x: -outerW * 0.5, y: -outerH * 0.5, width: outerW, height: outerH)
    let innerRect = CGRect(x: -screenWidth * 0.5, y: -screenHeight * 0.5, width: screenWidth, height: screenHeight)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -28), blur: 58, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.62))
    ctx.setFillColor(red: 0.10, green: 0.105, blue: 0.125, alpha: 1.0)
    ctx.addPath(roundedPath(outerRect, radius: outerR))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(roundedPath(outerRect.insetBy(dx: 1.0, dy: 1.0), radius: outerR - 1.0))
    ctx.setStrokeColor(red: 0.86, green: 0.88, blue: 0.94, alpha: 0.36)
    ctx.setLineWidth(2.2)
    ctx.strokePath()

    ctx.setFillColor(red: 0.015, green: 0.015, blue: 0.02, alpha: 1.0)
    ctx.addPath(roundedPath(outerRect.insetBy(dx: 3.0, dy: 3.0), radius: outerR - 3.0))
    ctx.fillPath()

    drawImageFill(ctx, img: img, in: innerRect, radius: innerR, alpha: 1.0)
    ctx.restoreGState()
}

func drawBeatRipples(_ ctx: CGContext, centerX: CGFloat, centerY: CGFloat, t: Double, maxRadius: CGFloat, color: (Double, Double, Double), count: Int = 5, alpha: Double = 1.0) {
    guard alpha > 0.002 else { return }
    ctx.saveGState()
    let period = BEAT_SEC * 2.0
    for i in 0..<count {
        let phase = ((t / period) + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1.0)
        let p = phase < 0 ? phase + 1.0 : phase
        let radius = maxRadius * CGFloat(0.16 + 0.88 * pow(p, 0.82))
        let ringA = sin(p * .pi) * (1.0 - p * 0.55) * 0.42 * alpha
        let lw = CGFloat(mix(3.2, 0.9, p))
        ctx.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: ringA)
        ctx.setLineWidth(lw)
        ctx.strokeEllipse(in: CGRect(x: centerX - radius, y: centerY - radius, width: radius * 2, height: radius * 2))
    }
    ctx.restoreGState()
}

func drawSpecPill(_ ctx: CGContext, title: String, subtitle: String, centerX: CGFloat, centerY: CGFloat, width: CGFloat, height: CGFloat, accent: (Double, Double, Double), alpha: Double, yOffset: CGFloat) {
    guard alpha > 0.002 else { return }
    let rect = CGRect(x: centerX - width * 0.5, y: centerY - height * 0.5 + yOffset, width: width, height: height)
    ctx.saveGState()
    ctx.setAlpha(CGFloat(clamp(alpha)))

    // Soft glass shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42))
    ctx.setFillColor(red: 0.11, green: 0.115, blue: 0.145, alpha: 0.86)
    ctx.addPath(roundedPath(rect, radius: 28))
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle colored top-edge accent bar
    let dotRect = CGRect(x: rect.minX + 32, y: rect.midY - 6, width: 12, height: 12)
    ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.95)
    ctx.fillEllipse(in: dotRect)

    // Rim stroke
    ctx.addPath(roundedPath(rect.insetBy(dx: 0.75, dy: 0.75), radius: 27.25))
    ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.16)
    ctx.setLineWidth(1.5)
    ctx.strokePath()

    // Left-aligned title + subtitle inside pill
    let titleFont = NSFont.systemFont(ofSize: 30, weight: .semibold)
    let subFont = NSFont.systemFont(ofSize: 20, weight: .regular)
    let ta = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: NSColor.white, .kern: -0.4])
    let sa = NSAttributedString(string: subtitle, attributes: [.font: subFont, .foregroundColor: NSColor(white: 1.0, alpha: 0.62)])
    let tl = CTLineCreateWithAttributedString(ta)
    let sl = CTLineCreateWithAttributedString(sa)
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: rect.minX + 64, y: rect.midY + 6)
    CTLineDraw(tl, ctx)
    ctx.textPosition = CGPoint(x: rect.minX + 64, y: rect.midY - 24)
    CTLineDraw(sl, ctx)

    ctx.restoreGState()
}

// MARK: - Assets Bundle

struct Assets {
    let icon: CGImage
    let macHomeLight: CGImage
    let macHomeDark: CGImage
    let macPlaylist: CGImage
    let macLyrics: CGImage
    let macVinyl: CGImage
    let iosHome: CGImage
    let iosPlaylist: CGImage
    let iosDaily: CGImage
    let iosNowPlaying: CGImage
    let iosLyrics: CGImage
    let ipadHome: CGImage
    let bgObsidian: CGImage
    let bgWarm: CGImage
    let bgCool: CGImage
}

func loadAssets(shotsDir: String, iconPath: String) -> Assets {
    func need(_ p: String) -> CGImage {
        if let img = loadCGImage(p) { return img }
        fputs("ERROR: missing image: \(p)\n", stderr)
        exit(1)
    }
    let icon = need(iconPath)
    let macHomeLight = need("\(shotsDir)/mac_home_light.png")
    let macHomeDark = need("\(shotsDir)/mac_home_dark.png")
    let macPlaylist = loadCGImage("\(shotsDir)/mac_playlist.png") ?? macHomeDark
    let macLyrics = loadCGImage("\(shotsDir)/mac_lyrics.png") ?? macPlaylist
    let macVinyl = loadCGImage("\(shotsDir)/mac_vinyl.png") ?? macLyrics
    let iosHome = need("\(shotsDir)/ios_home.png")
    let iosPlaylist = loadCGImage("\(shotsDir)/ios_playlist.png") ?? iosHome
    let iosDaily = loadCGImage("\(shotsDir)/ios_daily.png") ?? iosHome
    let iosNowPlaying = loadCGImage("\(shotsDir)/ios_nowplaying.png") ?? iosHome
    let iosLyrics = loadCGImage("\(shotsDir)/ios_lyrics.png") ?? iosNowPlaying
    let ipadHome = loadCGImage("\(shotsDir)/ipad_home.png") ?? macHomeDark

    let bgObsidian = makeSoftAuraImage(width: 960, height: 540, blobs: [
        (0.24, 0.72, 0.48, 0.98, 0.22, 0.36, 0.26),
        (0.76, 0.28, 0.52, 0.20, 0.40, 0.95, 0.22),
        (0.52, 0.48, 0.42, 0.45, 0.20, 0.78, 0.14)
    ])!
    let bgWarm = makeSoftAuraImage(width: 960, height: 540, blobs: [
        (0.32, 0.54, 0.52, 0.96, 0.26, 0.34, 0.30),
        (0.74, 0.42, 0.48, 0.98, 0.58, 0.14, 0.24),
        (0.50, 0.18, 0.40, 0.35, 0.14, 0.58, 0.18)
    ])!
    let bgCool = makeSoftAuraImage(width: 960, height: 540, blobs: [
        (0.22, 0.35, 0.52, 0.14, 0.42, 0.98, 0.28),
        (0.78, 0.68, 0.50, 0.72, 0.20, 0.88, 0.22),
        (0.50, 0.52, 0.44, 0.98, 0.22, 0.38, 0.14)
    ])!

    return Assets(
        icon: icon,
        macHomeLight: macHomeLight, macHomeDark: macHomeDark,
        macPlaylist: macPlaylist, macLyrics: macLyrics, macVinyl: macVinyl,
        iosHome: iosHome, iosPlaylist: iosPlaylist, iosDaily: iosDaily,
        iosNowPlaying: iosNowPlaying, iosLyrics: iosLyrics, ipadHome: ipadHome,
        bgObsidian: bgObsidian, bgWarm: bgWarm, bgCool: bgCool
    )
}

// MARK: - Frame Renderer (CoreGraphics bottom-left origin: y=0 bottom, y=1080 top)

func renderFrame(_ ctx: CGContext, a: Assets, frameIdx: Int) {
    let t = Double(frameIdx) / Double(FPS)
    let pulse = beatPulse(t, decay: 6.0)

    // Base fill
    ctx.setFillColor(red: 0.032, green: 0.032, blue: 0.048, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // Beat 1: 0.00 - 3.20 (frames 0..191) — Open-a-Seam + Mark Reveal
    if t < 3.20 {
        let pIn = easeOutQuint(prog(t, 0.0, 0.95))
        let pOut = easeInOutCubic(prog(t, 2.55, 3.20))

        // Background glow breathes softly on beat
        drawImageFill(ctx, img: a.bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.55 + 0.30 * pIn + 0.12 * pulse)

        // Expanding horizontal aperture revealing a subtle soft-tinted glimpse of vinyl behind the seam
        let apP = easeOutCubic(prog(t, 0.0, 0.85))
        let apH = CGFloat(mix(4.0, 420.0, apP))
        let apA = (1.0 - pOut) * 0.22 * easeOutCubic(prog(t, 0.04, 0.55)) * (1.0 - easeInOutCubic(prog(t, 1.35, 2.45)))
        if apA > 0.004 {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 575 - apH * 0.5, width: CGFloat(W), height: apH))
            drawImageFill(ctx, img: a.macVinyl, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: apA)
            ctx.restoreGState()
        }

        // Concentric glass seam rings opening immediately on frame 0
        drawBeatRipples(ctx, centerX: 960, centerY: 575, t: t, maxRadius: CGFloat(mix(260, 760, pIn)), color: (0.98, 0.32, 0.46), count: 4, alpha: 0.65 * (1.0 - pOut * 0.7))

        // Horizontal luminous seam line expanding across the dark stage
        let seamW = CGFloat(mix(140, 1780, easeOutCubic(prog(t, 0.0, 0.65))))
        let seamAlpha = (1.0 - easeInOutCubic(prog(t, 0.55, 1.35))) * 0.92
        if seamAlpha > 0.01 {
            ctx.saveGState()
            ctx.setFillColor(red: 1, green: 0.45, blue: 0.58, alpha: seamAlpha)
            ctx.fill(CGRect(x: 960 - seamW * 0.5, y: 574, width: seamW, height: 2.5))
            ctx.restoreGState()
        }

        // White Liquid Glass Opus icon lifting smoothly into optical center
        let iconScale = CGFloat(mix(0.72, 1.0, easeOutBack(prog(t, 0.08, 0.85), 1.05))) * CGFloat(mix(1.0, 1.16, pOut))
        let iconSize: CGFloat = 176 * iconScale
        let iconRect = CGRect(x: 960 - iconSize * 0.5, y: 635 - iconSize * 0.5 + CGFloat(mix(-24, 0, pIn)), width: iconSize, height: iconSize)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(clamp(pIn * 1.35) * (1.0 - pOut)))
        ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 50, color: CGColor(red: 0.98, green: 0.25, blue: 0.42, alpha: 0.42))
        ctx.addPath(roundedPath(iconRect, radius: iconSize * 0.225))
        ctx.fillPath()
        ctx.restoreGState()
        drawImageFill(ctx, img: a.icon, in: iconRect, radius: iconSize * 0.225, alpha: clamp(pIn * 1.4) * (1.0 - pOut))

        // Concise centered title
        let titleA = easeOutCubic(prog(t, 0.40, 0.95)) * (1.0 - easeInOutCubic(prog(t, 2.48, 3.05)))
        let titleY: CGFloat = 468 + CGFloat(mix(-16, 0, easeOutQuint(prog(t, 0.40, 1.05))))
        drawTextCentered(ctx, "Meet Opus", centerX: 960, centerY: titleY, size: 78, weight: .semibold, alpha: titleA, tracking: -0.025)
        drawTextCentered(ctx, "Native music. Liquid Glass.", centerX: 960, centerY: titleY - 66, size: 30, weight: .regular, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.72), alpha: easeOutCubic(prog(t, 0.72, 1.25)) * (1.0 - easeInOutCubic(prog(t, 2.42, 2.98))), tracking: -0.01)

    // Beat 2: 3.20 - 7.80 (frames 192..467) — macOS Light/Dark Diagonal Liquid Glass Wipe & Ambient Playlist
    } else if t < 7.80 {
        let pIn = easeOutQuint(prog(t, 3.20, 3.85))
        let pWipe = easeInOutCubic(prog(t, 4.35, 5.15))
        let pList = easeInOutCubic(prog(t, 5.55, 6.25))
        let pOut = easeInOutCubic(prog(t, 7.25, 7.80))

        drawImageFill(ctx, img: a.bgCool, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.75 + 0.10 * pulse)

        // Headline (top band)
        let hA = easeOutCubic(prog(t, 3.35, 3.85)) * (1.0 - pOut)
        drawTextCentered(ctx, "Liquid Glass. Native.", centerX: 960, centerY: 974, size: 54, weight: .semibold, alpha: hA, tracking: -0.02)

        // Subtle zoom-push motion throughout the beat
        let baseW: CGFloat = CGFloat(mix(1220, 1300, easeOutCubic(prog(t, 3.20, 7.80)))) * CGFloat(mix(0.92, 1.0, pIn))
        let centerY: CGFloat = 476 + CGFloat(mix(-38, 0, pIn)) + CGFloat(mix(0, 18, pOut))

        if pList < 0.999 {
            let fadeHome = (1.0 - pList) * (1.0 - pOut)
            let aspect = CGFloat(a.macHomeDark.height) / CGFloat(max(1, a.macHomeDark.width))
            let winH = baseW * aspect
            let winRect = CGRect(x: 960 - baseW * 0.5, y: centerY - winH * 0.5, width: baseW, height: winH)

            // Base: Light Mode window
            if pWipe < 0.999 {
                drawGlassWindowFrame(ctx, img: a.macHomeLight, centerX: 960, centerY: centerY, width: baseW, alpha: fadeHome, glowColor: (0.45, 0.65, 0.98), glowAlpha: 0.16)
            }
            // Diagonal clipped wipe: Dark Mode sweeps left-to-right across the window
            if pWipe > 0.001 {
                if pWipe >= 0.999 {
                    drawGlassWindowFrame(ctx, img: a.macHomeDark, centerX: 960, centerY: centerY, width: baseW, alpha: fadeHome, glowColor: (0.98, 0.25, 0.42), glowAlpha: 0.18 + 0.05 * pulse)
                } else {
                    let slant: CGFloat = 180
                    let xCut = CGFloat(mix(Double(winRect.minX - slant), Double(winRect.maxX + slant), pWipe))
                    let poly = CGMutablePath()
                    poly.move(to: CGPoint(x: winRect.minX - slant - 20, y: winRect.minY - 20))
                    poly.addLine(to: CGPoint(x: xCut - slant * 0.5, y: winRect.minY - 20))
                    poly.addLine(to: CGPoint(x: xCut + slant * 0.5, y: winRect.maxY + 20))
                    poly.addLine(to: CGPoint(x: winRect.minX - slant - 20, y: winRect.maxY + 20))
                    poly.closeSubpath()

                    ctx.saveGState()
                    ctx.addPath(roundedPath(winRect, radius: 22))
                    ctx.clip()
                    ctx.addPath(poly)
                    ctx.clip()
                    drawImageFill(ctx, img: a.macHomeDark, in: winRect, radius: 22, alpha: fadeHome)
                    ctx.restoreGState()

                    // Thin luminous specular divider line along the wipe seam
                    ctx.saveGState()
                    ctx.addPath(roundedPath(winRect, radius: 22))
                    ctx.clip()
                    ctx.setStrokeColor(red: 1.0, green: 0.92, blue: 0.96, alpha: 0.85 * fadeHome)
                    ctx.setLineWidth(3.0)
                    ctx.move(to: CGPoint(x: xCut - slant * 0.5, y: winRect.minY))
                    ctx.addLine(to: CGPoint(x: xCut + slant * 0.5, y: winRect.maxY))
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
        }
        if pList > 0.001 {
            let lx = CGFloat(mix(110, 0, pList))
            drawGlassWindowFrame(ctx, img: a.macPlaylist, centerX: 960 + lx, centerY: centerY, width: baseW * 1.02, alpha: pList * (1.0 - pOut), glowColor: (0.98, 0.30, 0.44), glowAlpha: 0.22 + 0.06 * pulse)
        }

    // Beat 3: 7.80 - 12.20 (frames 468..731) — AMLL Word-by-Word Lyrics
    } else if t < 12.20 {
        let pIn = easeOutQuint(prog(t, 7.80, 8.45))
        let pOut = easeInOutCubic(prog(t, 11.65, 12.20))

        drawImageFill(ctx, img: a.bgWarm, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.80 + 0.14 * pulse)

        let hA = easeOutCubic(prog(t, 7.95, 8.45)) * (1.0 - pOut)
        drawTextCentered(ctx, "Every word, on beat.", centerX: 960, centerY: 974, size: 54, weight: .semibold, alpha: hA, tracking: -0.02)

        let winW: CGFloat = CGFloat(mix(1220, 1310, easeOutCubic(prog(t, 7.80, 12.20)))) * CGFloat(mix(0.92, 1.0, pIn))
        let winY: CGFloat = 472 + CGFloat(mix(-28, 0, pIn)) + CGFloat(mix(0, 16, pOut))
        drawGlassWindowFrame(ctx, img: a.macLyrics, centerX: 960, centerY: winY, width: winW, alpha: pIn * (1.0 - pOut), glowColor: (0.98, 0.45, 0.22), glowAlpha: 0.24 + 0.10 * pulse)

    // Beat 4: 12.20 - 16.20 (frames 732..971) — Vinyl Mode & Vinyl-Centered Beat Ripples
    } else if t < 16.20 {
        let pIn = easeOutQuint(prog(t, 12.20, 12.82))
        let pOut = easeInOutCubic(prog(t, 15.65, 16.20))

        let scaleBump = CGFloat(1.0 + 0.012 * pulse)
        let winW: CGFloat = CGFloat(mix(1220, 1310, easeOutCubic(prog(t, 12.20, 16.20)))) * scaleBump

        drawImageFill(ctx, img: a.bgWarm, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.72 + 0.16 * pulse)
        drawBeatRipples(ctx, centerX: 960 + winW * 0.145, centerY: 484 + 24, t: t, maxRadius: 860, color: (1.0, 0.62, 0.26), count: 5, alpha: 0.90 * pIn * (1.0 - pOut))

        let hA = easeOutCubic(prog(t, 12.35, 12.80)) * (1.0 - pOut)
        drawTextCentered(ctx, "Feel the groove.", centerX: 960, centerY: 974, size: 54, weight: .semibold, alpha: hA, tracking: -0.02)

        drawGlassWindowFrame(ctx, img: a.macVinyl, centerX: 960, centerY: 484, width: winW, alpha: pIn * (1.0 - pOut), glowColor: (1.0, 0.56, 0.18), glowAlpha: 0.28 + 0.10 * pulse)

    // Beat 5: 16.20 - 20.80 (frames 972..1247) — iPhone 18 Pro & iPad Pro 13" Depth Sweep (Clean 3-Device Spacing)
    } else if t < 20.80 {
        let pIn = easeOutQuint(prog(t, 16.20, 16.95))
        let pOut = easeInOutCubic(prog(t, 20.22, 20.80))

        drawImageFill(ctx, img: a.bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.85 + 0.09 * pulse)

        let hA = easeOutCubic(prog(t, 16.35, 16.82)) * (1.0 - pOut)
        drawTextCentered(ctx, "Mac. iPhone. iPad.", centerX: 960, centerY: 974, size: 54, weight: .semibold, alpha: hA, tracking: -0.02)

        // Subtle continuous drift
        let drift = easeInOutCubic(prog(t, 16.20, 20.80))

        // iPad Pro 13" portrait sized cleanly by height (zero clipping!)
        let ipadX: CGFloat = CGFloat(mix(1480, 1330, pIn) + mix(0, -16, drift))
        drawIPadFrame(ctx, img: a.ipadHome, centerX: ipadX, centerY: 472, screenHeight: 700, angleRad: 0.02, alpha: pIn * (1.0 - pOut))

        // iPhone 18 Pro (Daily Mix) left
        let p1X: CGFloat = CGFloat(mix(160, 370, pIn) + mix(0, 14, drift))
        drawPhoneFrame(ctx, img: a.iosDaily, centerX: p1X, centerY: 452, screenWidth: 268, angleRad: -0.055, alpha: pIn * (1.0 - pOut))

        // iPhone 18 Pro (Borderless Now Playing) hero center-left
        let p2X: CGFloat = CGFloat(mix(470, 740, pIn) + mix(0, 20, drift))
        let p2Y: CGFloat = 468 + CGFloat(mix(-50, 0, easeOutBack(prog(t, 16.30, 17.05), 0.9)))
        drawPhoneFrame(ctx, img: a.iosNowPlaying, centerX: p2X, centerY: p2Y, screenWidth: 300, angleRad: -0.015, alpha: easeOutCubic(prog(t, 16.30, 16.85)) * (1.0 - pOut))

    // Beat 6: 20.80 - 23.60 (frames 1248..1415) — Rust opusCore Architecture Spec Pills
    } else if t < 23.60 {
        let pIn = easeOutQuint(prog(t, 20.80, 21.30))
        let pOut = easeInOutCubic(prog(t, 23.10, 23.60))

        drawImageFill(ctx, img: a.bgCool, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.72 + 0.12 * pulse)
        let hA = easeOutCubic(prog(t, 20.88, 21.28)) * (1.0 - pOut)
        drawTextCentered(ctx, "Powered by Rust.", centerX: 960, centerY: 858, size: 64, weight: .semibold, alpha: hA, tracking: -0.025)
        drawTextCentered(ctx, "Native SwiftUI  ·  opusCore  ·  Zero Electron", centerX: 960, centerY: 792, size: 28, weight: .regular, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.64), alpha: hA)

        let specs: [(String, String, CGFloat, CGFloat, (Double, Double, Double), Double)] = [
            ("Rust opusCore",     "FFI static engine · Low memory",   640, 565, (1.00, 0.45, 0.25), 20.92),
            ("AMLL Lyrics",       "Word-by-word spring physics",     1280, 565, (0.98, 0.24, 0.42), 21.18),
            ("Hi-Res & Lossless", "Smart multi-source aggregation",   640, 395, (0.28, 0.66, 1.00), 21.44),
            ("Cloud Sync",        "NetEase & Kugou playlists",       1280, 395, (0.68, 0.36, 1.00), 21.70),
        ]
        for (title, sub, cx, cy, col, tStart) in specs {
            let p = easeOutQuint(prog(t, tStart, tStart + 0.48))
            drawSpecPill(ctx, title: title, subtitle: sub, centerX: cx, centerY: cy, width: 580, height: 126, accent: col, alpha: p * pIn * (1.0 - pOut), yOffset: CGFloat(mix(-28, 0, p)))
        }

    // Beat 7: 23.60 - 26.00 (frames 1416..1559) — Locked Brand Signature + 1.58 s Stationary Hold
    } else {
        let pLock = easeOutQuint(prog(t, 23.60, 24.42)) // fully locked & stationary from 24.42s to 26.00s (1.58s hold!)

        drawImageFill(ctx, img: a.bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 0.78)

        let iconSize: CGFloat = 186 * CGFloat(mix(0.88, 1.0, pLock))
        let iconRect = CGRect(x: 960 - iconSize * 0.5, y: 618 - iconSize * 0.5, width: iconSize, height: iconSize)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(pLock))
        ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 52, color: CGColor(red: 0.98, green: 0.24, blue: 0.42, alpha: 0.38))
        ctx.addPath(roundedPath(iconRect, radius: iconSize * 0.225))
        ctx.fillPath()
        ctx.restoreGState()
        drawImageFill(ctx, img: a.icon, in: iconRect, radius: iconSize * 0.225, alpha: pLock)

        drawTextCentered(ctx, "Opus", centerX: 960, centerY: 444, size: 84, weight: .bold, alpha: pLock, tracking: -0.03)
        drawTextCentered(ctx, "v0.7.0  ·  macOS  ·  iOS  ·  iPadOS  ·  MIT License", centerX: 960, centerY: 374, size: 26, weight: .regular, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.65), alpha: easeOutCubic(prog(t, 23.82, 24.42)), tracking: 0.01)
    }
}

// MARK: - PNG Writer

func savePNG(_ img: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fputs("ERROR: failed creating PNG dest \(path)\n", stderr)
        return
    }
    CGImageDestinationAddImage(dest, img, nil)
    if !CGImageDestinationFinalize(dest) {
        fputs("ERROR: failed writing PNG \(path)\n", stderr)
    }
}

func makeCtx(_ w: Int, _ h: Int) -> CGContext {
    CGContext(
        data: nil, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

// MARK: - Stills Export for GitHub README

func renderStills(a: Assets, mediaDir: String) {
    try? FileManager.default.createDirectory(atPath: mediaDir, withIntermediateDirectories: true)

    // 1) hero-showcase.png (2400 x 1260)
    do {
        let cw = 2400, ch = 1260
        let ctx = makeCtx(cw, ch)
        drawImageFill(ctx, img: a.bgObsidian, in: CGRect(x: 0, y: 0, width: cw, height: ch), alpha: 1.0)
        // Subtle diagonal glass highlight
        let lg = CGGradient(colorsSpace: sRGB, colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.05),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(lg, start: CGPoint(x: 0, y: ch), end: CGPoint(x: cw, y: 0), options: [])

        // Header brand lockup
        let iconRect = CGRect(x: 118, y: ch - 196, width: 92, height: 92)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(red: 0.98, green: 0.22, blue: 0.40, alpha: 0.40))
        ctx.addPath(roundedPath(iconRect, radius: 22))
        ctx.fillPath()
        ctx.restoreGState()
        drawImageFill(ctx, img: a.icon, in: iconRect, radius: 22)

        let titleFont = NSFont.systemFont(ofSize: 66, weight: .bold)
        let subFont = NSFont.systemFont(ofSize: 28, weight: .regular)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 234, y: ch - 156)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Opus", attributes: [.font: titleFont, .foregroundColor: NSColor.white, .kern: -1.6])), ctx)
        ctx.textPosition = CGPoint(x: 236, y: ch - 194)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Native Liquid Glass Music Player  ·  macOS · iOS · iPadOS", attributes: [.font: subFont, .foregroundColor: NSColor(white: 1, alpha: 0.72), .kern: -0.2])), ctx)

        // Hero composition: Mac dark + portrait iPad right (no clip!) + iPhone front-left
        drawIPadFrame(ctx, img: a.ipadHome, centerX: 1940, centerY: 505, screenHeight: 740, angleRad: 0.03)
        drawGlassWindowFrame(ctx, img: a.macHomeDark, centerX: 1090, centerY: 505, width: 1280, radius: 24, glowColor: (0.98, 0.26, 0.44), glowAlpha: 0.26)
        drawPhoneFrame(ctx, img: a.iosNowPlaying, centerX: 335, centerY: 425, screenWidth: 310, angleRad: -0.045)

        if let out = ctx.makeImage() {
            savePNG(out, to: "\(mediaDir)/hero-showcase.png")
            print("wrote hero-showcase.png")
        }
    }

    // 2) ios-trio.png (2200 x 1320) — clean real-account Trio (Daily Mix, Borderless Now Playing, Live Lyrics)
    do {
        let cw = 2200, ch = 1320
        let ctx = makeCtx(cw, ch)
        drawImageFill(ctx, img: a.bgCool, in: CGRect(x: 0, y: 0, width: cw, height: ch), alpha: 1.0)
        drawPhoneFrame(ctx, img: a.iosDaily, centerX: 500, centerY: 635, screenWidth: 420, angleRad: -0.055)
        drawPhoneFrame(ctx, img: a.iosLyrics, centerX: 1700, centerY: 635, screenWidth: 420, angleRad: 0.055)
        drawPhoneFrame(ctx, img: a.iosNowPlaying, centerX: 1100, centerY: 660, screenWidth: 470, angleRad: 0.0)
        if let out = ctx.makeImage() {
            savePNG(out, to: "\(mediaDir)/ios-trio.png")
            print("wrote ios-trio.png")
        }
    }

    // 3) Framed Mac & iPad showcase stills
    func framedStill(_ img: CGImage, _ name: String, bg: CGImage, width: CGFloat = 1520, isIPad: Bool = false) {
        let cw = 1800, ch = 1120
        let ctx = makeCtx(cw, ch)
        drawImageFill(ctx, img: bg, in: CGRect(x: 0, y: 0, width: cw, height: ch), alpha: 1.0)
        if isIPad {
            drawIPadFrame(ctx, img: img, centerX: 900, centerY: 560, screenHeight: 920, angleRad: 0)
        } else {
            drawGlassWindowFrame(ctx, img: img, centerX: 900, centerY: 560, width: width, radius: 24, glowColor: (0.98, 0.30, 0.46), glowAlpha: 0.22)
        }
        if let out = ctx.makeImage() {
            savePNG(out, to: "\(mediaDir)/\(name)")
            print("wrote \(name)")
        }
    }

    framedStill(a.macHomeDark, "mac-home.png", bg: a.bgCool)
    framedStill(a.macPlaylist, "mac-playlist.png", bg: a.bgObsidian)
    framedStill(a.macLyrics, "mac-lyrics.png", bg: a.bgWarm)
    framedStill(a.macVinyl, "mac-vinyl.png", bg: a.bgWarm)
    framedStill(a.ipadHome, "ipad-home.png", bg: a.bgObsidian, isIPad: true)

    // 4) video-poster.png (1920 x 1080) — crisp play button poster over hero frame
    do {
        let ctx = makeCtx(W, H)
        drawImageFill(ctx, img: a.bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H), alpha: 1.0)
        drawBeatRipples(ctx, centerX: 960, centerY: 540, t: 1.4, maxRadius: 860, color: (0.98, 0.30, 0.48), count: 5, alpha: 0.45)
        drawGlassWindowFrame(ctx, img: a.macLyrics, centerX: 960, centerY: 515, width: 1360, radius: 24, alpha: 0.90, glowColor: (0.98, 0.34, 0.46), glowAlpha: 0.30)

        // Subtle dark vignette for play button legibility
        ctx.setFillColor(red: 0.03, green: 0.03, blue: 0.05, alpha: 0.36)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

        // Translucent circular Liquid Glass Play button
        let pr: CGFloat = 68
        let pRect = CGRect(x: 960 - pr, y: 540 - pr, width: pr * 2, height: pr * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.92)
        ctx.fillEllipse(in: pRect)
        ctx.restoreGState()

        // Play triangle
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: 944, y: 540 + 28))
        tri.addLine(to: CGPoint(x: 992, y: 540))
        tri.addLine(to: CGPoint(x: 944, y: 540 - 28))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1.0)
        ctx.fillPath()

        drawTextCentered(ctx, "Watch the Opus Launch Film", centerX: 960, centerY: 416, size: 44, weight: .semibold, alpha: 1.0, tracking: -0.02)
        drawTextCentered(ctx, "1080p · 60 fps · 0:28 · Live Capture · Kinetic Type & Ink VFX", centerX: 960, centerY: 366, size: 24, weight: .regular, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.78), alpha: 1.0)

        if let out = ctx.makeImage() {
            savePNG(out, to: "\(mediaDir)/video-poster.png")
            print("wrote video-poster.png")
        }
    }
}

// MARK: - Movie Export (pipes raw RGBA frames directly into FFmpeg Rec.709 H.264)

func renderMovie(a: Assets, outPath: String) {
    let outDir = (outPath as NSString).deletingLastPathComponent
    if !outDir.isEmpty {
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    }

    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    if !FileManager.default.fileExists(atPath: ff.executableURL!.path) {
        ff.executableURL = URL(fileURLWithPath: "/usr/local/bin/ffmpeg")
    }
    ff.arguments = [
        "-y", "-hide_banner", "-loglevel", "error",
        "-f", "rawvideo", "-pix_fmt", "rgba",
        "-s", "\(W)x\(H)", "-r", "\(FPS)", "-i", "-",
        "-vf", "scale=in_range=full:out_color_matrix=bt709:out_range=tv,format=yuv420p,setsar=1,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709",
        "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv",
        "-c:v", "libx264", "-crf", "16", "-preset", "medium", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
        outPath
    ]
    let pipe = Pipe()
    ff.standardInput = pipe
    try! ff.run()

    let fh = pipe.fileHandleForWriting
    let rowBytes = W * 4
    let bufSize = rowBytes * H
    let raw = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 64)
    defer { raw.deallocate() }

    guard let ctx = CGContext(
        data: raw, width: W, height: H,
        bitsPerComponent: 8, bytesPerRow: rowBytes,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("ERROR: failed creating framebuffer\n", stderr)
        exit(1)
    }

    let tStart = Date()
    for i in 0..<TOTAL_FRAMES {
        autoreleasepool {
            renderFrame(ctx, a: a, frameIdx: i)
            let data = Data(bytesNoCopy: raw, count: bufSize, deallocator: .none)
            try? fh.write(contentsOf: data)
        }
        if (i + 1) % 240 == 0 || i == TOTAL_FRAMES - 1 {
            let dt = Date().timeIntervalSince(tStart)
            print(String(format: "rendered %d/%d frames (%.1fs)", i + 1, TOTAL_FRAMES, dt))
            fflush(stdout)
        }
    }
    try? fh.close()
    ff.waitUntilExit()
    if ff.terminationStatus != 0 {
        fputs("ERROR: ffmpeg exited \(ff.terminationStatus)\n", stderr)
        exit(1)
    }
    print("wrote \(outPath)")
}

// MARK: - CLI

let args = CommandLine.arguments
func opt(_ flag: String, default def: String) -> String {
    if let idx = args.firstIndex(of: flag), idx + 1 < args.count { return args[idx + 1] }
    return def
}

let shotsDir = opt("--shots", default: "promo/work/shots")
let iconPath = opt("--icon", default: "opusMusic/Resources/OpusIcon.png")
let assets = loadAssets(shotsDir: shotsDir, iconPath: iconPath)

if args.contains("--stills") {
    renderStills(a: assets, mediaDir: opt("--media", default: "docs/media"))
}
if args.contains("--movie") {
    renderMovie(a: assets, outPath: opt("--out", default: "promo/work/picture.mp4"))
}

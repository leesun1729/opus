import AVFoundation
import CoreMedia
import Foundation

struct BeatEvent: Sendable {
    let time: Double
    let strength: Float
}

/// Pre-computed low-frequency + broadband energy envelope and detected beat
/// timestamps for a local audio track, queried in O(1) / O(log N) per frame
/// by the Now Playing beat-ripple visualizer.
struct BeatAnalysis: Sendable {
    let trackKey: String
    let sampleRateHz: Double
    let energies: [Float]
    let beats: [BeatEvent]

    func energy(at time: Double) -> Float {
        guard !energies.isEmpty, time.isFinite else { return 0.35 }
        let pos = max(0, time) * sampleRateHz
        let idx = Int(pos)
        if idx >= energies.count - 1 {
            return energies.last ?? 0.35
        }
        let frac = Float(pos - Double(idx))
        return energies[idx] * (1 - frac) + energies[idx + 1] * frac
    }

    /// Returns the slice of beat events with `time - maxAge <= beat.time <= time`.
    func recentBeats(at time: Double, maxAge: Double) -> ArraySlice<BeatEvent> {
        guard !beats.isEmpty, time.isFinite else { return [] }
        let minTime = time - maxAge
        // Lower bound for minTime
        var lo = 0
        var hi = beats.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if beats[mid].time < minTime { lo = mid + 1 } else { hi = mid }
        }
        let start = lo
        // Upper bound for time
        lo = start
        hi = beats.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if beats[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        let end = lo
        guard start < end else { return [] }
        return beats[start..<end]
    }
}

/// Decodes a local audio file off the main thread into a lightweight 20 Hz
/// bass-weighted energy envelope and beat-onset list (~20 KB per song), with a
/// bounded LRU cache so replays and prev/next switches are instant.
@MainActor
final class AudioBeatAnalyzer {
    static let shared = AudioBeatAnalyzer()

    private let maxCached = 16
    private var cache: [String: BeatAnalysis] = [:]
    private var cacheOrder: [String] = []
    private var inflight: [String: Task<BeatAnalysis, Never>] = [:]

    private init() {}

    func cached(for key: String) -> BeatAnalysis? {
        cache[key]
    }

    func analyze(
        url: URL,
        key: String,
        fallbackWaveform: [Float],
        duration: Double
    ) async -> BeatAnalysis {
        if let existing = cache[key] {
            return existing
        }
        if let task = inflight[key] {
            return await task.value
        }
        let task = Task { () -> BeatAnalysis in
            let computed = await Task.detached(priority: .utility) {
                await Self.extractBeats(url: url, key: key)
            }.value
            if let computed {
                return computed
            }
            return Self.fallbackAnalysis(key: key, waveform: fallbackWaveform, duration: duration)
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        store(result)
        return result
    }

    private func store(_ analysis: BeatAnalysis) {
        let key = analysis.trackKey
        cache[key] = analysis
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > maxCached {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    // MARK: - Offline PCM beat extraction

    private nonisolated static func extractBeats(url: URL, key: String) async -> BeatAnalysis? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = tracks.first,
              let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }

        let targetSR: Double = 11_025
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: targetSR,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let envHz: Double = 20.0
        let hopSamples = Int((targetSR / envHz).rounded()) // 551 samples (~50ms)
        var rawEnergies: [Float] = []
        rawEnergies.reserveCapacity(4800)

        // Single-pole IIR low-pass (~180 Hz at 11.025 kHz) to emphasize kick/bass transients.
        let lpAlpha: Float = 0.095
        var lpState: Float = 0
        var sumSqBass: Float = 0
        var sumSqFull: Float = 0
        var countInHop = 0

        while reader.status == .reading {
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength >= 4 else { continue }
            let sampleCount = totalLength / MemoryLayout<Float>.size
            ptr.withMemoryRebound(to: Float.self, capacity: sampleCount) { floats in
                for i in 0..<sampleCount {
                    let x = floats[i]
                    lpState += lpAlpha * (x - lpState)
                    sumSqBass += lpState * lpState
                    sumSqFull += x * x
                    countInHop += 1
                    if countInHop >= hopSamples {
                        let inv = 1.0 / Float(countInHop)
                        let bassRms = sqrtf(sumSqBass * inv)
                        let fullRms = sqrtf(sumSqFull * inv)
                        // Blend bass punch (70%) + full-band energy (30%) so both
                        // drum-driven and acoustic/vocal tracks ripple expressively.
                        rawEnergies.append(bassRms * 0.72 + fullRms * 0.28)
                        sumSqBass = 0
                        sumSqFull = 0
                        countInHop = 0
                    }
                }
            }
        }

        if countInHop > hopSamples / 4 {
            let inv = 1.0 / Float(countInHop)
            rawEnergies.append(sqrtf(sumSqBass * inv) * 0.72 + sqrtf(sumSqFull * inv) * 0.28)
        }

        guard rawEnergies.count >= 8 else { return nil }
        return buildAnalysis(key: key, rawEnergies: rawEnergies, envHz: envHz)
    }

    private nonisolated static func fallbackAnalysis(
        key: String,
        waveform: [Float],
        duration: Double
    ) -> BeatAnalysis {
        let dur = max(10, duration)
        if waveform.count >= 8 {
            let hz = Double(waveform.count) / dur
            return buildAnalysis(key: key, rawEnergies: waveform, envHz: max(0.5, hz))
        }
        // Gentle default rhythmic pulse when no PCM or waveform is available yet.
        let count = Int(dur * 2)
        let beats = (0..<count).map { i in
            BeatEvent(time: Double(i) * 0.55, strength: i % 2 == 0 ? 0.65 : 0.42)
        }
        return BeatAnalysis(trackKey: key, sampleRateHz: 2.0, energies: Array(repeating: 0.5, count: max(1, count)), beats: beats)
    }

    private nonisolated static func buildAnalysis(
        key: String,
        rawEnergies: [Float],
        envHz: Double
    ) -> BeatAnalysis {
        // Normalize using 95th percentile so a single spike never crushes the whole track.
        let sorted = rawEnergies.sorted()
        let p95 = max(0.0001, sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))])
        let energies = rawEnergies.map { min(1.0, max(0.0, $0 / p95)) }

        // Spectral/energy flux against a +/-0.35s local moving average.
        let radius = max(2, Int((0.35 * envHz).rounded()))
        var flux = [Float](repeating: 0, count: energies.count)
        var maxFlux: Float = 0.0001

        // Prefix sums for O(N) moving average.
        var prefix = [Float](repeating: 0, count: energies.count + 1)
        for i in 0..<energies.count {
            prefix[i + 1] = prefix[i] + energies[i]
        }
        for i in 0..<energies.count {
            let lo = max(0, i - radius)
            let hi = min(energies.count, i + radius + 1)
            let avg = (prefix[hi] - prefix[lo]) / Float(hi - lo)
            let prev = i > 0 ? energies[i - 1] : energies[i]
            let rise = max(0, energies[i] - prev)
            let excess = max(0, energies[i] - avg * 1.08)
            let f = excess * 0.72 + rise * 0.48
            flux[i] = f
            if f > maxFlux { maxFlux = f }
        }

        let sortedFlux = flux.filter { $0 > 0 }.sorted()
        let fluxThreshold: Float = sortedFlux.isEmpty
            ? 0.08
            : max(0.055, sortedFlux[Int(Double(sortedFlux.count) * 0.55)])

        let minGapFrames = max(1, Int((0.28 * envHz).rounded()))
        var beats: [BeatEvent] = []
        beats.reserveCapacity(energies.count / max(1, minGapFrames))
        var lastBeatIdx = -minGapFrames

        for i in 1..<(flux.count - 1) {
            let f = flux[i]
            guard f >= fluxThreshold,
                  f >= flux[i - 1],
                  f >= flux[i + 1],
                  energies[i] >= 0.14,
                  i - lastBeatIdx >= minGapFrames else { continue }
            let normStrength = min(1.0, max(0.35, 0.35 + 0.65 * (f / maxFlux) * (0.45 + 0.55 * energies[i])))
            beats.append(BeatEvent(time: Double(i) / envHz, strength: normStrength))
            lastBeatIdx = i
        }

        return BeatAnalysis(trackKey: key, sampleRateHz: envHz, energies: energies, beats: beats)
    }
}

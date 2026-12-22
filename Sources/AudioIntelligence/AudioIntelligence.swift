import Foundation
import AVFoundation
import CoreMedia
import CoreTypes
import MediaCore

/// 分析引擎公開介面（ARCHITECTURE.md §2.3）。
public protocol AudioAnalyzer: Sendable {
    func silenceSegments(assetURL: URL, thresholdDB: Float) async throws -> SilenceResult
    func highlightScores(assetURL: URL, weights: ScoreWeights) async throws -> [ScoredSegment]
}

public struct SilenceResult: Sendable {
    public var silences: [TimeRange]
    public var keeps: [TimeRange]
    public var duration: Double
}

public struct ScoreWeights: Sendable {
    public var scene: Double = 0.4
    public var audio: Double = 0.4
    public var face: Double = 0.2
    public init() {}
}

public struct ScoredSegment: Sendable {
    public var start: Double
    public var duration: Double
    public var score: Double
    public var signals: [String: Double]
}

public final class AVAudioAnalyzer: AudioAnalyzer, @unchecked Sendable {
    private let engine = AVTimelineEngine()
    public init() {}

    private static let hopSeconds = 0.05
    private static let sampleRate = 16_000.0

    public func silenceSegments(assetURL: URL, thresholdDB: Float = -38) async throws -> SilenceResult {
        let samples = try await engine.audioSamples(assetURL: assetURL)
        let hop = Int(Self.sampleRate * Self.hopSeconds)
        let frameCount = samples.count / hop
        guard frameCount > 0 else { return SilenceResult(silences: [], keeps: [], duration: 0) }
        var db = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            var sum: Float = 0
            for j in 0..<hop {
                let s = samples[i * hop + j]
                sum += s * s
            }
            let rms = sqrt(sum / Float(hop) + 1e-12)
            db[i] = 20 * log10(rms + 1e-9)
        }
        let total = Double(frameCount) * Self.hopSeconds
        let minSilence = 0.4
        let padding = 0.12
        var ranges: [(Double, Double)] = []
        var start: Double? = nil
        for i in 0..<frameCount {
            let silent = db[i] < thresholdDB
            if silent, start == nil {
                start = Double(i) * Self.hopSeconds
            } else if !silent, let s = start {
                let end = Double(i) * Self.hopSeconds
                if end - s >= minSilence { ranges.append((s, end)) }
                start = nil
            }
        }
        if let s = start, total - s >= minSilence { ranges.append((s, total)) }
        let silences = ranges.map { TimeRange(start: $0.0, duration: $0.1 - $0.0) }
        var keeps: [TimeRange] = []
        var cursor = 0.0
        for (a, b) in ranges {
            let keepEnd = a + padding
            if keepEnd > cursor {
                keeps.append(TimeRange(start: cursor, duration: keepEnd - cursor))
            }
            cursor = max(cursor, b - padding)
        }
        if cursor < total {
            keeps.append(TimeRange(start: cursor, duration: total - cursor))
        }
        keeps = keeps.filter { $0.duration > 0.05 }
        return SilenceResult(silences: silences, keeps: keeps, duration: total)
    }

    public func highlightScores(assetURL: URL, weights: ScoreWeights = ScoreWeights()) async throws -> [ScoredSegment] {
        let asset = AVURLAsset(url: assetURL)
        let total = try await asset.load(.duration).seconds
        guard total > 0 else { return [] }
        // 場景切換：以 2fps 抽幀算平均絕對差（與 Windows 端 scdet 語義對齊的近似）。
        let cuts = try await sceneCuts(asset: asset, total: total)
        // 音量峰值：重用 PCM 分析。
        let silence = try? await silenceSegments(assetURL: assetURL, thresholdDB: -90)
        _ = silence
        let samples = (try? await engine.audioSamples(assetURL: assetURL)) ?? []
        let segmentLen = 3.0
        let count = Int(ceil(total / segmentLen))
        var out: [ScoredSegment] = []
        for i in 0..<count {
            let start = Double(i) * segmentLen
            let dur = min(segmentLen, total - start)
            let sceneHits = cuts.filter { $0 >= start && $0 < start + dur }.count
            let sceneScore = min(1.0, Double(sceneHits) / 2.0)
            var audioScore = 0.0
            if !samples.isEmpty {
                let a = Int(start * Self.sampleRate)
                let b = min(samples.count, Int((start + dur) * Self.sampleRate))
                if b > a {
                    var peak: Float = 0
                    for j in a..<b { peak = max(peak, abs(samples[j])) }
                    let peakDB = 20 * log10(Double(peak) + 1e-9)
                    audioScore = min(1, max(0, (peakDB + 45) / 45))
                }
            }
            // 人臉率訊號需 VisionEngine 逐幀偵測（成本高），v1 權重計入但以場景+音量正規化；
            // signals 欄位如實記錄實際貢獻（不假裝）。
            let wSum = weights.scene + weights.audio
            let score = wSum > 0
                ? (weights.scene * sceneScore + weights.audio * audioScore) / wSum
                : 0
            out.append(ScoredSegment(start: start, duration: dur, score: score,
                                     signals: ["scene": sceneScore, "audio": audioScore]))
        }
        return out.sorted { $0.score > $1.score }
    }

    private func sceneCuts(asset: AVAsset, total: Double) async throws -> [Double] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        var cuts: [Double] = []
        var previous: [Float]? = nil
        var t = 0.5
        while t < total {
            let time = CMTime(seconds: t, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                let gray = grayscaleVector(image)
                if let prev = previous {
                    var diff: Float = 0
                    for i in 0..<min(prev.count, gray.count) { diff += abs(prev[i] - gray[i]) }
                    diff /= Float(min(prev.count, gray.count))
                    if diff > 0.18 { cuts.append(t) }
                }
                previous = gray
            }
            t += 0.5
        }
        return cuts
    }

    private func grayscaleVector(_ image: CGImage) -> [Float] {
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return pixels.map { Float($0) / 255 }
    }
}

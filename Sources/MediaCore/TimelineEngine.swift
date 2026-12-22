import Foundation
import AVFoundation
import CoreImage
import CoreTypes

/// 剪輯引擎公開介面（ARCHITECTURE.md §2.2）。模組層只持有此 protocol。
public protocol TimelineEngine: Sendable {
    /// 由專案參數即時編譯 composition（預覽與匯出共用）。
    func buildComposition(project: ProjectFile,
                          resolveAsset: @escaping @Sendable (AssetRef) -> URL?) async throws -> BuiltTimeline
    func export(project: ProjectFile, preset: ExportPreset,
                resolveAsset: @escaping @Sendable (AssetRef) -> URL?,
                progress: @escaping @Sendable (Double) -> Void) async throws -> URL
    func thumbnail(assetURL: URL, atSeconds: Double, maxSize: CGSize) async throws -> CGImage
    func audioSamples(assetURL: URL) async throws -> [Float]
}

public enum ExportPreset: String, Codable, Sendable {
    case vertical916, landscape169, square11, source
    public var canvasSize: CGSize? {
        switch self {
        case .vertical916: return CGSize(width: 1080, height: 1920)
        case .landscape169: return CGSize(width: 1920, height: 1080)
        case .square11: return CGSize(width: 1080, height: 1080)
        case .source: return nil
        }
    }
}

public struct BuiltTimeline: @unchecked Sendable {
    public var composition: AVMutableComposition
    public var videoComposition: AVMutableVideoComposition?
    public var audioMix: AVMutableAudioMix?
    public var duration: CMTime
}

public final class AVTimelineEngine: TimelineEngine, @unchecked Sendable {
    private let ciContext = CIContext()
    public init() {}

    // MARK: - composition building

    public func buildComposition(project: ProjectFile,
                                 resolveAsset: @escaping @Sendable (AssetRef) -> URL?) async throws -> BuiltTimeline {
        let composition = AVMutableComposition()
        let assetsByID = Dictionary(uniqueKeysWithValues: project.assets.map { ($0.assetID, $0) })

        // 照片片段先預渲染成暫存影片（Ken Burns 在此實體化），之後與影片片段同路。
        var resolvedURLs: [String: URL] = [:]
        for asset in project.assets {
            guard let url = resolveAsset(asset) else {
                throw ClipAIError.assetUnreadable(asset.file)
            }
            resolvedURLs[asset.assetID] = url
        }
        for clip in project.clips where assetsByID[clip.source.assetID ?? ""]?.type == "photo" {
            let asset = assetsByID[clip.source.assetID!]!
            let rendered = try await PhotoSegmentRenderer.render(
                imageURL: resolvedURLs[asset.assetID]!,
                duration: clip.duration ?? TemplateDefaultPhotoDuration,
                kenBurns: clip.effects.first { $0.type == "kenburns" },
                canvas: CGSize(width: project.canvas.width, height: project.canvas.height),
                fps: project.canvas.fps)
            resolvedURLs[asset.assetID] = rendered
        }

        // 雙軌交替（轉場重疊需要兩條軌）。
        let videoTracks = [
            composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!,
            composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!,
        ]
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var audioParams: [AVMutableAudioMixInputParameters] = []
        var instructions: [TransitionInstruction] = []
        var renderSize = CGSize(width: project.canvas.width, height: project.canvas.height)

        let sortedClips = project.clips.sorted { $0.timelineStart < $1.timelineStart }
        for (index, clip) in sortedClips.enumerated() {
            guard let assetRef = assetsByID[clip.source.assetID ?? ""],
                  let url = resolvedURLs[assetRef.assetID] else {
                throw ClipAIError.assetUnreadable(clip.source.assetID ?? "?")
            }
            let asset = AVURLAsset(url: url)
            let sourceVideo = try await asset.loadTracks(withMediaType: .video).first
            let sourceDuration = try await asset.load(.duration)
            let rangeStart = clip.sourceRange?.start ?? 0
            let rangeDuration = clip.duration.map { $0 * clip.speed }
                ?? clip.sourceRange?.duration
                ?? max(0, sourceDuration.seconds - rangeStart)
            let sourceRange = CMTimeRange(
                start: CMTime(seconds: rangeStart, preferredTimescale: 600),
                duration: CMTime(seconds: rangeDuration, preferredTimescale: 600))
            let insertAt = CMTime(seconds: clip.timelineStart, preferredTimescale: 600)
            let track = videoTracks[index % 2]
            if let sourceVideo {
                try track.insertTimeRange(sourceRange, of: sourceVideo, at: insertAt)
                if clip.speed != 1 {
                    let scaled = CMTime(seconds: rangeDuration / clip.speed, preferredTimescale: 600)
                    track.scaleTimeRange(CMTimeRange(start: insertAt, duration: sourceRange.duration),
                                         toDuration: scaled)
                }
                renderSize = CGSize(width: max(renderSize.width, sourceVideo.naturalSize.width),
                                    height: max(renderSize.height, sourceVideo.naturalSize.height))
            }
            if let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
               let audioTrack {
                try audioTrack.insertTimeRange(sourceRange, of: sourceAudio, at: insertAt)
                if clip.speed != 1 {
                    let scaled = CMTime(seconds: rangeDuration / clip.speed, preferredTimescale: 600)
                    audioTrack.scaleTimeRange(CMTimeRange(start: insertAt, duration: sourceRange.duration),
                                              toDuration: scaled)
                }
                let params = AVMutableAudioMixInputParameters(track: audioTrack)
                params.setVolume(Float(clip.volume), at: insertAt)
                audioParams.append(params)
            }
            // 轉場指令（transition effect 掛在進場片段上）。
            let transition = clip.effects.first { $0.type == "transition" && $0.name == "crossDissolve" }
            let timelineDuration = (clip.duration ?? rangeDuration / clip.speed)
            let chain = clip.effects.filter { $0.type == "filter" }.flatMap { $0.chain ?? [] }
            let instruction = TransitionInstruction(
                timeRange: CMTimeRange(start: insertAt,
                                       duration: CMTime(seconds: timelineDuration, preferredTimescale: 600)),
                trackIndex: index % 2,
                transitionDuration: (index == 0 ? 0 : (transition?.duration ?? 0)),
                filterChain: chain)
            instruction.requiredSourceTrackIDs = videoTracks.map { NSNumber(value: $0.trackID) }
            instructions.append(instruction)
        }

        // BGM 軌。
        var bgmParams: [AVMutableAudioMixInputParameters] = []
        for track in project.audioTracks {
            guard let assetRef = assetsByID[track.source.assetID ?? ""],
                  let url = resolvedURLs[assetRef.assetID] else { continue }
            let asset = AVURLAsset(url: url)
            guard let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
                  let bgmTrack = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let totalDuration = project.duration
            let sourceDuration = try await asset.load(.duration)
            let useDuration = min(sourceDuration.seconds, totalDuration)
            let range = CMTimeRange(start: .zero,
                                    duration: CMTime(seconds: useDuration, preferredTimescale: 600))
            try bgmTrack.insertTimeRange(range, of: sourceAudio,
                                         at: CMTime(seconds: track.timelineStart, preferredTimescale: 600))
            let params = AVMutableAudioMixInputParameters(track: bgmTrack)
            var volume = Float(track.volume)
            if track.duckUnderVoice == true { volume *= 0.6 }  // v1 簡化（同 Windows 端，見 BUILD-LOG）
            params.setVolume(volume, at: .zero)
            if let fadeOut = track.fadeOut, fadeOut > 0, totalDuration > fadeOut {
                params.setVolumeRamp(
                    fromStartVolume: volume, toEndVolume: 0,
                    timeRange: CMTimeRange(
                        start: CMTime(seconds: totalDuration - fadeOut, preferredTimescale: 600),
                        duration: CMTime(seconds: fadeOut, preferredTimescale: 600)))
            }
            bgmParams.append(params)
        }

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = audioParams + bgmParams

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: project.canvas.width, height: project.canvas.height)
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(project.canvas.fps))
        videoComposition.customVideoCompositorClass = CrossDissolveCompositor.self
        videoComposition.instructions = instructions
        // 濾鏡鏈掛在各 instruction 上；字幕為專案全域設定，寫入 compositor 配置。
        CrossDissolveCompositor.currentSubtitles = project.subtitles

        let duration = CMTime(seconds: project.duration, preferredTimescale: 600)
        return BuiltTimeline(composition: composition, videoComposition: videoComposition,
                             audioMix: audioMix, duration: duration)
    }

    // MARK: - export

    public func export(project: ProjectFile, preset: ExportPreset,
                       resolveAsset: @escaping @Sendable (AssetRef) -> URL?,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let built = try await buildComposition(project: project, resolveAsset: resolveAsset)
        guard let session = AVAssetExportSession(
            asset: built.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ClipAIError.exportFailed("cannot create export session")
        }
        if let presetSize = preset.canvasSize, let vc = built.videoComposition {
            vc.renderSize = presetSize
            session.videoComposition = vc
        } else {
            session.videoComposition = built.videoComposition
        }
        session.audioMix = built.audioMix
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("yingzao-export-\(UUID().uuidString).mp4")
        session.outputURL = out
        session.outputFileType = .mp4
        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            progress(Double(session.progress))
        }
        await session.export()
        timer.invalidate()
        guard session.status == .completed else {
            throw ClipAIError.exportFailed(session.error?.localizedDescription ?? "unknown")
        }
        progress(1)
        return out
    }

    // MARK: - utilities

    public func thumbnail(assetURL: URL, atSeconds: Double, maxSize: CGSize) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: assetURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        let time = CMTime(seconds: atSeconds, preferredTimescale: 600)
        return try await generator.image(at: time).image
    }

    public func audioSamples(assetURL: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: assetURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ClipAIError.assetUnreadable(assetURL.lastPathComponent)
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 16_000,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        reader.startReading()
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(),
              let block = CMSampleBufferGetDataBuffer(buffer) {
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                        totalLengthOut: &length, dataPointerOut: &dataPointer)
            if let dataPointer {
                let count = length / 2
                dataPointer.withMemoryRebound(to: Int16.self, capacity: count) { ptr in
                    for i in 0..<count { samples.append(Float(ptr[i]) / 32768.0) }
                }
            }
        }
        guard reader.status == .completed || reader.status == .reading else {
            throw ClipAIError.assetUnreadable(reader.error?.localizedDescription ?? "reader failed")
        }
        return samples
    }
}

/// 專案照片片段的預設秒數（與雙平台共用常數對齊）。
public let TemplateDefaultPhotoDuration = 3.0

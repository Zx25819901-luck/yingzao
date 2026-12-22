import Foundation
import AVFoundation
import CoreTypes
import ProjectStore
import CoreMedia
import AudioIntelligence

/// EditorModule 核心邏輯（非 UI）：匯入、剪輯參數操作、去靜音、自動剪輯、
/// 字幕、模板套用、匯出。所有操作只改 ProjectFile 參數（非破壞），
/// 實體化只發生在預覽/匯出（ARCHITECTURE.md §3.1）。
public final class EditorEngine: @unchecked Sendable {
    public let store: any ProjectStoring
    public let timeline: any TimelineEngine
    public let analyzer: any AudioAnalyzer
    public let recognizer: any SpeechRecognizer

    public init(store: any ProjectStoring, timeline: any TimelineEngine,
                analyzer: any AudioAnalyzer, recognizer: any SpeechRecognizer) {
        self.store = store
        self.timeline = timeline
        self.analyzer = analyzer
        self.recognizer = recognizer
    }

    // MARK: - import

    /// 把沙盒內的素材檔登記進專案（回傳更新後專案）。
    public func importAsset(project: ProjectFile, fileURL: URL, type: String) async throws -> ProjectFile {
        var project = project
        let assetID = "a\(project.assets.count + 1)-\(UUID().uuidString.prefix(6))"
        let dest = store.assetURL(for: assetID, file: fileURL.lastPathComponent)
        try FileManager.default.createDirectory(
            at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.copyItem(at: fileURL, to: dest)
        }
        var duration: Double? = nil
        if type == "video" || type == "audio" {
            duration = try await AVURLAsset(url: dest).load(.duration).seconds
        }
        project.assets.append(AssetRef(assetID: assetID, type: type,
                                       file: "assets/\(dest.lastPathComponent)",
                                       duration: duration, origin: "imported"))
        try store.saveProject(project)
        return project
    }

    /// 在時間軸尾端加入一段（影片取全長或指定區間；照片取預設秒數）。
    public func appendClip(project: ProjectFile, assetID: String,
                           sourceRange: TimeRange? = nil) throws -> ProjectFile {
        var project = project
        guard let asset = project.assets.first(where: { $0.assetID == assetID }) else {
            throw ClipAIError.assetUnreadable(assetID)
        }
        let start = project.duration
        let duration: Double
        let range: TimeRange?
        if asset.type == "photo" {
            duration = TemplateDefaultPhotoDuration
            range = nil
        } else {
            duration = sourceRange?.duration ?? asset.duration ?? 0
            range = sourceRange ?? TimeRange(start: 0, duration: duration)
        }
        project.clips.append(Clip(
            clipID: "c\(project.clips.count + 1)-\(UUID().uuidString.prefix(6))",
            source: ClipSource(assetID: assetID),
            sourceRange: range,
            timelineStart: start,
            duration: duration))
        normalizeTimeline(&project)
        try store.saveProject(project)
        return project
    }

    /// 重新把 clips 依 timelineStart 排序並緊密重排（去除間隙）。
    public func normalizeTimeline(_ project: inout ProjectFile) {
        project.clips.sort { $0.timelineStart < $1.timelineStart }
        var cursor = 0.0
        for i in project.clips.indices {
            project.clips[i].timelineStart = cursor
            cursor += project.clips[i].duration ?? 0
        }
    }

    // MARK: - silence removal (1.3)

    /// 去靜音：分析第一段有聲片段的靜音，保留段寫回 clips（參數化、可反悔）。
    public func removeSilence(project: ProjectFile, assetID: String,
                              thresholdDB: Float = -38) async throws -> ProjectFile {
        guard let asset = project.assets.first(where: { $0.assetID == assetID }) else {
            throw ClipAIError.assetUnreadable(assetID)
        }
        let url = store.assetURL(for: assetID, file: asset.file)
        let result = try await analyzer.silenceSegments(assetURL: url, thresholdDB: thresholdDB)
        var project = project
        project.clips.removeAll { $0.source.assetID == assetID }
        for (i, keep) in result.keeps.enumerated() {
            project.clips.append(Clip(
                clipID: "cs\(i)-\(UUID().uuidString.prefix(6))",
                source: ClipSource(assetID: assetID),
                sourceRange: keep,
                timelineStart: 0, duration: keep.duration))
        }
        normalizeTimeline(&project)
        try store.saveProject(project)
        return project
    }

    // MARK: - highlight candidates (1.4)

    public func highlightCandidates(assetID: String, project: ProjectFile) async throws -> [ScoredSegment] {
        guard let asset = project.assets.first(where: { $0.assetID == assetID }) else {
            throw ClipAIError.assetUnreadable(assetID)
        }
        let url = store.assetURL(for: assetID, file: asset.file)
        return try await analyzer.highlightScores(assetURL: url, weights: ScoreWeights())
    }

    // MARK: - subtitles (1.5)

    public func transcribeSubtitles(project: ProjectFile, assetID: String,
                                    modelPackageID: String = "whisper-small") async throws -> ProjectFile {
        guard let asset = project.assets.first(where: { $0.assetID == assetID }) else {
            throw ClipAIError.assetUnreadable(assetID)
        }
        let url = store.assetURL(for: assetID, file: asset.file)
        var cues: [SubtitleCue] = []
        for try await cue in recognizer.transcribe(assetURL: url, modelPackageID: modelPackageID, language: "zh") {
            cues.append(SubtitleCue(start: cue.start, end: cue.end,
                                    text: Traditionalizer.convert(cue.text)))
        }
        var project = project
        project.subtitles = Subtitles(source: "asr", model: modelPackageID, burnIn: true,
                                      style: project.subtitles?.style ?? SubtitleStyle(),
                                      cues: cues)
        try store.saveProject(project)
        return project
    }

    public func exportSRT(project: ProjectFile) -> String {
        SRTWriter.string(from: project.subtitles?.cues ?? [])
    }

    // MARK: - templates (1.9)

    public func applyTemplate(_ template: ProjectFile, input: TemplateApplyInput) throws -> ProjectFile {
        let project = try TemplateApplier.apply(template: template, input: input)
        try store.saveProject(project)
        return project
    }

    // MARK: - export (1.2)

    public func export(project: ProjectFile, preset: ExportPreset,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let out = try await timeline.export(project: project, preset: preset, resolveAsset: { [store] asset in
            store.assetURL(for: asset.assetID, file: asset.file)
        }, progress: progress)
        let dest = store.exportsDirectory()
            .appendingPathComponent("\(project.title)-\(Int(Date().timeIntervalSince1970)).mp4")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: out, to: dest)
        var project = project
        project.exportHistory.append(ExportRecord(
            preset: preset.rawValue, file: "exports/\(dest.lastPathComponent)",
            at: FileProjectStore.nowISO()))
        try store.saveProject(project)
        return dest
    }
}

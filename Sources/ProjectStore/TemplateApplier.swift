import Foundation
import CoreTypes

/// 模板套用——與 Windows sidecar `templates.py` 完全相同的確定性演算法
/// （ARCHITECTURE.md §3.3/§5；shared/golden/ 的黃金檔同時約束雙平台實作）。
public struct TemplateApplyInput: Sendable {
    public var projectID: String
    public var title: String
    public var createdAt: String
    public var assets: [AssetRef]
    public var slotAssignments: [String: String]
    public var musicAssetID: String?
    public init(projectID: String, title: String, createdAt: String,
                assets: [AssetRef], slotAssignments: [String: String],
                musicAssetID: String? = nil) {
        self.projectID = projectID; self.title = title; self.createdAt = createdAt
        self.assets = assets; self.slotAssignments = slotAssignments
        self.musicAssetID = musicAssetID
    }
}

public enum TemplateApplier {
    public static let defaultPhotoDuration = 3.0
    public static let defaultKenBurns = Effect(
        type: "kenburns", fromScale: 1.0, toScale: 1.1, anchor: "center")

    private static func round6(_ x: Double) -> Double {
        (x * 1_000_000).rounded() / 1_000_000
    }

    public static func apply(template: ProjectFile, input: TemplateApplyInput) throws -> ProjectFile {
        guard template.kind == "template" else {
            throw ClipAIError.schemaInvalid("apply: source is not a template")
        }
        let assetsByID = Dictionary(uniqueKeysWithValues: input.assets.map { ($0.assetID, $0) })
        var clips: [Clip] = []
        var cursor = 0.0
        for tclip in template.clips {
            guard let slot = tclip.source.slot else {
                throw ClipAIError.schemaInvalid("apply: template clip \(tclip.clipID) has no slot source")
            }
            guard let assetID = input.slotAssignments[slot], let asset = assetsByID[assetID] else {
                throw ClipAIError.templateSlotUnassigned(slot)
            }
            var duration: Double
            if let d = tclip.duration {
                duration = d
            } else if asset.type == "video" {
                duration = asset.duration ?? defaultPhotoDuration
            } else {
                duration = defaultPhotoDuration
            }
            var effects = tclip.effects
            var sourceRange: TimeRange? = nil
            if asset.type == "video" {
                duration = min(duration, asset.duration ?? duration)
                sourceRange = TimeRange(start: 0, duration: round6(duration))
            } else if asset.type == "photo" {
                if !effects.contains(where: { $0.type == "kenburns" }) {
                    effects.append(defaultKenBurns)
                }
            }
            clips.append(Clip(
                clipID: tclip.clipID,
                source: ClipSource(assetID: asset.assetID),
                sourceRange: sourceRange,
                timelineStart: round6(cursor),
                duration: round6(duration),
                speed: tclip.speed,
                volume: tclip.volume,
                effects: effects))
            cursor += duration
        }

        var audioTracks: [AudioTrack] = []
        if template.templateMeta?.music != nil, let musicAssetID = input.musicAssetID {
            audioTracks.append(AudioTrack(
                trackID: "bgm", source: ClipSource(assetID: musicAssetID),
                timelineStart: 0, volume: 0.35, fadeOut: 1.0, duckUnderVoice: true))
        }

        return ProjectFile(
            schemaVersion: 1, kind: "project",
            id: input.projectID, title: input.title,
            createdAt: input.createdAt, updatedAt: input.createdAt,
            canvas: template.canvas,
            assets: input.assets,
            clips: clips,
            audioTracks: audioTracks,
            subtitles: template.subtitles ?? Subtitles(),
            photoSteps: [],
            templateMeta: nil,
            beats: template.beats,
            exportHistory: [])
    }
}

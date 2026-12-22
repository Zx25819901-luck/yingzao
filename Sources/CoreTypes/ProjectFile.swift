import Foundation

/// 映造專案/模板共用格式 v1（shared/project-schema.json 為單一事實來源）。
///
/// 設計要點（ARCHITECTURE.md §5）：
/// - 參數化、非破壞：只存參數與素材參照，原素材永不修改。
/// - 前向相容：未知欄位以 `extras` 形式保留，encode 時原樣寫回（round-trip 安全）。
/// - 座標一律正規化 0...1。

public struct TimeRange: Codable, Sendable, Equatable {
    public var start: Double
    public var duration: Double
    public init(start: Double, duration: Double) {
        self.start = start
        self.duration = duration
    }
    public var end: Double { start + duration }
}

/// 可保留未知鍵的 JSON 值（round-trip 用）。
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

/// 帶未知欄位保留的 Codable 基底工具：各型別把「已知鍵以外」的欄位收進 extras。
public struct Extras: Codable, Sendable, Equatable {
    public var values: [String: JSONValue]
    public init(_ values: [String: JSONValue] = [:]) { self.values = values }
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        values = (try? container.decode([String: JSONValue].self)) ?? [:]
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }
}

public struct Canvas: Codable, Sendable, Equatable {
    public var aspect: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public init(aspect: String, width: Int, height: Int, fps: Double) {
        self.aspect = aspect; self.width = width; self.height = height; self.fps = fps
    }
}

public struct AssetRef: Codable, Sendable, Equatable {
    public var assetID: String
    public var type: String          // video | photo | audio | mask | derived
    public var file: String
    public var duration: Double?
    public var origin: String?       // imported | builtin | derived
    public var derivedFrom: String?
    public init(assetID: String, type: String, file: String,
                duration: Double? = nil, origin: String? = nil, derivedFrom: String? = nil) {
        self.assetID = assetID; self.type = type; self.file = file
        self.duration = duration; self.origin = origin; self.derivedFrom = derivedFrom
    }
}

public struct ClipSource: Codable, Sendable, Equatable {
    public var assetID: String?
    public var slot: String?
    public init(assetID: String? = nil, slot: String? = nil) {
        self.assetID = assetID; self.slot = slot
    }
}

public struct FilterStep: Codable, Sendable, Equatable {
    public var kind: String
    public var params: [String: Double]
    public init(kind: String, params: [String: Double] = [:]) {
        self.kind = kind; self.params = params
    }
}

public struct Effect: Codable, Sendable, Equatable {
    public var type: String                       // transition | filter | kenburns | ...
    public var name: String?
    public var duration: Double?
    public var chain: [FilterStep]?
    public var fromScale: Double?
    public var toScale: Double?
    public var anchor: String?
    public var provider: String?
    /// 未知欄位（前向相容）以原始 JSON 保存。
    public var extras: [String: JSONValue]

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private static let knownKeys: Set<String> = [
        "type", "name", "duration", "chain", "fromScale", "toScale", "anchor", "provider",
    ]

    public init(type: String, name: String? = nil, duration: Double? = nil,
                chain: [FilterStep]? = nil, fromScale: Double? = nil, toScale: Double? = nil,
                anchor: String? = nil, provider: String? = nil, extras: [String: JSONValue] = [:]) {
        self.type = type; self.name = name; self.duration = duration; self.chain = chain
        self.fromScale = fromScale; self.toScale = toScale; self.anchor = anchor
        self.provider = provider; self.extras = extras
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = try c.decode(String.self, forKey: AnyKey("type"))
        name = try c.decodeIfPresent(String.self, forKey: AnyKey("name"))
        duration = try c.decodeIfPresent(Double.self, forKey: AnyKey("duration"))
        chain = try c.decodeIfPresent([FilterStep].self, forKey: AnyKey("chain"))
        fromScale = try c.decodeIfPresent(Double.self, forKey: AnyKey("fromScale"))
        toScale = try c.decodeIfPresent(Double.self, forKey: AnyKey("toScale"))
        anchor = try c.decodeIfPresent(String.self, forKey: AnyKey("anchor"))
        provider = try c.decodeIfPresent(String.self, forKey: AnyKey("provider"))
        var extras: [String: JSONValue] = [:]
        for key in c.allKeys where !Effect.knownKeys.contains(key.stringValue) {
            extras[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        self.extras = extras
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(type, forKey: AnyKey("type"))
        try c.encodeIfPresent(name, forKey: AnyKey("name"))
        try c.encodeIfPresent(duration, forKey: AnyKey("duration"))
        try c.encodeIfPresent(chain, forKey: AnyKey("chain"))
        try c.encodeIfPresent(fromScale, forKey: AnyKey("fromScale"))
        try c.encodeIfPresent(toScale, forKey: AnyKey("toScale"))
        try c.encodeIfPresent(anchor, forKey: AnyKey("anchor"))
        try c.encodeIfPresent(provider, forKey: AnyKey("provider"))
        for (k, v) in extras {
            try c.encode(v, forKey: AnyKey(k))
        }
    }
}

public struct ClipTransform: Codable, Sendable, Equatable {
    public var scale: Double
    public var x: Double
    public var y: Double
    public var rotation: Double
    public init(scale: Double = 1, x: Double = 0, y: Double = 0, rotation: Double = 0) {
        self.scale = scale; self.x = x; self.y = y; self.rotation = rotation
    }
}

public struct Clip: Codable, Sendable, Equatable {
    public var clipID: String
    public var source: ClipSource
    public var sourceRange: TimeRange?
    public var timelineStart: Double
    public var duration: Double?
    public var speed: Double
    public var volume: Double
    public var transform: ClipTransform?
    public var effects: [Effect]
    public init(clipID: String, source: ClipSource, sourceRange: TimeRange? = nil,
                timelineStart: Double, duration: Double? = nil, speed: Double = 1,
                volume: Double = 1, transform: ClipTransform? = nil, effects: [Effect] = []) {
        self.clipID = clipID; self.source = source; self.sourceRange = sourceRange
        self.timelineStart = timelineStart; self.duration = duration
        self.speed = speed; self.volume = volume; self.transform = transform; self.effects = effects
    }

    private enum CodingKeys: String, CodingKey {
        case clipID, source, sourceRange, timelineStart, duration, speed, volume, transform, effects
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clipID = try c.decode(String.self, forKey: .clipID)
        source = try c.decode(ClipSource.self, forKey: .source)
        sourceRange = try c.decodeIfPresent(TimeRange.self, forKey: .sourceRange)
        timelineStart = try c.decode(Double.self, forKey: .timelineStart)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        transform = try c.decodeIfPresent(ClipTransform.self, forKey: .transform)
        effects = try c.decodeIfPresent([Effect].self, forKey: .effects) ?? []
    }
}

public struct AudioTrack: Codable, Sendable, Equatable {
    public var trackID: String
    public var source: ClipSource
    public var timelineStart: Double
    public var volume: Double
    public var fadeIn: Double?
    public var fadeOut: Double?
    public var duckUnderVoice: Bool?
    public init(trackID: String, source: ClipSource, timelineStart: Double = 0,
                volume: Double = 1, fadeIn: Double? = nil, fadeOut: Double? = nil,
                duckUnderVoice: Bool? = nil) {
        self.trackID = trackID; self.source = source; self.timelineStart = timelineStart
        self.volume = volume; self.fadeIn = fadeIn; self.fadeOut = fadeOut
        self.duckUnderVoice = duckUnderVoice
    }
    private enum CodingKeys: String, CodingKey {
        case trackID, source, timelineStart, volume, fadeIn, fadeOut, duckUnderVoice
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try c.decode(String.self, forKey: .trackID)
        source = try c.decode(ClipSource.self, forKey: .source)
        timelineStart = try c.decodeIfPresent(Double.self, forKey: .timelineStart) ?? 0
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn)
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut)
        duckUnderVoice = try c.decodeIfPresent(Bool.self, forKey: .duckUnderVoice)
    }
}

public struct SubtitleCue: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) {
        self.start = start; self.end = end; self.text = text
    }
}

public struct SubtitleStyle: Codable, Sendable, Equatable {
    public var fontSize: Double
    public var color: String
    public var stroke: String
    public var position: String
    public init(fontSize: Double = 44, color: String = "#FFFFFF",
                stroke: String = "#000000", position: String = "bottom") {
        self.fontSize = fontSize; self.color = color; self.stroke = stroke; self.position = position
    }
}

public struct Subtitles: Codable, Sendable, Equatable {
    public var source: String          // asr | manual | none
    public var model: String?
    public var burnIn: Bool
    public var style: SubtitleStyle?
    public var cues: [SubtitleCue]
    public init(source: String = "none", model: String? = nil, burnIn: Bool = false,
                style: SubtitleStyle? = nil, cues: [SubtitleCue] = []) {
        self.source = source; self.model = model; self.burnIn = burnIn
        self.style = style; self.cues = cues
    }
    private enum CodingKeys: String, CodingKey { case source, model, burnIn, style, cues }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "none"
        model = try c.decodeIfPresent(String.self, forKey: .model)
        burnIn = try c.decodeIfPresent(Bool.self, forKey: .burnIn) ?? false
        style = try c.decodeIfPresent(SubtitleStyle.self, forKey: .style)
        cues = try c.decodeIfPresent([SubtitleCue].self, forKey: .cues) ?? []
    }
}

public struct WarpOperation: Codable, Sendable, Equatable {
    public var center: [Double]        // [x, y] 正規化 0...1
    public var radius: Double
    public var vector: [Double]        // [dx, dy] 正規化
    public var falloff: Double
    public init(center: [Double], radius: Double, vector: [Double], falloff: Double) {
        self.center = center; self.radius = radius; self.vector = vector; self.falloff = falloff
    }
}

public struct PhotoStep: Codable, Sendable, Equatable {
    public var type: String            // filter | warp | inpaint | matteComposite | upscale
    public var chain: [FilterStep]?
    public var operations: [WarpOperation]?
    public var maskAssetID: String?
    public var backgroundAssetID: String?
    public var packageID: String?
    public var variant: String?
    public init(type: String, chain: [FilterStep]? = nil, operations: [WarpOperation]? = nil,
                maskAssetID: String? = nil, backgroundAssetID: String? = nil,
                packageID: String? = nil, variant: String? = nil) {
        self.type = type; self.chain = chain; self.operations = operations
        self.maskAssetID = maskAssetID; self.backgroundAssetID = backgroundAssetID
        self.packageID = packageID; self.variant = variant
    }
}

public struct Slot: Codable, Sendable, Equatable {
    public var slotID: String
    public var accepts: String         // video | photo | any
    public var minDuration: Double?
    public init(slotID: String, accepts: String, minDuration: Double? = nil) {
        self.slotID = slotID; self.accepts = accepts; self.minDuration = minDuration
    }
}

public struct TemplateMusic: Codable, Sendable, Equatable {
    public var file: String?
    public var bpm: Double?
    public var license: String?
    public init(file: String? = nil, bpm: Double? = nil, license: String? = nil) {
        self.file = file; self.bpm = bpm; self.license = license
    }
}

public struct TemplateMeta: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var aspect: String
    public var previewVideo: String?
    public var music: TemplateMusic?
    public init(id: String, title: String, aspect: String,
                previewVideo: String? = nil, music: TemplateMusic? = nil) {
        self.id = id; self.title = title; self.aspect = aspect
        self.previewVideo = previewVideo; self.music = music
    }
}

public struct ExportRecord: Codable, Sendable, Equatable {
    public var preset: String
    public var file: String
    public var at: String
    public init(preset: String, file: String, at: String) {
        self.preset = preset; self.file = file; self.at = at
    }
}

public struct ProjectFile: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var kind: String            // project | template
    public var id: String
    public var title: String
    public var createdAt: String
    public var updatedAt: String
    public var canvas: Canvas
    public var assets: [AssetRef]
    public var clips: [Clip]
    public var audioTracks: [AudioTrack]
    public var subtitles: Subtitles?
    public var photoSteps: [PhotoStep]
    public var templateMeta: TemplateMeta?
    public var slots: [Slot]?
    public var beats: [Double]?
    public var exportHistory: [ExportRecord]
    /// 頂層未知欄位（round-trip 保留）。
    public var extras: [String: JSONValue]

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    private static let knownKeys: Set<String> = [
        "schemaVersion", "kind", "id", "title", "createdAt", "updatedAt", "canvas",
        "assets", "clips", "audioTracks", "subtitles", "photoSteps", "templateMeta",
        "slots", "beats", "exportHistory",
    ]

    public init(schemaVersion: Int = 1, kind: String = "project", id: String, title: String,
                createdAt: String, updatedAt: String, canvas: Canvas,
                assets: [AssetRef] = [], clips: [Clip] = [], audioTracks: [AudioTrack] = [],
                subtitles: Subtitles? = nil, photoSteps: [PhotoStep] = [],
                templateMeta: TemplateMeta? = nil, slots: [Slot]? = nil,
                beats: [Double]? = nil, exportHistory: [ExportRecord] = [],
                extras: [String: JSONValue] = [:]) {
        self.schemaVersion = schemaVersion; self.kind = kind; self.id = id; self.title = title
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.canvas = canvas
        self.assets = assets; self.clips = clips; self.audioTracks = audioTracks
        self.subtitles = subtitles; self.photoSteps = photoSteps
        self.templateMeta = templateMeta; self.slots = slots; self.beats = beats
        self.exportHistory = exportHistory; self.extras = extras
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schemaVersion = try c.decode(Int.self, forKey: AnyKey("schemaVersion"))
        kind = try c.decode(String.self, forKey: AnyKey("kind"))
        id = try c.decode(String.self, forKey: AnyKey("id"))
        title = try c.decode(String.self, forKey: AnyKey("title"))
        createdAt = try c.decode(String.self, forKey: AnyKey("createdAt"))
        updatedAt = try c.decode(String.self, forKey: AnyKey("updatedAt"))
        canvas = try c.decode(Canvas.self, forKey: AnyKey("canvas"))
        assets = try c.decodeIfPresent([AssetRef].self, forKey: AnyKey("assets")) ?? []
        clips = try c.decodeIfPresent([Clip].self, forKey: AnyKey("clips")) ?? []
        audioTracks = try c.decodeIfPresent([AudioTrack].self, forKey: AnyKey("audioTracks")) ?? []
        subtitles = try c.decodeIfPresent(Subtitles.self, forKey: AnyKey("subtitles"))
        photoSteps = try c.decodeIfPresent([PhotoStep].self, forKey: AnyKey("photoSteps")) ?? []
        templateMeta = try c.decodeIfPresent(TemplateMeta.self, forKey: AnyKey("templateMeta"))
        slots = try c.decodeIfPresent([Slot].self, forKey: AnyKey("slots"))
        beats = try c.decodeIfPresent([Double].self, forKey: AnyKey("beats"))
        exportHistory = try c.decodeIfPresent([ExportRecord].self, forKey: AnyKey("exportHistory")) ?? []
        var extras: [String: JSONValue] = [:]
        for key in c.allKeys where !ProjectFile.knownKeys.contains(key.stringValue) {
            extras[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        self.extras = extras
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(schemaVersion, forKey: AnyKey("schemaVersion"))
        try c.encode(kind, forKey: AnyKey("kind"))
        try c.encode(id, forKey: AnyKey("id"))
        try c.encode(title, forKey: AnyKey("title"))
        try c.encode(createdAt, forKey: AnyKey("createdAt"))
        try c.encode(updatedAt, forKey: AnyKey("updatedAt"))
        try c.encode(canvas, forKey: AnyKey("canvas"))
        try c.encode(assets, forKey: AnyKey("assets"))
        try c.encode(clips, forKey: AnyKey("clips"))
        try c.encode(audioTracks, forKey: AnyKey("audioTracks"))
        try c.encodeIfPresent(subtitles, forKey: AnyKey("subtitles"))
        try c.encode(photoSteps, forKey: AnyKey("photoSteps"))
        try c.encodeIfPresent(templateMeta, forKey: AnyKey("templateMeta"))
        try c.encodeIfPresent(slots, forKey: AnyKey("slots"))
        try c.encodeIfPresent(beats, forKey: AnyKey("beats"))
        try c.encode(exportHistory, forKey: AnyKey("exportHistory"))
        for (k, v) in extras {
            try c.encode(v, forKey: AnyKey(k))
        }
    }

    /// 時間軸總長（秒）。
    public var duration: Double {
        clips.map { $0.timelineStart + ($0.duration ?? 0) }.max() ?? 0
    }
}

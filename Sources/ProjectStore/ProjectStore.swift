import Foundation
import CoreTypes

/// 專案檔唯一讀寫者（ARCHITECTURE.md §2.9）。
/// 檔案佈局（App 沙盒 Documents）：
///   Projects/<projectID>.clipproj.json
///   Assets/<assetID>.<ext>（實體素材；專案檔只存相對路徑）
///   Exports/<file>.mp4
public protocol ProjectStoring: Sendable {
    func createProject(name: String, aspect: String) throws -> ProjectFile
    func loadProject(id: String) throws -> ProjectFile
    func saveProject(_ project: ProjectFile) throws
    func listProjects() throws -> [ProjectSummary]
    func deleteProject(id: String) throws
    func assetURL(for assetID: String, file: String) -> URL
    func exportsDirectory() -> URL
}

public struct ProjectSummary: Sendable, Equatable {
    public var id: String
    public var title: String
    public var updatedAt: String
    public var duration: Double
}

public final class FileProjectStore: ProjectStoring, @unchecked Sendable {
    public let root: URL
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    public init(root: URL) {
        self.root = root
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .throw
    }

    public static func defaultStore() -> FileProjectStore {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return FileProjectStore(root: docs.appendingPathComponent("YingZao", isDirectory: true))
    }

    // MARK: - directories

    public var projectsDirectory: URL { root.appendingPathComponent("Projects", isDirectory: true) }
    public var assetsDirectory: URL { root.appendingPathComponent("Assets", isDirectory: true) }
    public func exportsDirectory() -> URL { root.appendingPathComponent("Exports", isDirectory: true) }

    private func ensureDirectories() throws {
        for dir in [projectsDirectory, assetsDirectory, exportsDirectory()] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func assetURL(for assetID: String, file: String) -> URL {
        assetsDirectory.appendingPathComponent(URL(fileURLWithPath: file).lastPathComponent)
    }

    private func projectURL(id: String) -> URL {
        projectsDirectory.appendingPathComponent("\(id).clipproj.json")
    }

    // MARK: - timestamps

    public static func nowISO() -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Taipei")
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    public static func canvas(forAspect aspect: String) -> Canvas {
        switch aspect {
        case "16:9": return Canvas(aspect: aspect, width: 1920, height: 1080, fps: 30)
        case "1:1": return Canvas(aspect: aspect, width: 1080, height: 1080, fps: 30)
        default: return Canvas(aspect: "9:16", width: 1080, height: 1920, fps: 30)
        }
    }

    // MARK: - CRUD

    public func createProject(name: String, aspect: String = "9:16") throws -> ProjectFile {
        try ensureDirectories()
        let ts = Self.nowISO()
        let project = ProjectFile(
            id: UUID().uuidString.uppercased(), title: name,
            createdAt: ts, updatedAt: ts,
            canvas: Self.canvas(forAspect: aspect),
            subtitles: Subtitles())
        try saveProject(project)
        return project
    }

    public func loadProject(id: String) throws -> ProjectFile {
        let url = projectURL(id: id)
        guard let data = try? Data(contentsOf: url) else {
            throw ClipAIError.assetUnreadable("project \(id)")
        }
        return try decode(data)
    }

    public func saveProject(_ project: ProjectFile) throws {
        try ensureDirectories()
        var project = project
        project.updatedAt = Self.nowISO()
        try validate(project)
        let data = try encoder.encode(project)
        try data.write(to: projectURL(id: project.id), options: [.atomic])
    }

    public func listProjects() throws -> [ProjectSummary] {
        try ensureDirectories()
        let files = try FileManager.default.contentsOfDirectory(
            at: projectsDirectory, includingPropertiesForKeys: nil)
        var out: [ProjectSummary] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let p = try? decode(data) {
                out.append(ProjectSummary(id: p.id, title: p.title,
                                          updatedAt: p.updatedAt, duration: p.duration))
            }
        }
        return out.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func deleteProject(id: String) throws {
        try FileManager.default.removeItem(at: projectURL(id: id))
    }

    // MARK: - decode / migrate / validate

    public func decode(_ data: Data) throws -> ProjectFile {
        let project = try decoder.decode(ProjectFile.self, from: data)
        let migrated = try Self.migrate(project)
        try validate(migrated)
        return migrated
    }

    /// 遷移集中於此（v1 為首版；未來版本在此鏈式升級）。
    public static func migrate(_ project: ProjectFile) throws -> ProjectFile {
        guard project.schemaVersion == 1 else {
            throw ClipAIError.schemaInvalid("unsupported schemaVersion \(project.schemaVersion)")
        }
        return project
    }

    /// 跨欄位驗證（JSON Schema 管結構，這裡管參照完整性；與 sidecar 對齊）。
    public func validate(_ project: ProjectFile) throws {
        if project.kind == "template" {
            guard project.templateMeta != nil else {
                throw ClipAIError.schemaInvalid("templateMeta: template kind requires templateMeta")
            }
            for clip in project.clips where clip.source.slot == nil {
                throw ClipAIError.schemaInvalid("clips/\(clip.clipID): template clips must reference a slot")
            }
        }
        let ids = project.assets.map(\.assetID)
        guard Set(ids).count == ids.count else {
            throw ClipAIError.schemaInvalid("assets: duplicate assetID")
        }
        for clip in project.clips {
            if let assetID = clip.source.assetID, !ids.contains(assetID) {
                throw ClipAIError.schemaInvalid("clips/\(clip.clipID): unknown assetID \(assetID)")
            }
        }
    }
}

/// 內建模板載入（模板 JSON 隨 App 內建，格式與 shared/templates 相同）。
public enum BuiltinTemplates {
    public static func loadAll(bundle: Bundle = .main) throws -> [ProjectFile] {
        guard let resourceURL = bundle.resourceURL else { return [] }
        var candidates: [URL] = []
        let searchDirs = [resourceURL,
                          resourceURL.appendingPathComponent("Templates", isDirectory: true),
                          resourceURL.appendingPathComponent("templates", isDirectory: true)]
        for dir in searchDirs {
            if let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil) {
                candidates += files.filter { $0.lastPathComponent.hasSuffix(".cliptemplate.json") }
            }
        }
        let decoder = JSONDecoder()
        return try candidates
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try decoder.decode(ProjectFile.self, from: Data(contentsOf: $0)) }
    }
}

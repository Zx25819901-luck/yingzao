import XCTest
@testable import CoreTypes
@testable import ProjectStore

final class CoreTests: XCTestCase {
    private var repoRoot: URL {
        // Tests/YingZaoCoreTests/CoreTests.swift -> repo root is 3 levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func sharedData(_ relative: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent(relative))
    }

    func testGoldenProjectDecodesAndRoundTrips() throws {
        let data = try sharedData("shared/golden/project-basic.clipproj.json")
        let store = FileProjectStore(root: FileManager.default.temporaryDirectory)
        let project = try store.decode(data)
        XCTAssertEqual(project.id, "golden-project-basic")
        XCTAssertEqual(project.clips.count, 2)
        XCTAssertEqual(project.photoSteps.count, 4)
        // Unknown top-level field preserved.
        guard case .object(let obj)? = project.extras["x-custom-unknown-field"],
              case .string(let note)? = obj["note"] else {
            return XCTFail("unknown field not preserved in extras")
        }
        XCTAssertTrue(note.contains("未知欄位"))
        // Re-encode and decode again: equality must hold.
        let encoded = try JSONEncoder().encode(project)
        let json = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(json.contains("x-custom-unknown-field"))
        let again = try store.decode(encoded)
        XCTAssertEqual(again, project)
    }

    func testGoldenCatalogDecodes() throws {
        let data = try sharedData("shared/model-catalog.json")
        let catalog = try JSONDecoder().decode(ModelCatalog.self, from: data)
        XCTAssertEqual(catalog.catalogVersion, 1)
        let whisper = try XCTUnwrap(catalog.package(id: "whisper-small"))
        let ios = try XCTUnwrap(whisper.artifact(forPlatform: "ios"))
        XCTAssertTrue(ios.isInstallable)
        XCTAssertEqual(ios.sha256, "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b")
        let inswapper = try XCTUnwrap(catalog.package(id: "inswapper-128"))
        XCTAssertEqual(inswapper.labOnly, true)
        XCTAssertFalse(try XCTUnwrap(inswapper.artifact(forPlatform: "ios")).isInstallable)
    }

    private struct ApplyInputJSON: Decodable {
        var projectID: String
        var title: String
        var createdAt: String
        var assets: [AssetRef]
        var slotAssignments: [String: String]
        var musicAssetID: String?
    }

    func testApplyTemplateMatchesGolden() throws {
        let decoder = JSONDecoder()
        let template = try decoder.decode(
            ProjectFile.self, from: sharedData("shared/templates/vlog-beats-916.cliptemplate.json"))
        XCTAssertEqual(template.kind, "template")
        let raw = try decoder.decode(
            ApplyInputJSON.self, from: sharedData("shared/golden/apply-input-vlog.json"))
        let input = TemplateApplyInput(
            projectID: raw.projectID, title: raw.title, createdAt: raw.createdAt,
            assets: raw.assets, slotAssignments: raw.slotAssignments,
            musicAssetID: raw.musicAssetID)
        let applied = try TemplateApplier.apply(template: template, input: input)
        let expected = try decoder.decode(
            ProjectFile.self, from: sharedData("shared/golden/applied-vlog-project.json"))
        XCTAssertEqual(applied, expected)
        // The short-video rule: a5 (1.0s) shrinks clip c5 below the template duration.
        XCTAssertEqual(applied.clips.last?.duration, 1.0)
        XCTAssertEqual(applied.duration, 5.71, accuracy: 1e-6)
    }

    func testAllBuiltinTemplatesDecode() throws {
        let decoder = JSONDecoder()
        for name in ["vlog-beats-916", "photo-memories-916", "talking-head-916"] {
            let t = try decoder.decode(
                ProjectFile.self,
                from: sharedData("shared/templates/\(name).cliptemplate.json"))
            XCTAssertEqual(t.kind, "template")
            XCTAssertNotNil(t.templateMeta)
            XCTAssertFalse(t.slots?.isEmpty ?? true)
        }
    }

    func testStoreCRUD() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("yingzao-test-\(UUID().uuidString)")
        let store = FileProjectStore(root: root)
        let created = try store.createProject(name: "測試專案", aspect: "9:16")
        XCTAssertEqual(created.canvas.width, 1080)
        var edited = created
        edited.title = "改名專案"
        try store.saveProject(edited)
        let loaded = try store.loadProject(id: created.id)
        XCTAssertEqual(loaded.title, "改名專案")
        let list = try store.listProjects()
        XCTAssertEqual(list.map(\.id), [created.id])
        try store.deleteProject(id: created.id)
        XCTAssertTrue(try store.listProjects().isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    func testValidationRejectsUnknownAsset() throws {
        let store = FileProjectStore(root: FileManager.default.temporaryDirectory)
        var p = try store.createProject(name: "壞參照")
        p.clips = [Clip(clipID: "c1", source: ClipSource(assetID: "nope"), timelineStart: 0, duration: 1)]
        XCTAssertThrowsError(try store.validate(p)) { error in
            guard case ClipAIError.schemaInvalid = error else {
                return XCTFail("expected schemaInvalid, got \(error)")
            }
        }
    }
}

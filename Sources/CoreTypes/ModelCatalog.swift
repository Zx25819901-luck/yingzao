import Foundation

/// 模型包 catalog（shared/model-catalog.json，ARCHITECTURE.md §4.2）。
/// 雙平台共用同一檔案；此型別只負責結構，下载/校驗由 ModelPackageStore 負責。
public struct ModelCatalog: Codable, Sendable, Equatable {
    public var catalogVersion: Int
    public var updatedAt: String?
    public var packages: [ModelPackage]
    public init(catalogVersion: Int, updatedAt: String?, packages: [ModelPackage]) {
        self.catalogVersion = catalogVersion
        self.updatedAt = updatedAt
        self.packages = packages
    }

    public func package(id: String) -> ModelPackage? {
        packages.first { $0.packageID == id }
    }
}

public struct ModelPackage: Codable, Sendable, Equatable {
    public var packageID: String
    public var version: String
    public var license: String
    public var requiredByFeatures: [String]
    public var delivery: String          // builtin | download
    public var labOnly: Bool?
    public var runtimeNotes: String?
    public var artifacts: [ModelArtifact]

    public func artifact(forPlatform platform: String) -> ModelArtifact? {
        artifacts.first { $0.platform == platform || $0.platform == "any" }
    }
}

public struct ModelArtifactFile: Codable, Sendable, Equatable {
    public var path: String
    public var url: String
    public var sha256: String
    public var sizeBytes: Int64
}

public struct ModelArtifact: Codable, Sendable, Equatable {
    public var platform: String          // ios | windows | any
    public var format: String            // coreml-mlpackage-zip | onnx | ggml | ct2-dir
    public var status: String            // ready | pending-packaging
    public var url: String?
    public var sha256: String?
    public var sizeBytes: Int64?
    public var files: [ModelArtifactFile]?
    public var minIOS: String?
    public var sourceRepo: String?

    /// 可安裝 = 已打包完成且有真實下載位址與雜湊（pending 一律拒絕）。
    public var isInstallable: Bool {
        guard status == "ready" else { return false }
        if let files { return !files.isEmpty }
        return url != nil && sha256 != nil && sha256 != "PENDING-COMPUTE"
    }
}

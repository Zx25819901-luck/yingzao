import Foundation
import CryptoKit
import CoreTypes

/// 模型包門面（ARCHITECTURE.md §4.2）：catalog、下載、SHA-256 校驗、版本、配額。
/// 與 Windows sidecar model_store.py 同一行為契約：
/// - artifact status != ready 或缺真實雜湊 → 拒絕安裝（modelMissing），不假裝成功。
/// - 下載後雜湊不符 → 刪檔並回 modelChecksumMismatch。
public final class ModelPackageStore: @unchecked Sendable {
    public let root: URL
    public let catalog: ModelCatalog
    public var quotaBytes: Int64 = 4 * 1024 * 1024 * 1024
    private let session: URLSession

    public init(root: URL, catalog: ModelCatalog, session: URLSession = .shared) {
        self.root = root
        self.catalog = catalog
        self.session = session
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public static func loadBundledCatalog(bundle: Bundle = .main) -> ModelCatalog? {
        guard let url = bundle.url(forResource: "model-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ModelCatalog.self, from: data)
    }

    public func packageDir(_ packageID: String) throws -> URL {
        guard let pkg = catalog.package(id: packageID) else {
            throw ClipAIError.modelMissing(packageID: packageID)
        }
        return root.appendingPathComponent("\(packageID)-\(pkg.version)", isDirectory: true)
    }

    public func isInstalled(_ packageID: String) -> Bool {
        guard let pkg = catalog.package(id: packageID),
              let art = pkg.artifact(forPlatform: "ios"),
              art.isInstallable,
              let dir = try? packageDir(packageID) else { return false }
        let entries = Self.entries(for: art)
        guard let entries else { return false }
        for entry in entries {
            let file = dir.appendingPathComponent(entry.path)
            guard let data = try? Data(contentsOf: file),
                  Self.sha256(data) == entry.sha256 else { return false }
        }
        return true
    }

    /// 已安裝包的主模型檔 URL（單檔 artifact）；多檔（ct2-dir 類）回傳目錄。
    public func installedModelURL(_ packageID: String) -> URL? {
        guard isInstalled(packageID), let dir = try? packageDir(packageID) else { return nil }
        guard let pkg = catalog.package(id: packageID),
              let art = pkg.artifact(forPlatform: "ios") else { return nil }
        if let files = art.files {
            return files.count == 1 ? dir.appendingPathComponent(files[0].path) : dir
        }
        if let url = art.url {
            return dir.appendingPathComponent(URL(string: url)?.lastPathComponent ?? "model")
        }
        return nil
    }

    public func install(_ packageID: String) -> AsyncThrowingStream<Double, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try await self.installSync(packageID, progress: { continuation.yield($0) })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func installSync(_ packageID: String, progress: @Sendable (Double) -> Void) async throws {
        guard let pkg = catalog.package(id: packageID),
              let art = pkg.artifact(forPlatform: "ios") else {
            throw ClipAIError.modelMissing(packageID: packageID)
        }
        guard art.isInstallable, let entries = Self.entries(for: art) else {
            throw ClipAIError.modelMissing(packageID: packageID)
        }
        let dir = try packageDir(packageID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let total = entries.count
        for (i, entry) in entries.enumerated() {
            let dest = dir.appendingPathComponent(entry.path)
            if let data = try? Data(contentsOf: dest), Self.sha256(data) == entry.sha256 {
                progress(Double(i + 1) / Double(total))
                continue
            }
            guard let url = URL(string: entry.url) else {
                throw ClipAIError.modelMissing(packageID: packageID)
            }
            let (tmp, _) = try await session.download(from: url)
            let data = try Data(contentsOf: tmp)
            guard Self.sha256(data) == entry.sha256 else {
                throw ClipAIError.modelChecksumMismatch(packageID: packageID)
            }
            try FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            progress(Double(i + 1) / Double(total))
        }
        enforceQuota(protecting: dir)
    }

    private func enforceQuota(protecting: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return }
        var total: Int64 = 0
        var dirs: [(Date, URL, Int64)] = []
        for url in contents {
            var size: Int64 = 0
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in enumerator {
                    size += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
            }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            dirs.append((date, url, size))
            total += size
        }
        guard total > quotaBytes else { return }
        for (_, url, size) in dirs.sorted(by: { $0.0 < $1.0 }) {
            if total <= quotaBytes { break }
            if url == protecting { continue }
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    // MARK: helpers

    public struct Entry {
        public var path: String
        public var url: String
        public var sha256: String
    }

    public static func entries(for art: ModelArtifact) -> [Entry]? {
        if let files = art.files {
            return files.map { Entry(path: $0.path, url: $0.url, sha256: $0.sha256) }
        }
        if let url = art.url, let sha = art.sha256 {
            let name = URL(string: url)?.lastPathComponent ?? "model"
            return [Entry(path: name, url: url, sha256: sha)]
        }
        return nil
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

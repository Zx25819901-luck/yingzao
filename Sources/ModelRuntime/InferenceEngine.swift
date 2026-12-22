import Foundation
import CoreML
import CoreImage
import CoreTypes

/// 推論統一介面（ARCHITECTURE.md §2.6/§4.3）：所有本機模型只經此入口。
/// 推論請求串行化（同時只跑一個重推論），逐幀/切塊任務以串流回進度、可取消。
public protocol InferenceEngine: Sendable {
    func runImageModel(packageID: String, image: CIImage,
                       tiling: TilingPolicy) -> AsyncThrowingStream<InferenceEvent, Error>
    func isPackageInstalled(_ id: String) -> Bool
    func installPackage(_ id: String) -> AsyncThrowingStream<Double, Error>
}

public enum TilingPolicy: Sendable {
    case none
    case tiles(size: Int, overlap: Int)
}

public enum InferenceEvent: Sendable {
    case progress(Double)
    case finished(CIImage)
}

public actor CoreMLInferenceEngine: InferenceEngine {
    private let store: ModelPackageStore
    private var compiledModels: [String: MLModel] = [:]
    private let ciContext = CIContext()

    public init(store: ModelPackageStore) {
        self.store = store
    }

    public nonisolated func isPackageInstalled(_ id: String) -> Bool {
        store.isInstalled(id)
    }

    public nonisolated func installPackage(_ id: String) -> AsyncThrowingStream<Double, Error> {
        store.install(id)
    }

    public nonisolated func runImageModel(packageID: String, image: CIImage,
                                          tiling: TilingPolicy) -> AsyncThrowingStream<InferenceEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = try await self.loadModel(packageID)
                    let result = try await self.runTiled(model: model, image: image,
                                                         tiling: tiling,
                                                         progress: { continuation.yield(.progress($0)) })
                    continuation.yield(.finished(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - model loading

    private func loadModel(_ packageID: String) async throws -> MLModel {
        if let cached = compiledModels[packageID] { return cached }
        guard let url = store.installedModelURL(packageID) else {
            throw ClipAIError.modelMissing(packageID: packageID)
        }
        // 下載的 .mlpackage 需先編譯；已編譯的 .mlmodelc 直接載入。
        let loadURL: URL
        if url.pathExtension == "mlmodelc" {
            loadURL = url
        } else {
            loadURL = try await MLModel.compileModel(at: url)
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let model = try MLModel(contentsOf: loadURL, configuration: config)
        compiledModels[packageID] = model
        return model
    }

    // MARK: - tiled inference

    /// 影像進影像出模型的通用切塊推論（超解析/消除共用）：
    /// 模型輸入輸出皆取第一個 image feature；scale 由輸出/輸入尺寸比推得。
    private func runTiled(model: MLModel, image: CIImage, tiling: TilingPolicy,
                          progress: @Sendable (Double) -> Void) async throws -> CIImage {
        let inputName = model.modelDescription.inputDescriptionsByName
            .first { $0.value.type == .image }?.key
        guard let inputName else {
            throw ClipAIError.engineUnavailable("model has no image input")
        }
        let extent = image.extent
        let tileSize: Int
        let overlap: Int
        switch tiling {
        case .none:
            tileSize = Int(max(extent.width, extent.height))
            overlap = 0
        case .tiles(let size, let ov):
            tileSize = size
            overlap = ov
        }
        func runOne(_ tile: CIImage) throws -> CIImage {
            guard let buffer = ciContext.renderToPixelBuffer(tile) else {
                throw ClipAIError.exportFailed("cannot rasterize tile")
            }
            let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: buffer)])
            let out = try model.prediction(from: provider)
            guard let name = out.featureNames.first(where: {
                model.modelDescription.outputDescriptionsByName[$0]?.type == .image
            }), let outBuffer = out.featureValue(for: name)?.imageBufferValue else {
                throw ClipAIError.engineUnavailable("model has no image output")
            }
            return CIImage(cvPixelBuffer: outBuffer)
        }
        if case .none = tiling {
            progress(0.5)
            let out = try runOne(image)
            progress(1)
            return out
        }
        // 切塊：逐塊推論，輸出依 scale 放大後貼回對應位置（重疊區取後貼者，
        // 與 Windows 端 aitools 的 core-paste 策略語義一致）。
        let width = Int(extent.width), height = Int(extent.height)
        var result: CIImage? = nil
        var scale: CGFloat? = nil
        var origins: [(Int, Int)] = []
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                origins.append((x, y))
                x += tileSize - overlap
            }
            y += tileSize - overlap
        }
        for (index, origin) in origins.enumerated() {
            try Task.checkCancellation()
            let (ox, oy) = origin
            let rect = CGRect(x: CGFloat(ox), y: CGFloat(oy),
                              width: CGFloat(min(tileSize, width - ox)),
                              height: CGFloat(min(tileSize, height - oy)))
            let tile = image.cropped(to: rect)
            let shifted = tile.transformed(by: CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y))
            let out = try runOne(shifted)
            if scale == nil {
                scale = out.extent.width / max(1, rect.width)
            }
            let s = scale ?? 1
            let placed = out.transformed(by: CGAffineTransform(
                translationX: rect.origin.x * s, y: rect.origin.y * s))
            result = result.map { placed.composited(over: $0) } ?? placed
            progress(Double(index + 1) / Double(origins.count))
        }
        guard let result else { throw ClipAIError.exportFailed("tiling produced nothing") }
        return result
    }
}

private extension CIContext {
    func renderToPixelBuffer(_ image: CIImage) -> CVPixelBuffer? {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        guard width > 0, height > 0 else { return nil }
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { return nil }
        render(image, to: buffer)
        return buffer
    }
}
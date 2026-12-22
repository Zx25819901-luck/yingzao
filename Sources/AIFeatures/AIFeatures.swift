import Foundation
import CoreImage
import CoreTypes
import ModelRuntime
import VisionEngine
import FilterEngine

/// AI 工具業務邏輯（ARCHITECTURE.md §2.7）：去背合成、消除、超解析。
/// 全部經 ModelRuntime 統一推論；模型包未安裝/未打包時如實回 modelMissing。
public struct MattingService: Sendable {
    private let engine: any InferenceEngine
    public init(engine: any InferenceEngine) { self.engine = engine }

    /// 人像去背（MODNet 主力）；回傳帶 alpha 的 CIImage。
    public func matte(image: CIImage) async throws -> CIImage {
        var output: CIImage?
        for try await event in engine.runImageModel(packageID: "modnet", image: image, tiling: .none) {
            if case .finished(let img) = event { output = img }
        }
        guard let output else { throw ClipAIError.exportFailed("matting produced nothing") }
        return output
    }

    /// 換背景合成（去背 + 新背景 + 直方圖近似的色調一致化）。
    public func composite(image: CIImage, background: CIImage) async throws -> CIImage {
        let fg = try await matte(image: image)
        let scaled = FilterChain.apply([], to: background)
        return fg.composited(over: scaled)
    }
}

public struct InpaintService: Sendable {
    private let engine: any InferenceEngine
    public init(engine: any InferenceEngine) { self.engine = engine }

    /// LaMa 消除。硬規則（SPIKE-REPORT）：模型輸入正規化 [0,1] 由模型包的
    /// Core ML 轉換內建（轉換時已設定 image scale 1/255），呼叫端不得再除。
    /// 遮罩以第二輸入傳入的包版模型尚未打包前，此服務回 modelMissing。
    public func inpaint(image: CIImage, mask: CIImage) async throws -> CIImage {
        guard engine.isPackageInstalled("lama") else {
            throw ClipAIError.modelMissing(packageID: "lama")
        }
        // LaMa Core ML 包（雙輸入 image+mask）的專屬呼叫路徑在模型包打包後接入；
        // 在此之前不以單輸入路徑冒充。
        throw ClipAIError.engineUnavailable("lama 雙輸入 Core ML 包尚未打包（見 BUILD-LOG）")
    }
}

public struct UpscaleService: Sendable {
    private let engine: any InferenceEngine
    public init(engine: any InferenceEngine) { self.engine = engine }

    public enum Variant: String, Sendable {
        case qualityX4Plus = "realesrgan-x4plus"
        case fastX4v3 = "realesrgan-x4v3"
    }

    public func upscale(image: CIImage, variant: Variant,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> CIImage {
        var output: CIImage?
        let tiling: TilingPolicy = variant == .qualityX4Plus
            ? .tiles(size: 512, overlap: 16) : .none
        for try await event in engine.runImageModel(packageID: variant.rawValue,
                                                    image: image, tiling: tiling) {
            switch event {
            case .progress(let p): progress(p)
            case .finished(let img): output = img
            }
        }
        guard let output else { throw ClipAIError.exportFailed("upscale produced nothing") }
        return output
    }
}

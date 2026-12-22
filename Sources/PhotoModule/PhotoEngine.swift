import Foundation
import CoreImage
import CoreTypes
import ProjectStore
import FilterEngine
import VisionEngine
import AIFeatures

/// PhotoModule 核心邏輯（非 UI）：修圖參數鏈、美顏形變、消除/去背/超解析，
/// 步驟以 photoSteps 參數保存（順序：修圖→形變→消除→去背合成→超解析，
/// ARCHITECTURE.md §3.2），匯出時才依序實體化渲染。
public final class PhotoEngine: @unchecked Sendable {
    public let store: any ProjectStoring
    public let landmarks: any LandmarkProvider
    public let matting: MattingService
    public let inpaint: InpaintService
    public let upscaleService: UpscaleService
    private let ciContext = CIContext()

    public init(store: any ProjectStoring, landmarks: any LandmarkProvider,
                matting: MattingService, inpaint: InpaintService,
                upscaleService: UpscaleService) {
        self.store = store
        self.landmarks = landmarks
        self.matting = matting
        self.inpaint = inpaint
        self.upscaleService = upscaleService
    }

    /// 依 photoSteps 順序渲染單張照片專案的來源圖。
    public func render(project: ProjectFile, sourceImage: CIImage,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> CIImage {
        var image = sourceImage
        let steps = project.photoSteps
        for (index, step) in steps.enumerated() {
            switch step.type {
            case "filter":
                image = FilterChain.apply(step.chain ?? [], to: image)
            case "warp":
                image = WarpEngine.warp(image, operations: step.operations ?? [], context: ciContext)
            case "inpaint":
                // 遮罩圖由呼叫端以衍生 Asset 提供；此處以全圖遮罩參數近似不可行，
                // 明確要求 maskAssetID 對應的遮罩已載入為 CIImage 的版本見 renderAsync 版本。
                throw ClipAIError.engineUnavailable("inpaint 需要遮罩圖，請走 renderWithMask")
            case "matteComposite":
                image = try await matting.matte(image: image)
            case "upscale":
                let variant: UpscaleService.Variant =
                    step.variant == "fastX4v3" ? .fastX4v3 : .qualityX4Plus
                image = try await upscaleService.upscale(image: image, variant: variant,
                                                         progress: { _ in })
            default:
                break
            }
            progress(Double(index + 1) / Double(max(1, steps.count)))
        }
        return image
    }

    /// 美顏：偵測臉部關鍵點 → 產生部位 warp 操作並寫入 photoSteps。
    public func applyBeautyAsync(project: ProjectFile, cgImage: CGImage,
                                 slimFace: Double, jawline: Double,
                                 enlargeEyes: Double) async throws -> ProjectFile {
        let faces = try await landmarks.faceLandmarks(in: cgImage)
        guard let face = faces.first else {
            throw ClipAIError.assetUnreadable("未偵測到臉部")
        }
        var ops: [WarpOperation] = []
        if slimFace > 0 { ops += BeautyWarpFactory.slimFace(face: face, strength: slimFace) }
        if jawline > 0 { ops += BeautyWarpFactory.jawline(face: face, strength: jawline) }
        if enlargeEyes > 0 { ops += BeautyWarpFactory.enlargeEyes(face: face, strength: enlargeEyes) }
        var project = project
        project.photoSteps.removeAll { $0.type == "warp" }
        if !ops.isEmpty {
            // warp 步驟插在 filter 之後（管線順序：修圖→形變）。
            let insertAt = project.photoSteps.lastIndex { $0.type == "filter" }.map { $0 + 1 } ?? 0
            project.photoSteps.insert(PhotoStep(type: "warp", operations: ops), at: insertAt)
        }
        try store.saveProject(project)
        return project
    }

    /// 把渲染結果寫成檔案（JPEG）。
    public func writeJPEG(_ image: CIImage, to url: URL, quality: Double = 0.92) throws {
        guard let cg = ciContext.createCGImage(image, from: image.extent) else {
            throw ClipAIError.exportFailed("render to CGImage failed")
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
        guard let dest else { throw ClipAIError.exportFailed("cannot create JPEG destination") }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ClipAIError.exportFailed("JPEG finalize failed")
        }
    }
}

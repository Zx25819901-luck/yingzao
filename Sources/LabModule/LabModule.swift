import Foundation
import CoreImage
import CoreTypes

/// 實驗區（ARCHITECTURE.md §2.8）：勉強級功能集中隔離，feature flag 預設關閉。
/// 授權紅線（§8.1）：InSwapper 權重為非商用/個人測試授權——不上架、
/// 不散布含權重 IPA、不商用；開啟換臉前必須先顯示授權聲明並取得同意。
public struct LabFlags: Sendable {
    public var faceSwapEnabled = false
    public var livePortraitEnabled = false
    public var watermarkRemovalEnabled = false
    public var licenseAcknowledged = false
    public init() {}
}

public protocol FaceSwapService: Sendable {
    func swap(videoAssetID: String, faceImage: CIImage,
              progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

/// 換臉佔位實作：閘門行為完整（flag/授權/模型包三道檢查），引擎本體
/// （InSwapper via ONNX Runtime）列第三期，接入前一律如實回錯，不冒充可用。
public struct GatedFaceSwapService: FaceSwapService, Sendable {
    private let flags: @Sendable () -> LabFlags
    private let isPackageInstalled: @Sendable (String) -> Bool
    public init(flags: @escaping @Sendable () -> LabFlags,
                isPackageInstalled: @escaping @Sendable (String) -> Bool) {
        self.flags = flags
        self.isPackageInstalled = isPackageInstalled
    }

    public func swap(videoAssetID: String, faceImage: CIImage,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let flags = flags()
        guard flags.faceSwapEnabled, flags.licenseAcknowledged else {
            throw ClipAIError.licenseGateClosed
        }
        guard isPackageInstalled("inswapper-128") else {
            throw ClipAIError.modelMissing(packageID: "inswapper-128")
        }
        throw ClipAIError.engineUnavailable("InSwapper ORT 引擎列第三期（見 ARCHITECTURE §7 實驗區）")
    }
}

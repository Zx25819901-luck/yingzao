import Foundation
import CoreTypes
import ProjectStore
import MediaCore
import AudioIntelligence
import VisionEngine
import FilterEngine
import ModelRuntime
import AIFeatures
import LabModule
import EditorModule
import PhotoModule

/// 相依注入組裝（ARCHITECTURE.md §1/§2.10）：App 啟動時把引擎實作接上，
/// 模組層只持有 protocol。換實作（例：關鍵點 Vision→MediaPipe）只動這裡。
@MainActor
public final class EngineAssembly: ObservableObject {
    public let store: FileProjectStore
    public let packageStore: ModelPackageStore
    public let inference: CoreMLInferenceEngine
    public let editor: EditorEngine
    public let photo: PhotoEngine
    @Published public var labFlags = LabFlags()
    @Published public var providerRegistry = ProviderRegistry()

    public init() {
        let store = FileProjectStore.defaultStore()
        self.store = store
        let catalog = ModelPackageStore.loadBundledCatalog()
            ?? ModelCatalog(catalogVersion: 1, updatedAt: nil, packages: [])
        let modelsRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YingZao/Models", isDirectory: true)
        let packageStore = ModelPackageStore(root: modelsRoot, catalog: catalog)
        self.packageStore = packageStore
        let inference = CoreMLInferenceEngine(store: packageStore)
        self.inference = inference
        let timeline = AVTimelineEngine()
        self.editor = EditorEngine(
            store: store,
            timeline: timeline,
            analyzer: AVAudioAnalyzer(),
            recognizer: WhisperCppBridge(modelFileURL: { id in
                packageStore.installedModelURL(id)
            }))
        self.photo = PhotoEngine(
            store: store,
            landmarks: VisionLandmarkProvider(),
            matting: MattingService(engine: inference),
            inpaint: InpaintService(engine: inference),
            upscaleService: UpscaleService(engine: inference))
    }

    public func faceSwapService() -> GatedFaceSwapService {
        let packageStore = self.packageStore
        return GatedFaceSwapService(
            flags: { [weak self] in self?.labFlags ?? LabFlags() },
            isPackageInstalled: { packageStore.isInstalled($0) })
    }
}

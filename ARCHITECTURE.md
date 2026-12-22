# 整合版 iOS 軟體架構設計（ClipAI 剪輯 ＋ AI 影像創作工作室）

- 文件日期：2026-12-22
- 任務來源：用戶指示——動工前先把架構想好，再用算力去做。本文件為**設計定案**，本階段不寫 App 程式。
- 上游文件：`MERGED-SPEC.md`（選型研究，17 項功能判定：可做 10／勉強 4／不切實際 3）；工作室八功能原始定義見 `~/memory/topics/spaces.md`。
- 現況基線：`~/workspace/clipai-ios/` 只有單一 app target（`Sources/ClipAI/` 兩支 Swift 檔：`ClipAIApp.swift`、`ContentView.swift`）＋ XcodeGen `project.yml`（deploymentTarget iOS 16.0、bundle id `com.clipai.editor`）＋ GitHub Actions 未簽名 IPA 流程。本架構在此之上演進，不推倒重來。
- 目標裝置：iPhone 15 Pro Max（A17 Pro、8GB RAM）基準機；iOS 下限建議 **17.0**（理由見 §8）。
- **雙平台補充（2026-12-22）**：用戶拍板雙平台一起設計。Windows 版架構、雙平台共用核心（本文件 §5 專案格式與 §4.2 模型包 catalog 為單一事實來源）、現成開源底座評估（結論：雙平台皆不 fork 整套編輯器，改採自寫＋借寬鬆授權模組；iOS 維持本文件自寫案）見 **`ARCHITECTURE-PC.md`**；可行度實作證據（MODNet／LaMa／Whisper／Real-ESRGAN／FFmpeg 五項）見 **`spikes/SPIKE-REPORT.md`**——其中 LaMa 輸入正規化 [0,1]、Whisper 輸出簡體需轉繁體兩項發現，已回註該報告並適用本文件 §2.3/§2.6 的實作。

---

## 1. 總體架構圖（文字版）

四層，**相依只能由上往下**（UI → 模組 → 引擎 → 資料）；下層永遠不 import 上層；跨模組溝通只走引擎層的公開 protocol，不直接互呼。

```
┌──────────────────────────────────────────────────────────────┐
│ UI 層 (SwiftUI)                                              │
│  AppShell ── 四大入口：剪輯 / 修圖美顏 / AI 工具 / 專案庫     │
│  各功能畫面只持有 ViewModel，不直接碰 AVFoundation / Core ML  │
└──────────────┬───────────────────────────────────────────────┘
               │ 呼叫功能模組的公開 API（async / AsyncStream 進度）
┌──────────────▼───────────────────────────────────────────────┐
│ 功能模組層                                                    │
│  EditorModule      影片剪輯、自動剪輯、去靜音、字幕、Ken Burns│
│  PhotoModule       修圖調色、美顏形變、局部消除              │
│  AIToolsModule     去背合成、超解析、人物入鏡                │
│  LabModule         實驗區（換臉、LivePortrait、去浮水印）    │
│                    ── 預設關閉，feature flag 控制              │
└──────────────┬───────────────────────────────────────────────┘
               │ 只透過引擎層 protocol（TimelineEngine / ImageEngine /
               │   InferenceEngine / AnalysisEngine）
┌──────────────▼───────────────────────────────────────────────┐
│ 引擎層                                                        │
│  CoreMedia      剪輯引擎：AVMutableComposition 時間軸、      │
│                 轉場、混音、燒字幕、VideoToolbox 匯出         │
│  FilterEngine   影像引擎：Core Image 濾鏡鏈、自寫 Metal      │
│                 liquify/warp、即時預覽渲染                    │
│  ModelRuntime   模型推論層：Core ML 統一佇列、tiling、       │
│                 記憶體預算、ORT session（三期）；             │
│                 含 GenerationProvider 預留 adapter（§4.4）   │
│  AudioIntelligence  分析引擎：PCM 能量、場景切換、音量峰值、 │
│                 whisper.cpp 橋接                              │
│  VisionKit      Vision 封裝：臉部 76 點、人體姿態、人物分割  │
│                 備援；（二期）MediaPipe 478 點                │
└──────────────┬───────────────────────────────────────────────┘
               │ 讀寫專案檔 / 素材 / 模型包（只經 ProjectStore 與
               │   ModelPackageStore 兩個門面）
┌──────────────▼───────────────────────────────────────────────┐
│ 資料層                                                        │
│  ProjectStore      專案檔（JSON，§5）、素材索引、非破壞編輯  │
│                    參數棧、專案庫                             │
│  AssetLibrary      沙盒素材目錄、縮圖快取、匯出成品           │
│  ModelPackageStore 模型包清單、下載、SHA-256 校驗、版本、    │
│                    磁碟配額                                  │
└──────────────────────────────────────────────────────────────┘
```

**層間介面定義方式**

- UI ↔ 模組：模組對外只暴露 `Feature` 入口型別＋`async throws` 函式與 `AsyncStream<Progress>` 進度流；ViewModel 不得 import AVFoundation / CoreML / Metal。
- 模組 ↔ 引擎：引擎以 protocol 定義能力（`TimelineEngine`、`ImageEngine`、`InferenceEngine`、`AudioAnalyzer`、`LandmarkProvider`），模組持有 protocol 參照（依賴注入，App 啟動時由 `EngineAssembly` 組裝），方便日後換實作（例：關鍵點 Vision → MediaPipe 只換 `VisionKit` 實作）。
- 引擎 ↔ 資料：引擎不直接碰檔案路徑，只透過 `ProjectStore` / `ModelPackageStore` 取得 `URL` 與串流；所有寫入走這兩個門面，保證專案檔格式只有一個寫入者。
- 全域錯誤型別：`ClipAIError`（`assetUnreadable`、`exportFailed`、`modelMissing(packageID)`、`modelChecksumMismatch`、`outOfMemoryBudget`、`cancelled`、`licenseGateClosed`），UI 層依此顯示人話訊息。

---

## 2. 模組切分

沿用 MERGED-SPEC §三的八模組切分並細化。組織方式：XcodeGen `project.yml` 內定義多個 framework target（或 SPM local package），`AppShell` 為唯一 app target，其餘皆 library。

### 2.1 AppShell（UI 層，app target）

- 職責：SwiftUI 導覽（剪輯／修圖美顏／AI 工具／專案庫）、全域設定、開源授權頁、實驗區開關與授權聲明頁、深色模式與本地化（zh-Hant 為主）。
- 對外 API：無（最上層）。內部以 `Tab` enum 與 `NavigationStack` path 管理；透過 `EngineAssembly.makeFeatureContext() -> FeatureContext` 取得模組入口。

### 2.2 CoreMedia（引擎層）

- 職責：一切影片時間軸運算——composition 建立、裁切、合併、轉場、混音、字幕燒入、匯出預設（9:16／16:9／1:1、自適應）、縮圖與波形抽取。VideoToolbox 硬體編碼。
- 關鍵型別／簽名草案：

```swift
public protocol TimelineEngine {
    func loadTimeline(project: ProjectFile) async throws -> Timeline
    func export(_ timeline: Timeline, preset: ExportPreset,
                progress: @Sendable (Double) -> Void) async throws -> URL
    func thumbnail(assetID: String, at time: CMTime, maxSize: CGSize) async throws -> CGImage
    func audioSamples(assetID: String) async throws -> [Float]  // 供分析引擎用
}
public struct Timeline: Sendable {           // 由 ProjectFile 的 clips/effects 編譯而來
    var composition: AVMutableComposition  // 僅引擎內部持有，不外洩到模組層
    var duration: CMTime
}
public enum ExportPreset: String, Codable { case vertical916, landscape169, square11, source }
```

- 相依：AVFoundation、VideoToolbox；資料層僅經 `ProjectStore`。

### 2.3 AudioIntelligence（引擎層）

- 職責：PCM 能量分析（去靜音切段）、場景切換偵測（幀差分）、音量峰值與人臉出現率（向 VisionKit 要結果）→ 自動剪輯評分排序；whisper.cpp 橋接（C++ interop，Core ML 走 ANE）產生字幕時間軸（SRT 匯出、燒入交 CoreMedia）。
- 關鍵簽名：

```swift
public protocol AudioAnalyzer {
    func silenceSegments(assetID: String, thresholdDB: Float) async throws -> [TimeRange]
    func highlightScores(assetID: String, weights: ScoreWeights) async throws -> [ScoredSegment]
}
public protocol SpeechRecognizer {
    func transcribe(assetID: String, model: WhisperModelSize, language: String?)
        -> AsyncThrowingStream<SubtitleCue, Error>
}
public struct SubtitleCue: Codable, Sendable { var start: Double; var end: Double; var text: String }
```

- 相依：AVFoundation、whisper.cpp（xcframework/SPM）；人臉出現率經 `LandmarkProvider`。

### 2.4 VisionKit（引擎層）

- 職責：Vision 請求統一封裝——臉部關鍵點（76 點）、人體姿態關鍵點、人物分割（備援去背）；座標正規化（影像座標 ↔ 檢視座標）集中在此，模組層不自己換算。二期以 MediaPipe Face Landmarker（478 點）實作同一 protocol 升級精度。
- 關鍵簽名：

```swift
public protocol LandmarkProvider {
    func faceLandmarks(in image: CGImage) async throws -> [FaceLandmarks]   // 正規化座標 0...1
    func bodyPose(in image: CGImage) async throws -> BodyPose?
    func personMask(in image: CGImage) async throws -> CVPixelBuffer?       // 備援去背
}
public struct FaceLandmarks: Sendable { var points: [CGPoint]; var boundingBox: CGRect; var roll: Double? }
```

- 相依：Vision；（二期）MediaPipe Tasks（Apache-2.0）。

### 2.5 FilterEngine（引擎層）

- 職責：Core Image 濾鏡鏈（修圖調色、合成、直方圖匹配）；自寫 Metal liquify/warp（美顏形變：控制點＋半徑＋強度，平滑衰減比照 Web 版已驗證流程）；即時預覽渲染（MTKView／CIContext 共享）。GPUImage3（BSD-3）只在需要其現成濾鏡時以單一濾鏡形式局部引用，不作地基。
- 關鍵簽名：

```swift
public protocol ImageEngine {
    func applyFilterChain(_ chain: [FilterStep], to image: CIImage) -> CIImage
    func warp(_ image: CIImage, operations: [WarpOperation]) -> CIImage  // Metal 實作
    func composite(foreground: CIImage, mask: CIImage, over background: CIImage) -> CIImage
}
public struct WarpOperation: Codable, Sendable {
    var center: CGPoint; var radius: Float; var vector: CGVector; var falloff: Float
}
public struct FilterStep: Codable, Sendable { var kind: String; var params: [String: Double] }
```

- 相依：Core Image、Metal、CoreGraphics。

### 2.6 ModelRuntime（引擎層，模型推論層）

- 職責：所有本機模型推論的唯一入口——功能包下載／校驗／載入（經 ModelPackageStore）、Core ML 模型快取、tiling 切塊推論（超解析、LaMa 大圖）、推論佇列（串行化 GPU/ANE 工作、背景執行、進度回報、可取消）、記憶體預算守門（單次推論峰值上限、超限自動降 tile 尺寸）；三期加 ONNX Runtime session 管理（換臉）。
- 關鍵簽名：

```swift
public protocol InferenceEngine {
    func run(_ request: InferenceRequest) -> AsyncThrowingStream<InferenceEvent, Error>
    func isPackageInstalled(_ id: ModelPackageID) -> Bool
    func installPackage(_ id: ModelPackageID) -> AsyncThrowingStream<Double, Error> // 下載進度
}
public struct InferenceRequest: Sendable {
    var packageID: ModelPackageID
    var inputs: [InferenceTensor]        // 影像以 CVPixelBuffer 包裝傳入
    var tiling: TilingPolicy             // .none / .tiles(size:overlap:)
    var memoryBudgetMB: Int
}
public enum InferenceEvent: Sendable { case progress(Double), case finished([InferenceTensor]) }
```

- 相依：Core ML；（三期）ONNX Runtime SPM（MIT）；資料存取只經 `ModelPackageStore`。
- **預留 adapter（本期只定義 protocol、不實作）**：見 §4.4 `GenerationProvider`。

### 2.7 AIFeatures（功能模組層）

- 職責：AI 工具的業務邏輯組合——Matting（MODNet 主力／U²-Net 通用物體／Vision 備援）、Inpaint（LaMa＋筆刷遮罩）、Upscale（Real-ESRGAN tiling）、PhotoToVideo（Ken Burns；參數編譯成 Timeline 交 CoreMedia 匯出）、VideoComposite（人物入鏡＝去背＋逐幀合成＋調色一致化）。
- 關鍵簽名（節錄）：

```swift
public struct MattingService {
    func matte(image: CGImage, engine: MattingEngine) async throws -> CGImage // 回傳帶 alpha
}
public struct UpscaleService {
    func upscale(image: CGImage, variant: UpscaleVariant) -> AsyncThrowingStream<Double, Error> // 完成後寫入 AssetLibrary
}
public enum UpscaleVariant: String, Codable { case qualityX4Plus, fastX4v3 }  // fast 需 iOS 18
```

- 相依：ModelRuntime、VisionKit、FilterEngine、CoreMedia（皆 protocol）。

### 2.8 LabModule（功能模組層，實驗區）

- 職責：勉強級功能集中隔離——FaceSwap（InSwapper via ORT）、LivePortrait、WatermarkRemoval（LaMa 逐幀，限固定位置短片段）。全部由 feature flag `LabFlags` 控制、預設關閉；開啟換臉前強制顯示授權聲明頁並記錄同意（本機記錄，不上傳）。
- 關鍵簽名：

```swift
public protocol FaceSwapService {
    func swap(videoAssetID: String, faceImage: CGImage,
              progress: @Sendable (Double) -> Void) async throws -> URL
}
public struct LabFlags { public var faceSwapEnabled = false; public var livePortraitEnabled = false }
```

- 相依：ModelRuntime（ORT 路徑）、VisionKit（偵測對齊，**禁用 InsightFace 偵測模型**）、CoreMedia。

### 2.9 ProjectStore（資料層）

- 職責：專案檔（§5 JSON）唯一讀寫者、專案庫索引、素材索引、非破壞性編輯參數棧（所有編輯只存參數，不改原素材；匯出時才實體化）、自動存檔與版本快照。
- 關鍵簽名：

```swift
public protocol ProjectStoring {
    func createProject(name: String) throws -> ProjectFile
    func loadProject(id: UUID) throws -> ProjectFile
    func saveProject(_ project: ProjectFile) throws
    func listProjects() throws -> [ProjectSummary]
}
```

### 2.10 相依關係總覽

```
AppShell ──► EditorModule / PhotoModule / AIToolsModule(AIFeatures) / LabModule
EditorModule ──► CoreMedia, AudioIntelligence, VisionKit, ProjectStore
PhotoModule  ──► FilterEngine, VisionKit, AIFeatures(消除), ProjectStore
AIFeatures   ──► ModelRuntime, VisionKit, FilterEngine, CoreMedia
LabModule    ──► ModelRuntime(ORT), VisionKit, CoreMedia
ModelRuntime ──► ModelPackageStore
全部模組 ──► ClipAIError / 共用型別（CoreTypes 小模組：ProjectFile、TimeRange 等）
```

`CoreTypes` 為零相依的共用型別模組（專案格式、錯誤、進度型別），所有層可 import 它，它不 import 任何人——避免循環相依。

---

## 3. 核心資料流

### 3.1 影片管線：匯入 → 剪輯 → 字幕 → 匯出

```
PHPicker 選片
  └─► AssetLibrary.copyIntoSandbox() → 產生 assetID、縮圖、媒體資訊（長度/尺寸/音軌）
  └─► ProjectStore.createProject() → clips[] 加入一段（trim 全長、effects 空）
剪輯（EditorModule）
  ├─► 手動：trim / split / reorder / 轉場 / 配樂 → 只改 ProjectFile 的 clips/effects 參數
  ├─► 去靜音：AudioIntelligence.silenceSegments(thresholdDB)
  │        → 回傳保留段 → 寫成 clips 的 trim 集合（參數化，可反悔）
  ├─► 自動剪輯：highlightScores（場景切換＋音量峰值＋人臉率加權）
  │        → 候選段列表 UI 勾選 → 同上寫入參數
  └─► 預覽：CoreMedia 以 ProjectFile 即時編譯 AVMutableComposition → AVPlayer 播放
字幕
  └─► SpeechRecognizer.transcribe()（whisper small 內建 / medium 功能包）
        → [SubtitleCue] 存專案 subtitles 軌 → 匯出時二選一：燒入（CoreMedia）或 .srt 旁掛
匯出
  └─► TimelineEngine.export(preset) → VideoToolbox 硬編 → AssetLibrary 成品區
        → 分享面板 / 存相簿；進度經 AsyncStream 回 UI，可取消
```

要點：**全程非破壞**——composition 只在預覽與匯出時由參數即時編譯，任何一步都可回退；分析結果（靜音段、評分、字幕）都以參數形式存專案檔，不產生中間影片檔。

### 3.2 照片管線：匯入 → 修圖/美顏/去背/超解析 → 匯出

```
PHPicker 選圖 → AssetLibrary（assetID、原圖永不覆寫）
修圖（PhotoModule → FilterEngine）
  └─► 調色/濾鏡 = FilterStep 參數鏈，即時預覽（CIContext），存參數不存圖
美顏形變（PhotoModule → VisionKit + FilterEngine）
  └─► LandmarkProvider.faceLandmarks() → UI 產生/編輯 WarpOperation 清單
        （控制框可拖動對位，沿用 Web 版互動）→ warp() Metal 即時預覽 → 存參數
去背/合成（AIToolsModule → AIFeatures.Matting）
  └─► ModelRuntime.run(MODNet) → alpha 圖（衍生 Asset，標記 derivedFrom）
        → FilterEngine.composite(新背景)＋直方圖匹配調色 → 存參數＋衍生圖參照
局部消除（PhotoModule → AIFeatures.Inpaint）
  └─► 筆刷遮罩（存遮罩圖 Asset）→ LaMa tiling 推論 → 衍生圖
超解析（AIToolsModule → AIFeatures.Upscale）
  └─► ModelRuntime tiling 推論（x4plus 品質版 / x4v3 快速版）→ 衍生圖（大檔，串流寫入）
匯出：把參數鏈＋衍生圖依序實體化渲染 → 成品存相簿/分享
```

要點：照片管線的「步驟」即專案檔裡的 `photoSteps[]`（§5），順序固定為 修圖 → 形變 → 消除 → 去背合成 → 超解析，UI 可跳步、可關閉任一步，渲染時照序套用。

### 3.3 模板系統（剪映式：參數化專案檔＋素材空位＋卡點）

設計原則：**模板就是一份 ProjectFile**，差別只在 clips 的來源欄位是「空位」而非實際素材；套用模板＝把用戶素材填入空位、依卡點自動裁切對齊，產出一份一般專案（之後可再手動改）。不另立格式。

模板檔案格式（`.cliptemplate`，內容即 JSON，schema 與 §5 共用，`kind: "template"`）：

```jsonc
{
  "kind": "template",
  "templateMeta": {
    "id": "tmpl-sunset-vlog-916",
    "title": "夕陽 Vlog 卡點",
    "aspect": "9:16",
    "previewVideo": "preview.mp4",        // 模板包內附預覽
    "music": { "file": "track.m4a", "bpm": 102, "license": "builtin-cc0" }
  },
  "slots": [
    { "slotID": "s1", "accepts": "video", "minDuration": 2.0 },
    { "slotID": "s2", "accepts": "photo", "minDuration": 0.0 },
    { "slotID": "s3", "accepts": "any",   "minDuration": 1.2 }
  ],
  "beats": [0.0, 0.59, 1.18, 2.36, 3.54],   // 卡點（秒），片段邊界對齊最近卡點
  "clips": [
    { "source": { "slot": "s1" }, "timelineStart": 0.0, "duration": 1.18,
      "effects": [ { "type": "transition", "name": "fade", "duration": 0.2 } ] },
    { "source": { "slot": "s2" }, "timelineStart": 1.18, "duration": 1.18,
      "effects": [ { "type": "kenburns", "fromScale": 1.0, "toScale": 1.15 } ] }
  ],
  "subtitles": { "style": "pop", "cues": [] }   // 樣式預設，內容套用時由 ASR 或手輸產生
}
```

- **空位（slot）**：宣告接受類型（photo/video/any）、最短時長；套用時 UI 以 slot 為單位讓用戶逐格選素材；照片自動轉 Ken Burns 段、影片自動裁到卡點長度。
- **卡點（beats）**：模板作者（或第一期先由我們手作）標定秒數陣列；套用演算法：每段影片以「音量峰值／場景切換點」對齊段首卡點做微調（±0.3s 內），對不齊就硬切卡點。
- **模板包**：`.cliptemplate` JSON＋預覽影片＋音樂檔打成一個資料夾/zip 放在 App 內建模板庫；日後可擴充為下載式模板包（比照模型包管理，但本期只內建 3–5 個手作模板驗证格式）。
- 套用產物是普通 `kind: "project"` 專案檔，模板與專案從此同格式維護（§5）。

---

## 4. 模型包策略

### 4.1 模型清單與轉換路線

| 模型 | 用途 | iOS 形式 | 轉換工作 | 體積 | 內建/下載 |
|---|---|---|---|---|---|
| MODNet | 人像去背 | Core ML（現成轉換） | 無，直接採用（Apache-2.0） | ~14MB | **內建** |
| U²-Net (u2netp) | 通用物體去背 | Core ML（現成轉換） | 無 | ~5MB | **內建** |
| Real-ESRGAN general-x4v3 | 超解析快速版 | Core ML（現成，iOS 18+） | 無 | ~2.5MB | **內建** |
| Real-ESRGAN x4plus | 超解析品質版 | Core ML（現成轉換，iOS 17+） | 無；computeUnits 照轉換者驗證設定，勿亂改（FP16 溢位坑） | ~59MB（FP16 版 34MB） | 功能包下載 |
| LaMa | 局部消除 | Core ML（現成轉換；6-bit 量化版 39.9MB 優先評估） | 無；512–800px 工作解析度、大圖 tiling | 187MB（量化版 ~40MB） | 功能包下載 |
| Whisper small | 自動字幕（預設） | whisper.cpp＋Core ML encoder（官方 iOS 範例路線） | 依官方範例打包 | ~0.5GB | 功能包下載（首次進字幕功能時提示） |
| Whisper medium | 自動字幕（高準度） | 同上 | 同上 | ~1.5GB | 功能包下載（選用） |
| InSwapper (128) | 換臉（三期） | ONNX＋ORT CoreML EP | 無（權重取得與授權見 §8 紅線） | ~554MB | 功能包下載＋實驗區閘門 |
| LivePortrait | 照片臉部動畫（三期） | 需**自行**轉 ONNX→Core ML；偵測器換 Vision | 高（無現成 iOS 轉換，spike 先行） | ~261MB（fp16） | 功能包下載＋實驗區 |

### 4.2 版本管理

- 每個模型包有 manifest（隨 App 發布的 `model-catalog.json` 描述「有哪些包、哪個版本、哪裡下載」；App 更新可帶新版 catalog，catalog 本身也可指向遠端 JSON 以便不發版就換包——**本期先做 App 內建 catalog，遠端 catalog 列為預留**）：

```jsonc
{
  "packageID": "realesrgan-x4plus",
  "version": "1.0.0",
  "minIOS": "17.0",
  "url": "https://…/realesrgan-x4plus-1.0.0.mlpackage.zip",
  "sha256": "…",
  "sizeMB": 34,
  "license": "BSD-3-Clause",
  "requiredByFeatures": ["upscale-quality"]
}
```

- 專案檔只記錄「功能＋模型包版本需求」（如 `"upscale": {"variant": "qualityX4Plus"}`），不綁死模型檔路徑；換模型版本不破壞舊專案（推論結果可能微差，屬可接受範圍，匯出成品一旦產生即為定版檔案）。
- ModelPackageStore 負責：下載（URLSession 背景傳輸、斷點續傳）、SHA-256 校驗、解壓、版本比對、磁碟配額（預設上限 4GB，超限提示清理最久未用包）。

### 4.3 推論統一介面

- 所有模型一律經 `ModelRuntime.InferenceEngine.run(InferenceRequest)`（§2.6）：模組層不直接持有 `MLModel` / ORT session。
- 統一約定：輸入輸出以 `CVPixelBuffer`／`MLMultiArray` 包裝的 `InferenceTensor` 表示；tiling、computeUnits、記憶體預算由 ModelRuntime 依 manifest 內的 `runtimeProfile` 決定，功能模組不得自行設定（避免重蹈 FP16 溢位坑）。
- 佇列策略：推論請求串行化（同時只跑一個重推論），UI 訂閱 `InferenceEvent` 顯示進度；逐幀類任務（影片去背、逐幀消除）採串流逐幀呼叫，幀間釋放中間 buffer。

### 4.4 生成式外接預留（本期不實作）

為「不切實際 3 項」（影片生成、動作移植、生成式動作修改）與將來可能的雲端生成，ModelRuntime 旁預留一條**平行的** provider 介面（注意：這與本機 `InferenceEngine` 分開，因為外接 API 是網路任務、計費與授權邏輯完全不同）：

```swift
public protocol GenerationProvider {              // 本期僅定義，無任何實作
    var providerID: String { get }                // 未來如 "openai" / "google-gemini"
    func capabilities() -> [GenerationCapability] // .videoGeneration / .motionTransfer / .generativeEdit
    func submit(_ job: GenerationJob) -> AsyncThrowingStream<GenerationEvent, Error>
}
public struct GenerationJob: Sendable { var capability: GenerationCapability; var inputs: [String]; var params: [String: String] }
```

- 預留範圍僅止於：protocol 定義、LabModule 內的佔位入口（顯示「未開放」）、專案檔 `effects` 的 `provider` 欄位可為 `null`。
- **是否啟用、接哪一家、API 金鑰與費用由誰負擔，屬未決問題（§8），等用戶拍板才實作**；本期 IPA 內不含任何外接生成呼叫。

---

## 5. 專案檔格式（JSON schema 草案）

一份格式三用：**專案、模板、（套用後的）成品工程**共用同一 schema，以 `kind` 區分。副檔名 `.clipproj`（模板 `.cliptemplate`），內容為 JSON；素材以 assetID 參照沙盒檔案，不內嵌媒體本體（模板包的音樂/預覽除外，隨包附帶）。

```jsonc
{
  "schemaVersion": 1,
  "kind": "project",                    // "project" | "template"
  "id": "3F2504E0-…",
  "title": "我的影片",
  "createdAt": "2026-12-22T15:00:00+08:00",
  "updatedAt": "2026-12-22T15:20:00+08:00",
  "canvas": { "aspect": "9:16", "width": 1080, "height": 1920, "fps": 30 },

  "assets": [                            // 素材索引（實體在 AssetLibrary）
    { "assetID": "a1", "type": "video", "file": "assets/a1.mov", "duration": 12.4 },
    { "assetID": "a2", "type": "photo", "file": "assets/a2.jpg" },
    { "assetID": "a3", "type": "audio", "file": "assets/a3.m4a", "origin": "builtin" }
  ],

  "clips": [                             // 影片時間軸（模板時 source 可為 slot）
    {
      "clipID": "c1",
      "source": { "assetID": "a1" },     // 模板寫法：{ "slot": "s1" }
      "sourceRange": { "start": 2.0, "duration": 3.5 },
      "timelineStart": 0.0,
      "speed": 1.0,
      "volume": 1.0,
      "transform": { "scale": 1.0, "x": 0.0, "y": 0.0, "rotation": 0.0 },
      "effects": [
        { "type": "transition", "name": "crossDissolve", "duration": 0.3 },
        { "type": "filter", "chain": [ { "kind": "exposure", "params": { "ev": 0.2 } } ] },
        { "type": "kenburns", "fromScale": 1.0, "toScale": 1.12, "anchor": "center" }
      ]
    }
  ],

  "audioTracks": [
    { "trackID": "bgm", "source": { "assetID": "a3" }, "volume": 0.35, "fadeOut": 1.0, "duckUnderVoice": true }
  ],

  "subtitles": {
    "source": "asr",                     // "asr" | "manual" | "none"
    "model": "whisper-small",
    "burnIn": true,
    "style": { "fontSize": 44, "color": "#FFFFFF", "stroke": "#000000", "position": "bottom" },
    "cues": [ { "start": 0.4, "end": 2.1, "text": "…" } ]
  },

  "photoSteps": [                        // 照片管線（單圖專案或片段靜幀用）
    { "type": "filter", "chain": [ { "kind": "vibrance", "params": { "amount": 0.3 } } ] },
    { "type": "warp", "operations": [ { "center": [0.42, 0.38], "radius": 0.08, "vector": [-0.01, 0.0], "falloff": 0.7 } ] },
    { "type": "inpaint", "maskAssetID": "a7", "packageID": "lama" },
    { "type": "matteComposite", "backgroundAssetID": "a8", "packageID": "modnet" },
    { "type": "upscale", "variant": "qualityX4Plus", "packageID": "realesrgan-x4plus" }
  ],

  "templateMeta": null,                  // kind=template 時填 §3.3 的結構（含 slots/beats）
  "beats": null,                         // 模板卡點；一般專案套用模板後可保留供再對齊
  "exportHistory": [ { "preset": "vertical916", "file": "exports/e1.mp4", "at": "2026-12-22T15:30:00+08:00" } ]
}
```

設計要點：

- **參數化、非破壞**：clips/photoSteps 只存參數與參照；原素材永不修改；同一專案可反覆改參數重匯出。
- **前向相容**：`schemaVersion` 控版，讀檔時做 migrate（v1 起步，遷移函式集中在 ProjectStore）；未知 `effects.type` 讀入時保留原 JSON 不丟棄（round-trip 安全）。
- **模板相容**：`source.slot` 與 `source.assetID` 互斥二選一；驗證器（ProjectStore 內）依 `kind` 檢查必填欄位。
- 座標一律正規化 0...1（warp center、transform），避免與像素尺寸綁死，換匯出解析度不破版。

---

## 6. 建置管線

沿用既有已通流程並擴充（XcodeGen＋GitHub Actions macos-14＋未簽名 IPA＋免費憑證側載）：

```
開發機/CI 推版 → GitHub Actions (macos-14)
  1. checkout
  2. 安裝 XcodeGen → 以 project.yml 產生 .xcodeproj
     （project.yml 改版：deploymentTarget iOS 17.0；新增 §2 各模組 target；
      whisper.cpp 以 SPM/xcframework 引入、ONNX Runtime SPM 僅 Lab target 引用）
  3. xcodebuild archive（CODE_SIGNING_ALLOWED=NO）→ 未簽名 .app
  4. 打包 Payload/ → ClipAI-unsigned.ipa（artifact 上傳）
用戶側
  5. AltStore / SideStore 以個人 Apple ID 免費憑證簽名側載
  6. 每 7 天由 AltStore 背景自動刷新（既有流程不變）
```

模型包外置後的打包注意事項：

- **IPA 本體只含小模型**（MODNet 14MB＋u2netp 5MB＋Real-ESRGAN x4v3 2.5MB ≈ 22MB），IPA 保持瘦身（目標 < 150MB），降低側載安裝失敗率與刷新時間。
- 大模型（Whisper、LaMa、Real-ESRGAN x4plus、實驗區模型）**不進 IPA**：由 ModelPackageStore 在首次使用該功能時下載（§4.2）。CI 不需處理模型檔，但 `model-catalog.json` 隨 App 內建，模型檔託管位置（GitHub Releases 或其他靜態託管）需在第一期動工前定案（§8 未決點）。
- Core ML 模型編譯：`.mlpackage` 在建置時由 Xcode 自動編成 `.mlmodelc`；功能包下載的則是**已編譯或可在裝置端編譯的格式**（下載 `.mlpackage` zip，裝置端 `MLModel.compileModel` 後快取編譯產物）——此流程需在第二期開工前以 Real-ESRGAN x4plus 實測一輪（spike，§8）。
- 建置變體：以編譯旗標 `LAB_ENABLED` 控制 LabModule 是否鏈入 IPA——**預設發佈給用戶自用的 IPA 可含實驗區但功能預設關閉**；若日後要給他人檔案，一律產出 `LAB_ENABLED=OFF` 的乾淨版（且不含 InSwapper 下載入口），守授權紅線。
- 版本號策略：App 版本（MARKETING_VERSION）與 model-catalog 版本、專案 schemaVersion 三者獨立遞增，互不綁死。

---

## 7. 分期施工表

複雜度：S（1–2 天級）／M（數天級）／L（一週以上或含未驗證技術）。驗收方式皆以「iPhone 15 Pro Max 實機側載跑通」為準，模擬器不算數（延續用戶實機驗收慣例）。

### 第一期（照 MERGED-SPEC 建議順序；全授權乾淨、無大模型下載）

| # | 施工項 | 模組 | 前置依賴 | 驗收方式 | 複雜度 |
|---|---|---|---|---|---|
| 1.1 | 專案骨架重構：多 target 切分、CoreTypes、ProjectStore＋專案檔 v1、EngineAssembly 注入 | 全部 | project.yml 改版、iOS 17 定案 | 開/存/重開專案不遺失；舊雛形選片裁切功能在新架構下回歸通過 | M |
| 1.2 | 剪輯核心升級：多片段合併、轉場、配樂混音、匯出預設（9:16/16:9/1:1） | CoreMedia | 1.1 | 三段不同來源影片合併＋轉場＋BGM 匯出，實機播放無黑幀、音畫同步 | M |
| 1.3 | 去靜音：PCM 能量分析＋閾值 UI＋切段寫回參數 | AudioIntelligence | 1.2 | 一段有明顯靜音的口播片，去靜音後長度縮短且語句不被切斷（閾值可調） | S |
| 1.4 | 自動剪輯評分：場景切換＋音量峰值＋人臉率 → 候選段勾選 | AudioIntelligence、VisionKit | 1.3 | 一段 3 分鐘生活片產出候選精華段，人工抽查命中率可接受 | M |
| 1.5 | 自動字幕：whisper.cpp 整合（small 先行）、字幕軌編輯、燒入＋SRT 匯出 | AudioIntelligence、CoreMedia | 1.2；whisper 模型包下載流程（ModelPackageStore 最小版） | 中文口播 1 分鐘，字幕可讀、時間對位誤差 < 0.5s，燒入與 SRT 兩種匯出皆成 | L |
| 1.6 | 修圖：Core Image 調色/濾鏡鏈＋參數化保存＋前後對比 | PhotoModule、FilterEngine | 1.1 | 五種濾鏡參數存入 photoSteps、重開專案可復現、匯出與預覽一致 | S |
| 1.7 | 美顏形變：Vision 76 點＋Metal warp（臉部 8 項＋身材 8 項，移植 Web 版互動：控制框拖動對位、強度滑桿） | PhotoModule、VisionKit、FilterEngine | 1.6；warp spike（§8）先行 | 自拍實測瘦臉/長腿等主要項目有效且不穿幫（強度中段），參數可存可復現 | L |
| 1.8 | 照片轉影片 A：Ken Burns（推拉搖移關鍵幀＋轉場＋配樂） | EditorModule、CoreMedia | 1.2 | 5 張照片產出 15 秒直式影片，運動平滑、音樂對齊 | S |
| 1.9 | 模板系統 v1：模板格式讀取、slot 填素材、beats 卡點對齊、內建 3 個手作模板 | EditorModule、ProjectStore | 1.2、1.8 | 任一模板套 4 段隨手素材一鍵成片，段界對齊卡點，產物可再手動編輯 | M |
| 1.10 | 模型包管理完整版：catalog、下載/校驗/配額、Real-ESRGAN x4v3 內建快速超解析（兼驗證 ModelRuntime 管線） | ModelRuntime、ModelPackageStore、AIFeatures | 1.1 | 斷網重開不壞；x4v3 超解析一張照片成功且品質對照 VM 版無明顯差異 | M |

### 第二期（AI 模型包；皆寬鬆授權）

| # | 施工項 | 模組 | 前置依賴 | 驗收方式 | 複雜度 |
|---|---|---|---|---|---|
| 2.1 | 去背合成：MODNet＋U²-Net、換背景、直方圖調色一致化 | AIFeatures | 1.10；Core ML 下載/編譯 spike | 人像去背髮絲邊緣可接受、換背景後色調不違和 | M |
| 2.2 | 影片人物入鏡：逐幀摳像＋合成（custom compositor） | AIFeatures、CoreMedia | 2.1 | 10 秒 1080p 片段人物入鏡無明顯閃爍、處理時間可接受（實測記錄） | L |
| 2.3 | 局部消除：LaMa 功能包＋筆刷遮罩＋大圖 tiling | AIFeatures、PhotoModule | 1.10 | 消除路人/雜物，補洞不露餡（800px 工作解析度下） | M |
| 2.4 | 超解析品質版：Real-ESRGAN x4plus 功能包＋tiling | AIFeatures | 1.10 | 與今日 VM 版同圖對照，品質一致；大圖不 OOM | M |
| 2.5 | 美顏精度升級：MediaPipe 478 點替換 LandmarkProvider 實作 | VisionKit | 1.7 | 同組照片 A/B 對照，細部形變（眼、唇周）精度優於 76 點版 | M |

### 實驗區（勉強 4 項；預設關閉，不進一、二期主線）

| # | 施工項 | 前置依賴 | 驗收方式 | 複雜度 |
|---|---|---|---|---|
| E1 | 換臉 InSwapper（ORT CoreML EP、Vision 對齊、泊松融合） | 二期完成；授權聲明頁與三條紅線落實 | 短片段換臉跑通即算（相似度不作通過門檻，屬已知未解問題） | L |
| E2 | LivePortrait 照片動畫 | 自行轉換 spike 先判定速度（§8） | 512px 單張動畫產出、速度可忍受才繼續 | L |
| E3 | 去浮水印（固定位置、短片段，LaMa 逐幀） | 2.3 | 10 秒內固定浮水印片段，無明顯閃爍 | M |
| E4 | 短片段影片超解析（逐幀 Real-ESRGAN） | 2.4 | 5 秒片段完成，時間成本實測記錄後由用戶決定去留 | M |

### 排除（不切實際 3 項）

影片生成、動作移植、生成式動作修改——不排期、不實作；僅在 §4.4 保留 `GenerationProvider` 介面位置，待用戶日後拍板是否外接 GPT/Gemini API。

---

## 8. 風險與未決問題

### 8.1 授權紅線（硬性）

- **InSwapper 權重**：非商用研究／個人測試授權。紅線三條：①不上架 App Store；②含權重的 IPA 不散布他人；③不作任何商用暗示。發給他人的建置必須 `LAB_ENABLED=OFF`（§6）。LivePortrait 權重雖 MIT，但其官方 pipeline 內附的 InsightFace 偵測模型同為非商用——架構已定：偵測一律用 Vision，不引入該模型。
- 其餘組件授權皆寬鬆（MIT／BSD-3／Apache-2.0），App 內附開源授權頁即可；FFmpeg 不引入，避開 GPL 傳染面（FFmpegKitNext 僅列備胎）。

### 8.2 iOS 版本下限：建議 17.0

- 理由：LaMa 與 Real-ESRGAN x4plus 的現成 Core ML 轉換最低要求 iOS 17；拉到 17 可直接採用、省去自轉風險。代價：放棄 iOS 16 裝置——用戶基準機為 iPhone 15 Pro Max（可跑 iOS 17/18），自用情境無實際損失。
- Real-ESRGAN x4v3 全 ANE 快速版需 iOS 18：以 runtime 判斷分流（iOS 18 用快速版、17 用 x4plus），不為它拉高下限。
- **待用戶拍板**：deployment target 16 → 17（本文件建議 17）。

### 8.3 效能未驗證點（動工前 spike 清單）

| Spike | 驗證內容 | 影響的施工項 | 判定標準 |
|---|---|---|---|
| S1 Metal warp 效能 | 自寫 liquify 在全圖解析度下即時預覽幀率 | 1.7 美顏形變 | 拖動滑桿預覽 ≥ 30fps |
| S2 下載式 Core ML 編譯 | `.mlpackage` 功能包在裝置端 compile＋載入＋推論全流程（以 x4plus 試） | 1.10、第二期全部 | 下載→可用 < 2 分鐘（不含下載時間）、推論數值與內建版一致 |
| S3 Whisper 中文準度/速度 | small 模型在 A17 Pro 上跑 1 分鐘中文口播的耗時與錯字率 | 1.5 字幕 | 即時率 ≥ 2x（1 分鐘音訊 < 30 秒跑完）、錯字率可接受 |
| S4 逐幀摳像速度 | MODNet 1080p 逐幀＋合成的每幀耗時 | 2.2 人物入鏡 | 實測後決定解析度上限（必要時降 720p） |
| S5 ORT＋InSwapper 幀速 | iPhone 實測 ms/幀（公開數據為 Mac 級，不可外推） | E1 換臉 | 先實測再決定抽幀/降解析策略；不達標就維持實驗標示 |
| S6 LivePortrait 轉換 | ONNX→Core ML 轉換可行性與 512px 推論速度 | E2 | 轉不出或慢到不可用即砍，不硬做 |

### 8.4 其他風險

- **記憶體（jetsam）**：8GB 裝置單 App 上限更低；大圖 tiling 與逐幀串流已在架構層強制（§2.6、§4.3），但 Real-ESRGAN x4plus 峰值約 500MB＋LaMa 同場景疊加仍需實測，ModelRuntime 的記憶體預算守門不可省。
- **免費憑證 7 天重簽**：既有痛點不變；IPA 瘦身（模型外置）可降低刷新失敗率，但功能包在重裝/重簽後是否保留取決於側載工具行為——需在第一期以 AltStore 實測一次「重簽後模型包還在不在」，不在的話要在 App 內做一鍵重下載。
- **換臉相似度**：雲端版已驗收未解，本機化不改善；實驗區定位為「跑通流程」，不對用戶承諾像不像。

### 8.5 需要用戶拍板的未決點

1. **App 名稱**：沿用 ClipAI 還是改名（整合後已不只是剪輯；bundle id `com.clipai.editor` 是否一併改，改了等於新 App、舊版資料不繼承）。
2. **iOS 下限**：16 → 17（本文件建議 17，見 §8.2）。
3. **外接生成 API 預留深度**：只留 protocol 佔位（本期建議），還是要連 API 金鑰管理畫面一起做？以及日後若啟用，接 OpenAI 還是 Gemini、費用歸屬——本期一律不實作，只需確認「預留」即可。
4. **模型包託管位置**：GitHub Releases（公開 repo 連結任何人可下載，模型皆開源授權、無個資問題）或其他託管；影響 1.5/1.10 的下載 URL 寫法。
5. **模板首發題材**：第一期內建 3 個手作模板要哪種風格（Vlog 卡點／照片回憶／口播字幕款），或先只做格式、模板日後再補。

---

*本文件為動工前設計定案；§8.5 五項未決點經用戶拍板後，即可依 §7 第一期施工表逐項開工。*

# 雙平台架構擴充（Windows 版 ＋ 共用核心）

- 文件日期：2026-12-22
- 任務來源：用戶 2026-12-22 14:54 拍板——雙平台一起設計、架構先出來、可行度要實踐；15:00 補充——可以先參考網上的現成開源專案，不一定要全部自己做（本文件 §4 即為此新增的底座評估）。
- 上游文件：`ARCHITECTURE.md`（iOS 架構定案，本文件與其**互相引用、共用同一份專案格式**，不另立打架的規格）、`MERGED-SPEC.md`（選型與 17 項功能判定）、`spikes/SPIKE-REPORT.md`（五項可行度實作證據）。
- Windows 目標機：用戶 Windows PC，**GTX 1650 4GB VRAM**、已裝 Ollama。設計原則：GPU 用得上就用、用不上自動降級，不因無 GPU 而壞死。

---

## 1. 雙平台總覽：共用核心、平台引擎分開

```
┌──────────────────────── 共用核心（單一事實來源） ────────────────────────┐
│ 專案/模板格式 JSON schema（ARCHITECTURE.md §5，kind/slots/beats）        │
│ 功能模組切分概念（Editor / Photo / AITools / Lab 四模組與其職責）         │
│ 模型包 catalog 格式（packageID/version/sha256/license，§4.2 of iOS 文件）│
│ GenerationProvider 介面概念（外接生成預留，雙平台同形）                  │
└──────────────┬──────────────────────────────────┬────────────────────────┘
               │ iOS 實作                          │ Windows 實作
┌──────────────▼───────────────┐   ┌───────────────▼────────────────────────┐
│ Swift / SwiftUI              │   │ Tauri 2 殼 ＋ Web 前端（介面層）        │
│ AVFoundation 剪輯引擎         │   │ Python sidecar（功能模組＋引擎層）      │
│ Core Image / Metal 影像引擎   │   │  ├ FFmpeg 剪輯引擎（JSON→filtergraph）  │
│ Core ML / ORT 推論            │   │  ├ ONNX Runtime（CUDA→DirectML→CPU）   │
│ whisper.cpp 字幕              │   │  ├ faster-whisper 字幕（CUDA 可用）     │
│ 模型包：沙盒下載              │   │  └ 模型包：隨安裝包/首次下載（同 catalog）│
└──────────────────────────────┘   └────────────────────────────────────────┘
```

共用的是「格式與概念」，不是程式碼：兩平台語言不同（Swift vs Python/Web），硬抽共用程式碼只會兩邊都彆扭。共用核心以**文件＋schema 檔案**形式存在於 repo 的 `shared/` 目錄（`project-schema.json`、`model-catalog.json` 範本、模板範例），雙平台各自實作 ProjectStore／ModelPackageStore 對它做讀寫一致性測試（同一組 golden 專案檔在兩平台開檔結果一致，才算過）。

### 1.1 模組對照表

| 共用模組概念 | iOS 實作 | Windows 實作 |
|---|---|---|
| AppShell（UI） | SwiftUI 四大入口 | Tauri 2 ＋ Web 前端（剪映/美圖式介面，另案設計中） |
| EditorModule | CoreMedia（AVFoundation） | Python `editor` 模組 → 編譯 FFmpeg filtergraph 執行 |
| PhotoModule | FilterEngine（Core Image＋Metal warp） | Python `photo` 模組（Pillow/OpenCV 濾鏡鏈＋warp，GPU 走 ONNX/自寫 shader 後議） |
| AIToolsModule | AIFeatures（Core ML） | Python `aitools` 模組（ONNX Runtime 統一推論） |
| LabModule | LabModule（ORT，預設關閉） | Python `lab` 模組（同樣 feature flag 預設關閉、授權紅線相同） |
| AudioIntelligence | whisper.cpp | faster-whisper（CTranslate2）；分析（去靜音/評分）自寫 numpy |
| ModelRuntime | Core ML 佇列 | ONNX Runtime session 管理＋provider 降級鏈 |
| ProjectStore | SwiftData/檔案 | Python＋同 schema JSON 檔案 |

---

## 2. Windows 引擎層選型（查證結論）

### 2.1 殼與介面：Tauri 2 ＋ Python sidecar（建議案）

- **Tauri 2**（MIT/Apache-2.0，2.x 穩定版，2026 年仍活躍維護）：用系統 WebView2 渲染前端，安裝包可壓到 10MB 級、閒置記憶體 30–50MB 級；對照 Electron（MIT）需自帶 Chromium，安裝包 80MB 起跳、閒置 200MB+。本產品介面要做成剪映/美圖秀秀式的現代 Web 介面，兩者都做得到，但 Tauri 的體積與記憶體對「還要同時跑 AI 推論」的機器（用戶 4GB VRAM、系統 RAM 有限）友善得多。
- **Python sidecar 模式**（Tauri 官方支援的 externalBin 模式，社群主流作法）：Python 後端以 PyInstaller 打成獨立 exe 隨 App 出貨，Tauri 啟動它、前端經 localhost HTTP（127.0.0.1 隨機埠＋啟動 token）呼叫。選 Python 的理由：AI 生態全在 Python（ONNX Runtime、faster-whisper、Real-ESRGAN、rembg 皆 Python 原生），spike 已在本機以 Python 全數跑通（`spikes/SPIKE-REPORT.md`），等於引擎層已有可動的原型碼。
- 備案：純 Python 桌面（PySide6，LGPL）——少一層 Web 前端，介面精緻度與開發速度不如 Web 路線，且與 iOS 版「介面概念」無法共用設計稿；列備案不採用。

### 2.2 推論：ONNX Runtime ＋ provider 降級鏈

- `onnxruntime-gpu`（PyPI 官方 wheel，1.19+ 預設 CUDA 12.x）支援 GTX 1650（Turing，CC 7.5）。降級鏈：**CUDA EP → DirectML EP（`onnxruntime-directml`，免裝 CUDA、任何 DX12 顯卡可用）→ CPU EP**，啟動時自動探測、設定頁可手動指定。
- 4GB VRAM 預算（fp32 權重實測/估算）：MODNet 26MB 級、LaMa fp32 208MB（推論峰值約 1–1.5GB）、Real-ESRGAN x4plus 約 64MB 權重＋tile 啟用記憶體（512 tile 約 1–2GB）、InSwapper 554MB——**同時只載入一個重模型**（沿用 iOS ModelRuntime 的串行佇列＋記憶體預算守門概念），tiling 必開。此預算下五項 spike 模型在 1650 上皆可跑，速度為 CPU 值的數倍至數十倍（須在用戶實機驗證，列 §6 spike W1）。
- CUDA 相依打包注意（Windows 端最大工程風險）：onnxruntime-gpu 需要 CUDA runtime/cuDNN DLL。作法：以 pip 的 `nvidia-cudnn-cu12` 等 wheel 把 DLL 收進 sidecar 打包清單，或在建置機以 torch CUDA 版的隨附 DLL 為來源；**禁止要求用戶手動裝 CUDA Toolkit**（安裝體驗紅線）。此項列 spike W2 驗證（乾淨 Windows 環境安裝→CUDA EP 可用）。

### 2.3 剪輯引擎：FFmpeg（JSON → filtergraph 編譯器）

- Spike 5 已實證：本機 FFmpeg 9.1 以 `xfade`＋`acrossfade`＋`amix` 完成合併＋轉場＋配樂全管線（`spikes/ffmpeg-merge/`）。Windows 版沿用此路線：EditorModule 把共用專案 JSON 編譯成 filtergraph 字串再呼叫 FFmpeg 子程序——與 iOS 版「JSON 編譯成 AVMutableComposition」是同一設計、不同後端。
- 匯出加速：GTX 1650 具 NVENC，FFmpeg 以 `h264_nvenc`/`hevc_nvenc` 硬編，匯出速度遠勝 CPU 軟編；無 GPU 時自動回 `libx264`。
- FFmpeg 發行版與授權：採 gyan.dev/BtbN 的 full build（含 libx264 等 GPL 組件）——**個人自用無虞；若日後要散布，須改用 LGPL build 或自行以 LGPL 設定編譯**（與 iOS 文件 §8.1 的 FFmpeg 授權註記同一原則）。版本鎖定並記錄於建置文件，不跟隨最新版漂移。
- MLT 不作 Windows 剪輯引擎（理由見 §4.3）：其定位在 §4 評估。

### 2.4 字幕：faster-whisper

Spike 3 已驗證中文可用（small/int8）。Windows 版直接用 faster-whisper（MIT）＋CTranslate2，GTX 1650 上以 CUDA＋fp16/int8 執行，預期快於即時數倍（實機待驗，spike W1 一併測）。字幕後處理（簡→繁 OpenCC、逐字時間戳細分）雙平台共用規格、各自實作。模型包沿用共用 catalog（whisper small 466MB／medium 選配）。

### 2.5 Ollama 的位置

用戶機已裝 Ollama（本地 LLM）。本期**不依賴**它；架構上它是最現成的「本機 GenerationProvider」候選（例如日後做 AI 標題建議、字幕潤稿），介面位置比照 iOS §4.4 預留，本期零實作。

---

## 3. Windows 打包與安裝

| 環節 | 路線 | 備註 |
|---|---|---|
| Python 後端 | PyInstaller（GPL-2.0 with linking exception，工具本身授權不傳染產物）打成 onedir sidecar | torch/onnxruntime 體積大，onedir 啟動快於 onefile |
| 前端＋殼 | Tauri bundler 產出 **NSIS 安裝程式**（Tauri 官方內建，亦支援 WiX/MSI） | NSIS 為 zlib/libpng 授權，開源免費 |
| 簽名 | **不需要**：個人自用不經商店分發，Windows 不強制簽名 | 未簽名 exe 首次執行會跳 SmartScreen「不明發行者」，點「仍要執行」一次即可——這是體驗註記，不是阻礙；與 iOS 免費憑證 7 天重簽相比，裝一次長期可用 |
| 模型包 | 小模型隨安裝包；大模型（Whisper、LaMa、ESRGAN x4plus、InSwapper）首次使用下載（共用 catalog＋SHA-256） | 安裝包目標 < 400MB（不含大模型） |
| 更新 | 手動換版即可（專案檔向前相容由共用 schema 的 migrate 規則保證） | 不做自動更新機制（自用情境不必要） |

建置機需求：一台 Windows（即用戶本機）即可完成全部打包，不需雲端 Mac；CI 可選（GitHub Actions windows runner 亦可，Tauri 官方支援）。

---

## 4. 現成開源底座評估（2026-12-22 用戶補充指示新增）

結論先行：**兩平台都不建議 fork 整套現成編輯器當底座**；建議「自寫殼與模組＋借用寬鬆授權的引擎/模組」（iOS 維持原案，Windows 依 §2）。理由與逐項證據如下。

### 4.1 桌面剪輯器逐個評估

| 專案 | 授權 | 維護狀態（2026-12 查證） | 已覆蓋我們的功能 | 當底座的改造量 | 判定 |
|---|---|---|---|---|---|
| **Kdenlive** 26.12.0 | GPL-3.0 | **活躍**（KDE 社群，2026-12-10 發 26.12） | 剪輯全套（多軌/轉場/特效/代理）、**自動字幕內建**（Whisper＋Vosk 雙引擎、ASS 字幕軌、逐字稿剪輯）、NVENC 匯出 | 極大：C++/Qt/KDE Frameworks 百萬行級；專案檔是 MLT XML，與共用 JSON schema 不同源，要嘛棄共用格式、要嘛寫雙向轉換＋替換其專案層（深手術）；我們的 AI 功能（美顏/去背/超解析/消除/模板卡點）在它裡面**一項都沒有**，仍須全部自寫，只是改寫進陌生的 C++ 大 codebase | 不 fork；其字幕/Whisper 整合方式可作設計參考 |
| **Shotcut** 26.11.15 | GPL-3.0 | **活躍**（每月發版） | 剪輯全套、字幕面板、**Speech-to-Text 內建**（whisper.cpp，24.10 起） | 同 Kdenlive：C++/Qt＋MLT XML 專案格式；AI 功能全缺；fork 等於接手整個 NLE 的維護面 | 不 fork；同上作參考 |
| **OpenShot** 4.3.0 | GPL-3.0 | 活躍（2026-12 發 4.3，Qt6＋Vulkan 管線） | 剪輯基本套（Python UI＋libopenshot C++ 引擎）、標題/轉場 | 中大：功能面最弱（無內建 STT、無 AI），fork 它省下的工比 Kdenlive/Shotcut 更少，引擎（libopenshot）與 UI 的耦合也不如 MLT 乾淨 | 不 fork |
| **Olive** 0.2 alpha | GPL-3.0 | **停滯**（官方自述 alpha/不穩定，2023 後無實質進展、無正式二進位） | 節點式合成概念 | — | **排除**（死專案不當底座） |
| **MLT framework** 7.42 | **LGPL-2.1**（框架與 mlt++；個別模組有 GPL 選項） | 活躍（2026-10 發 7.42） | 剪輯引擎本體（時間軸合成/轉場/混音/濾鏡，Kdenlive/Shotcut 的引擎） | 中：它是**函式庫**不是 App，授權也允許被非 GPL 程式連結。但：(1) Windows 上自行建置 MLT＋其模組相依是已知苦工；(2) 我們的專案 JSON 仍要寫一層 MLT XML 編譯器——與寫 FFmpeg filtergraph 編譯器同級工作量，而 FFmpeg 路線已被 Spike 5 實證、且匯出/格式支援更直接；(3) iOS 端用不上 MLT（無維護中的 iOS 路徑），共用核心不受益 | 不採用為主引擎；列為「日後若需要進階時間軸合成（如多軌即時預覽）時的升級選項」 |

### 4.2 修圖／AI 工具逐個評估

| 專案 | 授權 | 維護狀態 | 覆蓋功能 | 判定 |
|---|---|---|---|---|
| **IOPaint** 1.6.0 | Apache-2.0 | **已封存**（2025-08 repo archived、最後發版 2025-03；相依釘舊 Python ≤3.10） | 消除（LaMa 等）、RemoveBG 外掛、SAM 分割的**模型整合程式碼** | 不當活底座（死專案＋舊相依）；其模型載入/遮罩流程程式碼為 Apache-2.0，Windows 版 `aitools` 可合法借鑑實作 |
| **rembg** | MIT | 活躍（廣泛使用） | 去背（U²-Net/BiRefNet 等多模型，含 GPU 路徑） | **直接借用為模組**（Windows 端去背的備援/通用物體路徑；人像主力仍 MODNet，Spike 1 已驗） |
| **Upscayl** | AGPL-3.0 | 活躍 | 超解析（Electron＋Real-ESRGAN ncnn） | 僅參考：AGPL 傳染性強且只覆蓋單一功能，我們已有同模型更好的整合路徑（Spike 4） |
| **chaiNNer** | GPL-3.0 | 活躍 | 節點式影像管線（含超解析鏈） | 僅參考管線設計，不整合 |
| **GIMP／darktable／Photoflare** | GPL-3.0 | 皆活躍 | 傳統修圖（調色/圖層/濾鏡） | 不 fork：皆為大型傳統修圖器，無影片、无 AI 功能，與本產品「剪輯＋AI」重心重疊度低；基本修圖以 Pillow/OpenCV/Core Image 自寫濾鏡鏈成本更低 |

### 4.3 覆蓋率總覽（現成底座能替我們省下什麼）

| 我們的功能 | Kdenlive/Shotcut fork | 自寫＋借模組（建議案） |
|---|---|---|
| 剪輯/合併/轉場/配樂/匯出 | ✅ 現成（含成熟時間軸 UI） | ⚠️ 引擎靠 FFmpeg 編譯器（Spike 5 已通）；**互動時間軸 UI 要自寫**（最大自寫成本，誠實列明） |
| 自動字幕 | ✅ 現成（Whisper 已整合） | ⚠️ faster-whisper 自接（Spike 3 已通），字幕軌 UI 自寫 |
| 去靜音/自動剪輯評分 | ❌ 無（仍自寫） | ⚠️ 自寫（演算法已在 iOS 規格定義） |
| 修圖/美顏形變 | ❌ 無（仍自寫，且要寫進 Qt/C++） | ⚠️ 自寫（Python/Web 技術棧，迭代快） |
| 去背/消除/超解析 | ❌ 無（仍自寫） | ✅ 借模組（MODNet/LaMa/ESRGAN/rembg，Spike 1/2/4 已驗） |
| 照片轉影片/模板卡點 | ❌ 無（仍自寫） | ⚠️ 自寫（且模板格式正是共用核心，不容外來格式取代） |
| 專案格式雙平台共用 | ❌ **被 MLT XML 綁架，共用核心作廢** | ✅ JSON schema 單一事實來源 |
| 授權後路 | GPL-3.0：自用無礙，但日後任何散布/改閉源都被 copyleft 綁住 | 全寬鬆授權（MIT/BSD/Apache/LGPL 組件），後路乾淨 |

**一
...[truncated 4107 chars]
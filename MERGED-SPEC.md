# 整合版 iOS 軟體選型規格（ClipAI 剪輯 ＋ AI 影像創作工作室）

- 文件日期：2026-12-22
- 任務來源：用戶指示——把 ClipAI 剪輯功能與 AI 影像創作工作室功能整合為一個 iOS 軟體，**全程本機運算、不用雲端 AI 算力**，開源組件逐項查證後選型。
- 目標裝置：iPhone 15 Pro Max（A17 Pro、8GB RAM）為基準機。
- 打包路線（沿用既定）：GitHub Actions macos-14 雲端 Mac 編譯 → 未簽名 IPA → 免費憑證側載（7 天重簽）。XcodeGen（project.yml）產生專案。
- 現況基線：
  - ClipAI 雛形：SwiftUI、iOS 16+、已能選片＋區間裁切＋AVFoundation 匯出（`Sources/ClipAI/`，GitHub Actions 未簽名 IPA 流程已通）。
  - AI 影像創作工作室（Space）八功能：修圖、合成、動作修改、動作移植、照片轉影片、影片剪輯、影片融合照片、局部修改；另有拆出的美顏修圖室（臉部 8 項＋身材 8 項形變，Web 版已用 MediaPipe 關鍵點定位驗證過流程）。
  - 本機超解析能力已於 2026-12-22 在 VM 打通（Real-ESRGAN、torch CPU），本文件給出其 iOS 對應方案。

> 判定用語：**可做**＝有授權乾淨的開源／系統方案且 iPhone 效能可行；**勉強**＝技術可行但有效能、品質或授權附加條件；**不切實際**＝以目前開源生態與 iPhone 算力做不到或品質不堪用，不硬湊。

---

## 一、功能總表

| # | 功能（來源） | 本機方案 | 開源組件／授權 | 可行性 | 主要風險 |
|---|---|---|---|---|---|
| 1 | 影片剪輯：裁切／合併／轉場／配樂／匯出（ClipAI＋工作室） | AVFoundation 原生（AVMutableComposition＋VideoToolbox 硬體編碼） | Apple 系統框架，無第三方授權 | **可做** | 無；不需 FFmpeg |
| 2 | 自動剪輯：精華片段偵測（ClipAI 核心賣點） | 自寫訊號分析：場景切換（幀差分）、音量峰值、人臉出現率（Vision）評分排序 | AVFoundation＋Vision（系統） | **可做** | 「精華」是啟發式評分，品質需調參，非生成式 AI |
| 3 | 去靜音（ClipAI） | AVAssetReader 抽 PCM → 能量閾值切段 → 重組 composition | 自寫，系統框架 | **可做** | 閾值需可調；背景音樂持續的影片效果有限 |
| 4 | 自動字幕（ClipAI＋工作室剪輯） | whisper.cpp 本機 ASR（Core ML 走 ANE）＋字幕燒入／SRT 匯出 | whisper.cpp（MIT，ggml-org 維護，穩定版 v1.8.1，有官方 iOS 範例） | **可做** | 中文用 small/medium 模型較準，模型檔 0.5–1.5GB 需另行下載入 App；Apple Speech 備援的 zh-TW 本機辨識支援有限，不作主力 |
| 5 | 修圖：調色／濾鏡／基本編輯（工作室） | Core Image 內建濾鏡鏈；進階濾鏡備選 GPUImage3 | Core Image（系統）；GPUImage3 為 BSD-3-Clause（Swift/Metal、SPM），但最後 push 2024-07、低維護、無正式 release tag | **可做** | GPUImage3 只作備選不作地基；生成式修圖（文字指令改圖）不在此列，見做不到清單 |
| 6 | 美顏形變：瘦臉／下顎線／瘦身／長腿等 liquify（美顏修圖室 17 項） | 臉部關鍵點（Vision 76 點，或 MediaPipe Face Landmarker 478 點）＋ Metal mesh warp 局部推拉；身材用 Vision 人體姿態關鍵點＋同套 warp | Vision（系統）；MediaPipe（Apache-2.0，Google，含 iOS Tasks SDK） | **可做** | Web 版已驗證「關鍵點定位＋局部變形平滑衰減」流程可 work；iOS 版要重寫渲染層；強度過大會穿幫（Web 版實測下顎線／瘦手臂效果偏弱，需調參） |
| 7 | 合成：去背換背景／人物入鏡（工作室） | MODNet 人像摳圖（Core ML）＋ AVFoundation／Core Image 合成；通用物體用 U²-Net；粗需求備援 Vision 人物分割 | MODNet（Apache-2.0，官方 repo 明載 code/models/demos 皆 Apache-2.0；已有 Core ML/ExecuTorch 轉換，iPhone 17 Pro 實測 5.9ms/張）；U²-Net（Apache-2.0，u2netp 僅 4.7MB） | **可做** | 髮絲邊緣品質以 MODNet 為佳；Vision 內建分割邊緣較粗，只作備援。註：少數二手文章誤標 MODNet 為 CC BY-NC-SA，以官方 repo LICENSE 為準 |
| 8 | 局部修改：消除路人／補洞 inpaint（工作室） | LaMa Core ML 本機推論＋筆刷遮罩 UI | LaMa（Apache-2.0，code 與 weights 皆是）；現成 Core ML 轉換 mlboydaisuke/LaMa-CoreML（187MB、最低 iOS 17、附 iOS 範例 App lama-cleaner-iOS）；另有 6-bit 量化版僅 39.9MB 已被 iOS App 採用 | **可做** | 512–800px 工作解析度，大圖需切塊；FP16 在 ANE 有溢位坑，轉換參數須照原轉換者的 computeUnits 設定 |
| 9 | 超解析放大（2026-12-22 新增需求） | Real-ESRGAN Core ML：照片版直接採用現成轉換； tiling 切塊處理大圖 | Real-ESRGAN（BSD-3-Clause）；轉換現成：mlboydaisuke 版 x4plus（512→2048 tile、59MB、最低 iOS 17、BSD-3）；BitesBytesLab 版 general-x4v3（僅 2.5MB、iOS 18+、全 ANE、16.8ms/tile@A19 Pro）與 x4plus FP16 版（34MB、99.8% ANE） | **可做**（照片）；**勉強**（影片逐格：1080p 一分鐘＝1800 幀，逐幀 4x 在手機上是小時級，只適合短片段） | 與 VM 版同模型同權重，品質可對照；x4v3 版需 iOS 18，deployment target 要拉高（見架構節） |
| 10 | 影片融合照片—人物入鏡合成（工作室） | ＝#7 去背＋合成＋調色一致化（直方圖匹配） | 同 #7 | **可做** | 光影不一致會假，屬調色工程問題 |
| 11 | 影片融合照片—換臉（工作室，含影片剪輯的換臉案例） | InSwapper（inswapper_128.onnx）經 ONNX Runtime（CoreML EP）逐幀推論＋Vision 偵測對齊＋泊松融合 | ONNX Runtime（MIT，微軟官方 Swift Package）；**InSwapper 權重：非商用研究授權**（InsightFace 明文：預訓練模型僅供 non-commercial research；inswapper-512-live 更明定 academic/personal testing only，商用須另向 InsightFace 付費授權） | **勉強**（技術可做、授權有紅線，見下方專節） | 授權紅線＋相似度本來就是工作室未解的老問題（用戶 2026-12-18 驗收「換上去不像」），本機化不會自動變像 |
| 12 | 照片轉影片 A：Ken Burns 推拉搖移／幻燈片（工作室） | AVFoundation 逐幀渲染關鍵幀動畫＋轉場＋配樂 | 系統框架 | **可做** | 無 |
| 13 | 照片轉影片 B：臉部動畫（LivePortrait 類） | LivePortrait 權重轉 ONNX/Core ML 本機推論，偵測器換成 Vision（避開其內附的 InsightFace 模型） | LivePortrait 本體 MIT（約 130M 參數、fp16 約 261MB）；**注意：其官方 pipeline 內附的 InsightFace buffalo_l 偵測/關鍵點模型是非商用研究授權，必須替換**（已有 Android 端 MNN 轉換＋真機 App 先例證明網路本身可上手機） | **勉強**（列第三期實驗） | iOS 轉換與速度未有人驗證（512px 上限）；轉換工程量大；先做 A 版頂住需求 |
| 14 | 去浮水印（工作室影片剪輯勾選項） | 固定位置浮水印：LaMa 逐幀 inpaint 或遮罩模糊/裁切 | LaMa（Apache-2.0） | **勉強** | 逐幀 inpaint 慢且易閃爍；浮動浮水印做不到；只承諾固定位置、短片段 |
| 15 | 動作修改（生成式：換動作/改姿勢重繪）（工作室） | 無乾淨可行的本機方案 | 同類開源（Animate Anyone 系）皆 diffusion、伺服器級算力 | **不切實際** | 非生成替代品（變速、倒放、凍結幀、跳剪）可做，但那不是原功能，不冒充 |
| 16 | 動作移植（工作室） | 無（Animate Anyone／MimicMotion 類皆為 diffusion 大模型） | — | **不切實際** | 同上 |
| 17 | 影片生成（文生／圖生影片 diffusion）（工作室） | 無（SVD／CogVideoX／LTX 類權重數 GB–十數 GB、逐幀 diffusion 採樣） | — | **不切實際** | iPhone 記憶體（8GB、單 App 上限更低）與算力皆不足一個數量級；本機跑過的 Real-ESRGAN 是前饋 CNN，與 diffusion 影片不是同一量級 |

**統計：可做 10 項、勉強 4 項、不切實際 3 項**（#9 照片/影片分開計、#13 與 #12 分開計）。

---

## 二、逐項選型細節與證據

### 1. 影片剪輯引擎：AVFoundation 為主，FFmpeg 不作地基

- **FFmpegKit 已退役（查證屬實）**：原作者 2025-01-06 宣布退休，2025-04-01 起官方預編譯二進位全數下架（CocoaPods/Maven 下載回 404），repo 於 2026-07 被封存。任何「照舊教學裝 FFmpegKit」的方案現在都裝不起來。
- 後繼者 **FFmpegKitNext**（原作者 2026-07 起的延續專案）只給**原始碼**、要自己在 CI 編譯各平台二進位，且 FFmpeg 本身是 LGPL/GPL 雙軌——若編入 libx264 等 GPL 組件，整個 App 被 GPL 傳染。本專案是個人自用側載，風險可控但沒必要自找：ClipAI 需要的裁切、合併、轉場、混音、燒字幕、匯出，AVFoundation 全部原生支援且走 VideoToolbox 硬體編碼，速度與功耗都優於軟體 FFmpeg。
- 結論：**剪輯引擎＝AVFoundation**；FFmpegKitNext 僅列為「將來若遇到 AVFoundation 做不到的冷門格式/濾鏡時的備胎」，第一、二期不引入。
- 去靜音、場景切換、音量分析皆以 AVAssetReader 自寫，不需 FFmpeg 的 silencedetect。

### 2. 影像處理／美顏濾鏡

- **Core Image 為主**：系統內建、零授權、Metal 加速，調色與一般濾鏡足夠。
- **GPUImage3（BSD-3-Clause）**：Swift/Metal、SPM 可引，但最後一次 push 為 2024-07-25、無正式 release、作者明言不收外部增強——只在需要它現成濾鏡時局部引用，不作地基。
- **形變（瘦臉瘦身）不靠濾鏡庫，靠自寫 Metal warp**：關鍵點來源二選一——(a) Vision `VNDetectFaceLandmarksRequest`（76 點，系統免費、零依賴）；(b) MediaPipe Face Landmarker（Apache-2.0，478 點含虹膜，精度較好，且美顏修圖室 Web 版已用 MediaPipe 驗證過定位→變形流程）。建議第一期用 Vision 打通，478 點版列第二期精度升級。身材形變用 Vision 人體姿態（`VNDetectHumanBodyPoseRequest`）關鍵點＋同套 liquify，沿用 Web 版「局部變形＋平滑衰減＋控制框可拖動對位」的互動設計。
- OpenCV（4.x 為 Apache-2.0）iOS 有官方 xcframework，但本專案的功能幾乎用不到它，不引入，減少體積與維護面。

### 3. 超解析：Real-ESRGAN Core ML 已有現成轉換（與今日 VM 路線同源）

- 今日 VM 打通的是 PyTorch 版 Real-ESRGAN（BSD-3-Clause）。iOS 端**不需自己轉**：社群已有維護中的 Core ML 轉換且授權繼承 BSD-3——
  - x4plus 版：512×512 tile 進、2048 出，59MB，最低 iOS 17，峰值 RAM 約 500MB；
  - general-x4v3 版：僅 2.5MB、iOS 18+、全 ANE 執行，A19 Pro 實測 16.8ms/tile，適合預設快速模式；
  - x4plus FP16 版：34MB、99.8% 算子落在 ANE。
- 實作要點：大圖 tiling（重疊切塊再拼回）在 Swift 側自寫；computeUnits 必須照轉換者驗證過的設定，亂改會 FP16 溢位或數值漂移（轉換文件明示）。
- ONNX Runtime Mobile 是備選推論後端（同一模型 ONNX 版經 ORT CoreML EP），但既然有原生 Core ML 轉換，優先 Core ML、少一層依賴。

### 4. 人臉相關與換臉授權專節（最重要）

- 偵測/關鍵點/對齊：**Vision 原生**（免費、授權乾淨、A17 Pro 上夠快），不碰 InsightFace 的偵測模型（buffalo_l 等權重同為非商用研究授權）。
- 換臉模型只有兩條開源路，授權都有問題，必須明說：
  - **InSwapper（InsightFace）**：程式碼 MIT，但 **inswapper_128.onnx 權重僅授權非商用研究用途**；新版 inswapper-512-live 更明文「academic or personal testing only」，商用（含上架販售、接案）須另向 InsightFace 談企業授權。技術面已被證明可行：InsightFace 官方 2025-08 自己出了本機 iOS 換臉 App（inswapper-512-live），且 ONNX Runtime 的 CoreML EP 跑 inswapper 已有 27–42ms/幀級的公開優化紀錄（惟該數字為 Apple Silicon 通用數據，iPhone 上需實測，預期需降解析度或抽幀）。
  - **SimSwap**：CC-BY-NC 4.0（學術/非商用），且 2023-09 後實質停更，還依賴 InsightFace 模型——不採用。
- **對本專案的結論**：本 App 為用戶**個人自用、免費憑證側載、不上架、不販售、不散布**，落在 inswapper-512-live 授權的「personal testing」字面範圍內，第三期可做，但守三條紅線：①不上架 App Store；②含權重的 IPA 不散布給他人（散布＝distribution，授權不允許）；③不在 App 內宣稱或暗示商用。若日後想公開或商用，換臉功能必須整顆拔掉或取得 InsightFace 授權。
- 品質預期管理：工作室雲端版換臉的相似度用戶已驗收為未解，本機 InSwapper 是同一級模型，**不會因為搬到手機上就變像**；列第三期且預設關閉，定位為實驗功能。

### 5. 去背／合成

- **MODNet 為主力**：官方 repo 明載 Apache-2.0（code、models、demos），人像專用、免 trimap；已有 ExecuTorch/Core ML 轉換與實測（iPhone 17 Pro 上 Core ML 版 5.9ms/張、模型 13.8MB），品質與速度都適合即時預覽。
- U²-Net（Apache-2.0）補通用物體去背；u2netp 4.7MB 可常駐。
- Vision `VNGeneratePersonSegmentationRequest` 為零依賴備援（邊緣較粗）。
- 合成端：Core Image 合成＋直方圖調色一致化；影片人物入鏡用 AVFoundation custom compositor 逐幀摳像（MODNet 在 ANE 上毫秒級，1080p 逐幀可行性高，仍需實測）。

### 6. 生成類功能的誠實判定

- **影片生成、動作移植、生成式動作修改：不切實際**（理由見總表 #15–17）。這三項在工作室裡是靠雲端生成模型做的；用戶要求「不用雲端 AI 算力」後，它們沒有本機等價物，列入做不到清單，不以替代品冒充。
- **照片轉影片**拆兩半：Ken Burns 版可做（第一期）；LivePortrait 臉部動畫版勉強可做（第三期實驗）——其權重 MIT、體積約 261MB（fp16）本身可上手機，Android 已有 MNN 轉換真機先例；但 iOS 需自行轉 ONNX/Core ML、偵測模型須換 Vision 避授權、速度未驗證、解析度上限 512px。
- 靜態圖生成（SD 類）不在工作室八功能內，不在本文件範圍；若日後要加，Apple 的 ml-stable-diffusion（Core ML）是唯一現實路線，另案評估。

### 7. 打包與簽名相容性

- 既有 GitHub Actions（macos-14＋XcodeGen＋CODE_SIGNING_ALLOWED=NO→未簽名 IPA）流程與上述組件**相容**：Core ML 模型、whisper.cpp（C++，以 xcframework 或 SPM 引入）、ONNX Runtime 官方 SPM 皆可在無簽名建置下編譯；iOS 16 的 deployment target 需**調高到 iOS 17**（LaMa 與 Real-ESRGAN x4plus 的 Core ML 轉換最低要求 iOS 17；x4v3 ANE 版需 iOS 18，列為選用加速路徑，不擋主線）。
- 模型體積管理：全包內建會破 1GB（LaMa 187MB＋Real-ESRGAN 59MB＋Whisper medium 約 1.5GB＋InSwapper 554MB）。策略：核心小模型（MODNet 14MB、u2netp 5MB、Real-ESRGAN x4v3 2.5MB）內建；大模型做「功能包」於首次使用時下載到 App 沙盒（下載的是**模型檔**不是雲端算力，推論仍 100% 本機，符合用戶要求；且可依功能取捨）。
- 免費憑證 7 天重簽、AltStore/SideStore 刷新流程不變；注意 IPA 體積大時側載安裝時間與失敗率上升，功能包外置同時緩解此問題。
- 授權合規總表（隨 App 內建開源授權頁）：MIT（whisper.cpp、ONNX Runtime、LivePortrait 本體）、BSD-3（Real-ESRGAN、GPUImage3）、Apache-2.0（MODNet、U²-Net、LaMa、MediaPipe、OpenCV）——皆可商用等級的寬鬆授權；**唯一例外是 InSwapper 權重（非商用/個人測試）**，依第 4 節紅線處理。

---

## 三、建議架構（Swift 模組切分）

沿用現有 ClipAI SwiftUI 殼與 XcodeGen，新增模組（皆為 app 內 target / SPM local package）：

| 模組 | 職責 | 主要依賴 |
|---|---|---|
| `AppShell` | SwiftUI 導覽：剪輯／修圖美顏／AI 工具／專案庫 四大入口 | 現有 ClipAI App 改版 |
| `CoreMedia` | 剪輯引擎：composition 時間軸、裁切合併、轉場、混音、燒字幕、匯出預設（9:16/16:9/1:1） | AVFoundation、VideoToolbox |
| `AudioIntelligence` | 去靜音（PCM 能量分析）、場景/音量評分（自動剪輯）、whisper.cpp 橋接（C++ interop）與字幕時間軸 | AVFoundation、whisper.cpp |
| `VisionKit` | Vision 封裝：臉部關鍵點、人體姿態、人物分割備援；MediaPipe 478 點升級位 | Vision、（二期）MediaPipe Tasks |
| `FilterEngine` | Core Image 濾鏡鏈＋自寫 Metal liquify/warp（美顏形變）、即時預覽渲染 | Core Image、Metal、GPUImage3（選用） |
| `ModelRuntime` | Core ML 模型管理：功能包下載/校驗/載入、tiling 切塊推論、記憶體預算控制；ORT session 管理（三期） | Core ML、（三期）ONNX Runtime |
| `AIFeatures` | 各 AI 功能邏輯：Matting（MODNet/U2Net）、Inpaint（LaMa）、Upscale（Real-ESRGAN）、PhotoToVideo（Ken Burns；三期 LivePortrait）、FaceSwap（三期、預設關閉） | ModelRuntime、VisionKit、CoreMedia |
| `ProjectStore` | 專案與素材管理、非破壞性編輯記錄（參數化保存，可回退） | FileManager、SwiftData/Core Data |

設計原則：推論全部走 `ModelRuntime` 統一佇列（背景執行、進度回報、可取消）；大模型逐幀處理採串流（不整片載入記憶體），避免被 iOS jetsam 殺掉。

---

## 四、分期路線

**第一期（授權全乾淨、無大模型，先把殼與高頻功能做實）**
1. 剪輯核心升級：多片段合併、轉場、配樂、匯出預設（CoreMedia）。
2. 去靜音＋自動剪輯評分（AudioIntelligence 的訊號分析部分）。
3. whisper.cpp 自動字幕（先上 small 模型，中文可用；medium 做功能包）。
4. 修圖（Core Image）＋美顏形變（Vision 關鍵點＋Metal warp，移植 Web 版互動邏輯）。
5. 照片轉影片 A（Ken Burns）。

**第二期（AI 模型包，皆寬鬆授權）**
6. 合成/去背（MODNet＋U²-Net）含影片人物入鏡。
7. 局部修改（LaMa Core ML）。
8. 超解析照片（Real-ESRGAN x4plus 內建或功能包；x4v3 做 iOS 18 快速模式）。
9. 美顏關鍵點升級 MediaPipe 478 點（精度與 Web 版對齊）。

**第三期（實驗性質，預設關閉或標示實驗）**
10. 換臉（InSwapper via ORT；附授權紅線聲明頁；相似度預期管理）。
11. 照片轉影片 B（LivePortrait 轉換實驗，先驗速度再決定去留）。
12. 去浮水印（LaMa 逐幀，限固定位置短片段）、短片段影片超解析。

**不排期**：影片生成、動作移植、生成式動作修改（見做不到清單）。

---

## 五、做不到清單（老實列明）

1. **影片生成（文生影片／圖生影片）**：開源 diffusion 影片模型（SVD、CogVideoX、LTX 等）權重數 GB 起跳、逐幀多步採樣，iPhone 15 Pro Max 的記憶體與算力差一個數量級，且無授權乾淨的 iOS 實作。本機不可行，不做。
2. **動作移植**（把 A 的動作整套移到 B 身上，Animate Anyone／MimicMotion 類）：同為 diffusion 生成管線，本機不可行。
3. **生成式動作修改**（指令改動作/姿勢並重繪）：同上。變速、倒放、凍結、跳剪等**非生成**剪輯手法可做，但不等於原功能，不冒充。
4. **生成式修圖**（文字指令重繪照片，如「把背景換成海邊」整圖重生成）：屬 SD 圖像生成範疇，不在八功能「修圖」的本機對應範圍；本機修圖只做調色/濾鏡/形變/消除（LaMa 補洞）這一級。
5. **浮動/全屏浮水印去除**：逐幀 inpaint 追蹤浮動浮水印在手機上速度與穩定性都不堪用；只承諾固定位置浮水印、短片段（勉強級）。
6. **長影片逐幀超解析/逐幀換臉的即時處理**：只能離線慢速跑短片段，不承諾長片。
7. **換臉的商用/上架/散布**：InSwapper 授權不允許（見專節）；本 App 定位個人自用，此為授權邊界而非技術邊界。

---

## 六、證據來源（2026-12-22 查證）

- FFmpegKit 退役與二進位下架、FFmpegKitNext 原始碼接續：dev.to〈FFmpegKit Is Retired: 6 Video Editing Options〉、reelsdk.com 對照文（引原作者 "Saying Goodbye to FFmpegKit"）、ffmpeg-micro.com 彙整文。
- Real-ESRGAN Core ML 轉換（BSD-3、iOS 17+、59MB）：Hugging Face `mlboydaisuke/Real-ESRGAN-x4-CoreML`；ANE 優化版（iOS 18+、2.5MB/34MB、實測數據）：`BitesBytesLab/RealESRGAN-General-x4v3-CoreML`、`BitesBytesLab/RealESRGAN-x4plus-CoreML`；上游 github.com/xinntao/Real-ESRGAN（BSD-3-Clause）。
- InSwapper 授權：github.com/deepinsight/insightface README（程式碼 MIT、模型 non-commercial research、2025-11-24 更新要求 inswapper 系列聯繫授權）；insightface.ai 企業授權頁（明文 inswapper_128.onnx 公開權重限非商用學術研究）；inswapper-512-live 授權條款（academic/personal testing only）；官方 2025-08-18 發布本機 iOS 換臉 App 之公告（同 repo README news）。
- SimSwap 授權與停更：github.com/neuralchen/SimSwap README/License（CC-BY-NC 4.0、academic and non-commercial only；最後實質更新 2023-09）。
- ONNX Runtime iOS：微軟官方 SPM（github.com/microsoft/onnxruntime-swift-package-manager，MIT）；ORT CoreML EP 跑 inswapper 的公開優化紀錄（Pad reflect 分解 42ms→27ms）。
- MODNet（Apache-2.0）：github.com/ZHKKKe/MODNet LICENSE 段；Core ML/ExecuTorch 轉換與 iPhone 17 Pro 實測（MODNet 5.9ms、13.8MB）：github.com/john-rocky/executorch-samples 模型表、HF `mlboydaisuke/MODNet-ExecuTorch`。U²-Net Apache-2.0：github.com/xuebinqin/U-2-Net。
- LaMa（Apache-2.0）：github.com/advimman/lama；Core ML 轉換（187MB、iOS 17+、附 iOS 範例）：HF `mlboydaisuke/LaMa-CoreML`；量化 iOS 實例：HF `Dadm-n/lama-dilated-coreml`（39.9MB，SHxTLxST iOS App 採用）。
- whisper.cpp（MIT、v1.8.1、iOS 範例、Core ML ANE）：github.com/ggml-org/whisper.cpp README。
- GPUImage3（BSD-3、最後 push 2024-07-25、低維護）：github.com/BradLarson/GPUImage3 與 Swift Package Index 頁。
- LivePortrait（MIT、內附 InsightFace 模型非商用須替換）：github.com/KlingAIResearch/LivePortrait LICENSE 說明；HF `KlingTeam/LivePortrait`；Android MNN 本機轉換與授權拆分表：HF `latentdivergence/liveportrait-gpu`。
- 今日 VM 本機 Real-ESRGAN 打通紀錄：本專案 2026-12-22 工作紀錄（torch CPU＋realesrgan 0.3.0，A/B 兩規格試作完成）。

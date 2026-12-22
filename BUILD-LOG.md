# 映造 施工日誌（BUILD-LOG）

- 開工：2026-12-22（用戶 15:26 拍板）
- 施工依據：MERGED-SPEC.md、ARCHITECTURE.md、ARCHITECTURE-PC.md、spikes/SPIKE-REPORT.md
- 原則：逐里程碑實際驗證；文件沒定的細節用最保守常識決定並記錄於此。

## 已定案參數（不再變更）

- 暫名「映造」；bundle id 沿用 `com.clipai.editor`、app target 名沿用 `ClipAI`（內部名），顯示名改「映造」——改 bundle id 等於新 App、舊資料不繼承，屬保守選擇（ARCHITECTURE §8.5-1 的風險註記）。
- iOS 下限 17.0（project.yml deploymentTarget 由 16.0 改 17.0）。
- 模型包託管：GitHub Releases（repo 見下方卡點）；catalog 先以 HF 原始下載連結為 interim 來源並附真實 SHA-256，Release 建好後只換 URL、雜湊不變。
- 首批模板三款：Vlog 卡點／照片回憶／口播字幕（資料檔置於 `shared/templates/`，雙平台共用）。

## 卡點（Blockers）

### B1. 推送已完成 70/71（Contents API 路線）；剩 build.yml 一檔卡連接器權限（2026-12-22 16:22 更新）
- 2026-12-22 15:56 用戶已安裝 Muse GitHub App；連接器驗證結果：帳號 `Zx25819901-luck` 連通（`get_me` 正常），但 `create_repository` 回 403——GitHub App 安裝權杖不能替個人帳號建立新 repo（平台限制，非安裝失敗）。
- 2026-12-22 16:00 用戶已手動建立空白公開 repo **`yingzao`**（https://github.com/Zx25819901-luck/yingzao）。讀取驗證通過（repo 存在、可讀）。
- 2026-12-22 16:02 首次 snapshot push：provider 已把 repo 初始化（Initial commit `ca050e6`，含空白 README.md），但快照本體失敗；16:05 重試，`POST /git/trees` 回 **403 `Resource not accessible by integration`**。
- 同時間實測對照：`create_or_update_file`／`delete_file`（Contents API，走用戶 OAuth 路徑）寫入成功（探針檔已建後刪除，repo 現有 3 個 commit：Initial＋探針增刪）。**判定：Muse GitHub App 的安裝權杖對 `yingzao` 沒有存取權**——用戶安裝 App 時應是選了「Only select repositories」且清單未包含事後才建立的 `yingzao`；push_files 的 Git Data API 走安裝權杖故被拒。
- 2026-12-22 16:12 用戶截圖確認：Meta Muse AI 的 Repository access **本來就選著 All repositories**、Save 鍵為不可按狀態（無變更可存）——用戶端已無可改，排除「安裝未包含 yingzao」的舊判定（前一條的推測作廢）。
- 2026-12-22 16:13 重試 push_files：仍在 `POST /git/trees` 回 403。**改走 Contents API（`create_or_update_file`）逐檔寫入：71 檔中 70 檔全部成功**（逐檔 commit，main head 至 `6bf7f56`；遠端根目錄已回讀驗證）。判定：連接器權杖可用 Contents API 寫一般檔案，但 **Git Data API（git/trees）一律被拒**，與用戶的 repo 存取設定無關。70 檔的 sync-base 已寫入 `~/workspace/clipai-ios.muse-github-snapshot-sync.json`（commit `6bf7f56`），日後增量推送可據此比對。
- **唯一未落地：`.github/workflows/build.yml`**——連 Contents API 寫 workflow 檔也回 403 `Resource not accessible by integration`（GitHub 規定寫入 workflow 檔需額外的 Workflows 權限；截圖所見 App 權限僅 metadata 讀取＋code/issues/PR 讀寫，未含 Workflows）。**連接器路線到此為止，用戶端設定無可改**；解法只剩：(a) 主代理派瀏覽器任務在已登入的 GitHub 網頁上新建該檔（內容即本機 `.github/workflows/build.yml`），或 (b) 用戶手動在網頁貼上建檔。build.yml 未落地前 **GitHub Actions 不會觸發**，CI 補驗順延，不得宣稱已跑。
- 另一限制：連接器工具清單**沒有 create_release／upload_release_asset**，`models-v1` Release 無法經連接器建立/上傳資產，**改記為待瀏覽器任務處理**（本輪未卡主線）。catalog 中「ready 且本機有實檔」的小模型包僅 MODNet onnx（25.9MB，SHA-256 與 catalog 相符：`07c308…`），先留在本地待上傳；LaMa（208MB）與 whisper（484–488MB）非小包，不列入 Release 上傳。
- 本機目錄 `~/workspace/clipai-ios/` 不是 git repo；後續推送走 Contents API 逐檔寫入（push_files 的 Git Data API 路線已實證不可用）。
- 在 CI 通道恢復前 iOS Swift 驗證降級方案不變：本機 Swift 6.1 Linux 工具鏈編譯/測試 Foundation-only 模組，SwiftUI/AVFoundation 碼待 CI 補驗（見里程碑 1.1 驗證欄）。

## 里程碑紀錄

### 1.1 骨架＋專案檔 v1（shared/ 共用核心）— 完成
- 內容：`shared/project-schema.json`（JSON Schema draft 2020-12，未知欄位必須 round-trip 保留）；三款內建模板 `shared/templates/*.cliptemplate.json`（Vlog 卡點／照片回憶／口播字幕）；golden 檔（basic 專案含未知欄位 `x-custom-unknown-field`、vlog 套用輸入與期望輸出）；`shared/model-catalog.json`（MODNet／LaMa／faster-whisper-small／ggml-small 皆為實際計算的 SHA-256；iOS Core ML 包未打包者標 `pending-packaging`，雙平台 store 必須以 modelMissing 拒絕）。
- 驗證：Python 測試 schema-golden／roundtrip-unknown-fields／apply-template-golden 全過；Swift `swift test`（Linux Swift 6.1）6/6 過，含「Swift 套用模板結果 == golden 輸出（總長 5.71s）」——跨平台一致性成立。
- 決定：BGM duckUnderVoice v1 雙平台皆用 ×0.6 簡單音量係數，sidechain 壓縮後補。

### 1.2–1.5 剪輯核心／去靜音／自動剪輯評分／whisper 字幕 — Windows 完成實測；iOS 碼完成待 CI
- Windows sidecar（`windows/sidecar/yingzao/`）：project_store（schema 驗證＋遷移＋跨欄位規則）、editor（concat/xfade/acrossfade、BGM amix、libass 字幕燒入、NVENC 以「真編 1 幀」探測——編碼器清單在本 VM 誤報）、audio_intel（PCM 靜音段＋keeps；scdet 場景切換＋音量峰值評分，臉部訊號誠實不列入）、subtitles（faster-whisper 餵 ffmpeg 解碼 float32 陣列避 PyAV 衝突；每句 OpenCC s2tw 轉繁；SRT 輸出）。
- iOS 對應模組已寫：CoreMedia（AVTimelineEngine 雙軌交替、CrossDissolveCompositor、PhotoSegmentRenderer）、AudioIntelligence（AVAudioAnalyzer＋WhisperCppBridge）。
- 驗證（sidecar 測試 14/14 全過，`run_tests.py`）：去靜音在合成音檔正確找出 2.0s 靜音；highlight 在拼接點偵測到場景切換（score 0.5164）；全管線匯出 5.50s（xfade＋BGM＋燒字幕）；whisper 產出字幕且全數轉繁（ASR 本身有誤聽，屬模型品質、非管線問題，證據留在測試輸出）。
- 卡點 B2：WhisperCppBridge 目前為 placeholder，呼叫即丟 `engineUnavailable`——待 whisper.cpp xcframework vendoring 後接上（碼內已註記）。

### 1.6–1.8 修圖／美顏形變／Ken Burns — 完成實測（Windows）＋iOS 碼
- Windows photo.py：濾鏡鏈（exposure/vibrance/warmth/vignette/contrast/sharpen）＋numpy liquify 形變＋與 editor 共用的 FFmpeg vf 映射；aitools.py：MODNet 去背（mean alpha 0.419）、LaMa 消除（512 切片、輸入嚴格 [0,1]——SPIKE 硬註記已落碼）、ESRGAN 未裝包時正確丟 ModelMissing。
- iOS：FilterEngine（FilterChain＋WarpEngine 位移圖）、VisionKit（Vision 關鍵點＋BeautyWarpFactory）、PhotoModule（render 管線 filter→warp→inpaint→matte→upscale）。
- 驗證：photo-filters-warp（濾鏡 mean|diff| 17.05、形變 0.835、尺寸不變）、modnet-matte、lama-inpaint（遮罩區重繪、未遮罩區不動）、kenburns-template-export（4 照片×1.2s−3 轉場×0.6s＝3.00s、1080×1920）全過。
- 已知待調：WarpEngine 位移方向（y 翻轉/正負號）需真機微調，已註記。

### 1.9 模板系統 v1 — 完成
- 雙平台同一決定性演算法（累加 timelineStart、影片取 min(模板,素材)、照片預設 Ken Burns 1.0→1.1、BGM 0.35/fadeOut 1.0/duck）；Swift 與 Python 輸出與 golden 檔逐欄一致。

### 1.10 模型包管理＋快速超解析 — 完成（管理面）；Core ML 打包待 B1 後
- 雙平台 ModelPackageStore/ModelStore：catalog 載入、SHA-256 校驗安裝、配額 LRU 淘汰、pending 包拒絕。驗證：model-store 測試（安裝＋校驗通過、壞雜湊被拒、pending 丟 ModelMissing）；超解析服務在 x4plus 包未就緒時如實回 modelMissing，內建 x4v3 走 InferenceEngine 通用切片推理。

### AppShell（iOS UI）— 碼完成，待 CI 編譯驗證（B1）
- EngineAssembly 相依組裝＋四分頁 SwiftUI（剪輯：建專案/匯入/去靜音/候選段/字幕/匯出分享；修圖美顏：濾鏡＋美顏滑桿即時預覽/存專案；AI 工具：模型包清單與安裝狀態如實顯示；專案庫：專案/模板/AI 連結中心（3 providers 皆未連結佔位）/實驗區 Lab 開關＋授權聲明閘門/授權頁）。
- project.yml 已重構為 12 target 多模組（iOS 17 下限），App 顯示名「映造」。

### Windows 殼（Tauri 2）— 骨架完成，未編譯驗證
- `windows/app/`：Cargo.toml、main.rs（spawn sidecar、解析 stdout 就緒行取得 port/token、`sidecar_info` command、關窗 kill 子行程）、tauri.conf.json（NSIS、currentUser）、capabilities、四分頁前端（原生 JS，已以 node --check 驗語法；透過 sidecar HTTP 實作建專案/providers/專案庫查詢）。
- sidecar 打包：`yingzao-sidecar.spec`（PyInstaller onefile；排除 `av`、不包 CUDA DLL、不包模型——皆依 SPIKE 硬註記）＋`sidecar_main.py` 入口（就緒行格式與 main.rs 解析端對齊，2026-12-22 本機實跑驗證：/health 帶 token 回應正常）。
- 未驗證原因：本 VM 無 Rust 工具鏈；待用戶 Windows 電腦或 CI 上 `npm run tauri build` 首驗。

### 本期未竟事項（誠實清單）
1. iOS 全量編譯驗證 — 專案碼已全數上 GitHub（B1），只剩 `.github/workflows/build.yml` 未落地（連接器缺 Workflows 權限，待瀏覽器任務或用戶手動建檔），CI 尚未觸發，SwiftUI/AVFoundation 碼未經真編譯。
2. WhisperCppBridge xcframework vendoring（B2）；LaMa 雙輸入 Core ML 包未打包，iOS InpaintService 現丟 engineUnavailable。
3. Traditionalizer 以 CFStringTransform 實作，待真機與 OpenCC 對照。
4. AI 連結中心僅介面＋provider 抽象（依定案本期不接真 API）；換臉/LivePortrait 僅 Lab 閘門（模型未打包、相似度實測屬租機待命範疇，未經用戶放行不租）。
5. Tauri 殼未編譯；PyInstaller 打包未實跑（需 Windows 環境）。


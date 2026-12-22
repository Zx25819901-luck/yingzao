# 租機實測待命計畫（InSwapper＋LivePortrait）

- 狀態：**待命**（用戶 2026-12-22 15:01 指示：先敲板再開工，租機等待就位）
- 已產生費用：**US$0**。未租任何 Pod、未用 Kaggle 額度。第 3/4 項（圖生影、FLUX+LoRA）已依 14:58 補充原則取消，取消前同樣 $0。
- 範圍（最終版）：只測最終能在用戶設備（iPhone／Windows PC）日常使用的兩項：
  1. **InSwapper 換臉**——驗相似度品質上限（最終形態：本機 ONNX/Core ML）
  2. **LivePortrait 照片動畫**——驗品質/速度，判定值不值得做本機轉換（最終形態：本機轉換版）
- 過關後不只交報告：趁同批租期把部署產出物做完帶回（見 §4）。

## 1. 通道現況（開跑前必須先解）

- 本子代理在 VM 上**沒有** RunPod/Kaggle 的 API 憑證：無 kaggle.json、無 RunPod API key、HF token 未留存；Secure Vault 只能由瀏覽器任務使用，本代理無法操作即時瀏覽器。
- RunPod 餘額：最後已知 **US$6.62**（2026-12-21 訓練結案時），實際餘額須由瀏覽器任務登入確認，或由用戶透過 Secure Vault 提供 RunPod API key 後以 API 查詢。
- Kaggle：帳號 zx25819906（T4×2、每週 30h，已知 2026-12-21 用掉約 6.5h）；API 路線需要 kaggle.json（瀏覽器登入 Kaggle 產生後交付），或直接用瀏覽器任務在 Kaggle 網頁端跑。
- **建議開跑方式**：主代理派瀏覽器任務處理「查餘額＋開 Pod＋傳入本計畫的腳本」，或用戶給 API key 後本代理全程 API 操作。

## 2. 準備完成度

| 項目 | 狀態 |
|---|---|
| 換臉測試環境 | ✅ venv-face 已建（`venv-face/`，insightface 2.2＋onnxruntime 1.32＋opencv，import 驗證通過） |
| 換臉實測腳本 | ✅ `inswapper/run_swap_test.py`（雙向換臉＋ArcFace 餘弦相似度＋同人校準組＋三格對照圖輸出） |
| LivePortrait 環境 | ✅ venv-lp 已建（2026-12-22 15:05，torch 2.16.0+cpu＋torchvision＋onnx/onnxruntime，import 驗證通過；租機時改裝 CUDA 版即可，腳本不變） |
| LivePortrait 程式 | ✅ 官方 repo 已在 `~/workspace/open-source-study/liveportrait/`（含範例 driving d0.mp4 等） |
| 模型下載 | ⏳ LivePortrait 權重下載已完成（2026-12-22 15:04，curl 正常結束）：M 107,097,444 B／W 176,797,426 B／G 216,417,491 B／F 3,387,959 B／stitching 2,393,098 B，開跑前仍須以 HF 檔案清單核對大小；inswapper_128.onnx 下載完成（2026-12-22 15:06，554,253,681 B，與官方 fp32 檔大小吻合）；landmark.onnx 路徑待修正（見 §3） |
| 素材 | ✅ 已選定（見 §5） |

## 3. 模型來源清單（皆公開免費下載）

| 模型 | 來源 URL | 預期大小 | 本地路徑 |
|---|---|---|---|
| inswapper_128.onnx | https://huggingface.co/ezioruan/inswapper_128.onnx/resolve/main/inswapper_128.onnx（InsightFace 官方權重的社群鏡像；權重授權：非商用/個人測試） | ≈554MB | `models/inswapper_128.onnx` |
| buffalo_l（偵測＋ArcFace w600k_r50） | insightface 套件首次運行自動自 GitHub 下載（deepinsight/insightface releases） | ≈330MB | `~/.insightface/models/buffalo_l/` |
| LivePortrait base×4＋stitching | https://huggingface.co/KlingTeam/LivePortrait/resolve/main/liveportrait/base_models/*.pth、retargeting_models/stitching_retargeting_module.pth | F≈3.4MB？（以 HF 檔案清單為準）／M≈106MB／W≈182MB／G≈446MB／stitching≈2.4MB（部分數字待下載完核對） | `~/workspace/open-source-study/liveportrait/pretrained_weights/liveportrait/...` |
| landmark.onnx | ⚠️ 根路徑 `/landmark.onnx` 回 404（已驗證）；開跑前先查 HF repo 檔案清單確認正確路徑（疑在 `liveportrait/` 子目錄下） | ≈110MB | `pretrained_weights/landmark.onnx` |

## 4. 開跑執行清單（一鍵順序）

### A. InSwapper（租機 GPU 或本機 CPU 皆可跑；相似度與硬體無關，只有速度差）
1. 驗模型大小 → 執行 `venv-face/bin/python inswapper/run_swap_test.py`
2. 產出：`inswapper/swap_lizhuen_into_yili.jpg`、`swap_yili_into_lizhuen.jpg`、兩張 `*_compare_src-tgt-result.jpg`、`similarity_report.json`
3. 判定門檻（建議）：result↔source 餘弦 ≥ 同人校準組下限（兩位姐妹各自的跨照片同人值）→ 過關
4. **過關後續做**（趁租期）：模型包整理 → `models/`（inswapper_128.onnx＋buffalo_l 的 det_10g/w600k_r50 抽出）；Core ML 轉換嘗試（coremltools，ONNX→MLModel，記錄成功或失敗原因）；產出存本目錄

### B. LivePortrait
1. 補齊權重並驗大小 → 官方 `inference.py`：source＝珠恩/一粒定版照、driving＝範例 d0.mp4（先截短 2–3 秒計時，再跑完整版）
2. 記錄：每幀耗時、總耗時、VRAM（租機時）、輸出短片品質（臉部落點、嘴型、邊緣抖動）
3. **過關後續做**：權重整理成部署包；嘗試 torch.onnx.export 五個模組（F/M/W/G/stitching），逐個記錄成功/失敗；產出存 `liveportrait/`

### C. 租機批次紀律（若走 RunPod）
- 規格：Secure Cloud RTX 4090（上次實證可用，US$0.90/h）；開機先驗 `torch.cuda.is_available()` 與 /dev/nvidia-uvm，不過立刻換機不燒錢
- A、B 兩項排同一台連續跑完，預估總租期 ≤1.5h（≈US$1.35，在餘額內）
- 結束立刻 Terminate 並回報：實際花費、Pod 已關閉確認、產出清單

## 5. 素材清單

- 珠恩來源臉：`~/workspace/sisters/benchmark-gallery/lizhuen-self-standard.webp`（第一基準）
- 珠恩目標/校準：`lizhuen-cafe.webp`、`lizhuen-bookstore.webp`（同資料夾）
- 一粒來源臉：`~/workspace/threads-yili/cafe-starbucks-benchmark.webp`
- 一粒目標/校準：`~/workspace/sisters/benchmark-gallery/yili-bookstore.webp`、`yili-cafe.webp`
- LivePortrait driving：repo 內建 `assets/examples/driving/d0.mp4`（先行），之後可用姐妹現有短片

## 6. 對規格書的預期修正（待實測後定案）

- InSwapper（規格書 #11「勉強」）：若相似度過門檻 → 維持勉強但註明「品質上限實測可用、本機部署包已備」；不過 → 降為不建議投入
- LivePortrait（規格書 #13「勉強」）：依速度/品質實測決定維持勉強或下修
- #15–17（影片生成/動作移植/生成式動作修改）：維持「不切實際（本機）」，不租機測（用戶 14:58 原則）

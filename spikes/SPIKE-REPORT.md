# 可行度實踐（Spike）報告

- 日期：2026-12-22
- 任務來源：用戶指示——可行度不只紙上判定，要真的動手驗證關鍵技術點。
- 執行環境：本機 VM（Linux、4 vCPU 共享額度約 1.5 核、7GB RAM、**無 GPU**）。所有耗時皆為 **CPU 值**；用戶的 Windows 機（GTX 1650 4GB）與 iPhone（A17 Pro/ANE）跑同一批模型都會明顯更快，本文數字只驗「正確性與量級」，不作效能承諾。
- 共用素材：`spikes/assets/`（portrait.jpg＝圖庫李珠恩書店照 1408×1760；beach.jpg＝海邊照 A 版 1728×2304；modnet.onnx、lama_fp32.onnx 權重）。
- Python 環境：`~/workspace/venv-cut`（onnxruntime 1.32.0、numpy、pillow、pymatting；本輪加裝 faster-whisper）。

---

## Spike 1：MODNet 去背 —— ✅ 通

| 項目 | 內容 |
|---|---|
| 方案 | MODNet 官方權重之 ONNX 轉換版（Hugging Face `Xenova/modnet` 的 `onnx/model.onnx`，25.9MB） |
| 授權 | MODNet 上游 Apache-2.0（code/models/demos），與 MERGED-SPEC 查證一致 |
| 輸入 | `assets/portrait.jpg`（1408×1760 人像），縮至 512×512 推論，matte 放大回原尺寸合成 |
| 輸出 | `modnet/matte.png`、`modnet/composite-gray.jpg`、`modnet/composite-white.jpg`；腳本 `modnet/run_modnet.py` |
| 耗時 | 512×512 單張推論 **約 1.0–1.2 秒**（CPU，3 次實測 1.20/0.98/1.10s；首次含載入 1.41s） |
| 品質判定 | **好**。人物輪廓乾淨、長髮邊緣保留自然、手中書本正確保留為前景；灰底合成下僅髮梢有極輕微光暈，屬可上線品質。與 iOS 端查證數據（Core ML 版 iPhone 實測 5.9ms/張）對照，手機端即時預覽無虞 |
| 踩到的坑 | 模型輸入為動態尺寸（batch/height/width 皆動態），但照官方慣例固定 512×512 輸入品質最穩；前處理正規化須用 (x−0.5)/0.5，給錯會整張 matte 偏移 |

## Spike 2：LaMa 局部消除 —— ✅ 通（附一個必記的坑）

| 項目 | 內容 |
|---|---|
| 方案 | LaMa fp32 ONNX（Hugging Face `Carve/LaMa-ONNX` 的 `lama_fp32.onnx`，208MB），固定輸入 image 512×512＋mask 512×512 |
| 授權 | LaMa 上游 Apache-2.0（code 與 weights） |
| 輸入 | `assets/beach.jpg` 裁出草帽所在區塊（原圖座標 900,1500–1728,2304）縮至 512×512，mask 覆蓋草帽（原圖約 x950–1728、y2030–2304） |
| 輸出 | `lama/crop-before.jpg`、`lama/crop-after.jpg`、`lama/result-full.jpg`（結果貼回全圖）、`lama/mask-512.png`；腳本 `lama/run_lama.py` |
| 耗時 | 512×512 單次推論 **17.6–25.0 秒**（CPU 兩次實測）。fp32＋208MB 在 CPU 上就是這個量級；用戶 GPU（ONNX Runtime CUDA）預期秒級，iOS 用量化 Core ML 版（39.9MB）亦為秒級——架構文件原註「512–800px 工作解析度」成立 |
| 品質判定 | **好**。草帽完整消失，補出毛巾與沙灘紋理、走向連續、無明顯接縫；mask 邊緣誤含的一小塊手部被一併溶進毛巾（mask 畫太大的預期副作用，非模型問題） |
| 踩到的坑（重要） | **輸入數值範圍必須是 [0,1]**：第一次誤餵 [0,255]，輸出整片飽和成近全白（`crop-after` 首版即此失敗證據，已被修正版覆蓋，失敗長相記錄於此）；改餵 [0,1] 後一次成功。另：此 ONNX 為固定 512×512 輸入，大圖必須走「裁區塊→推論→貼回」的 tiling 流程（已實作驗證），與 iOS 架構 §2.6 的 TilingPolicy 設計吻合 |

## Spike 3：Whisper 自動字幕（中文） —— ✅ 通（附兩個產品層發現）

| 項目 | 內容 |
|---|---|
| 方案 | faster-whisper（CTranslate2 後端）＋ OpenAI Whisper **small** 模型（int8 量化，CPU）；程式授權 MIT 系（faster-whisper MIT、CTranslate2 MIT、Whisper 模型 MIT） |
| 輸入 | Fish TTS 李珠恩中文語音兩段：`greeting.mp3`（11.4s）、`profile-demo-bilingual2.mp3`（10.4s），轉 16kHz 單聲道 WAV 餵入 |
| 輸出 | `whisper/greeting.srt`、`whisper/profile-demo-bilingual2.srt`；腳本 `whisper/run_whisper.py` |
| 耗時 | 本 VM CPU：11.4s 音訊轉錄 28.3s（RTF 2.48）、10.4s 音訊 20.3s（RTF 1.95）——**慢於即時**。此為無 GPU＋共享 CPU 的最差情境；iPhone 走 whisper.cpp＋ANE、Windows 走 faster-whisper CUDA（GTX 1650）皆應快於即時，惟速度須在目標裝置另測，本 spike 只驗正確性 |
| 品質判定 | **可用**。語系偵測 zh 信心 0.99–1.00；內容大致正確（「宝贝，我是朱恩…以后在这个聊天里，我都用语音跟你说话」皆對）。兩
...[truncated 3072 chars]
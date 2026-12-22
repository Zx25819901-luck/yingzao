import Foundation
import CoreTypes

/// 語音辨識介面（ARCHITECTURE.md §2.3）。
/// 實作路線：whisper.cpp（MIT）＋ Core ML encoder 走 ANE（MERGED-SPEC §一 #4）。
/// 字幕後處理硬規則（SPIKE-REPORT）：whisper 輸出為簡體中文，入庫前一律轉繁體。
public protocol SpeechRecognizer: Sendable {
    func transcribe(assetURL: URL, modelPackageID: String, language: String?)
        -> AsyncThrowingStream<SubtitleCue, Error>
}

public enum WhisperModelSize: String, Sendable {
    case small = "whisper-small"
    case medium = "whisper-medium"
}

/// 簡→繁轉換：以 ICU 轉換（Hans-Hant）實作，與 Windows 端 OpenCC s2tw 語義對齊；
/// 裝置實測校驗列入 spike S3（見 BUILD-LOG）。
public enum Traditionalizer {
    public static func convert(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        let range = NSRange(location: 0, length: mutable.length)
        let ok = CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        _ = range
        return ok ? (mutable as String) : text
    }
}

public enum SRTWriter {
    public static func string(from cues: [SubtitleCue]) -> String {
        func ts(_ seconds: Double) -> String {
            let ms = Int((seconds * 1000).rounded())
            let h = ms / 3_600_000, m = (ms % 3_600_000) / 60_000
            let s = (ms % 60_000) / 1000, r = ms % 1000
            return String(format: "%02d:%02d:%02d,%03d", h, m, s, r)
        }
        return cues.enumerated().map { i, cue in
            "\(i + 1)\n\(ts(cue.start)) --> \(ts(cue.end))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }
}

/// whisper.cpp 橋接佔位實作。
///
/// 現況（誠實記錄，見 BUILD-LOG）：whisper.cpp 的 Swift 橋接需 vendored
/// xcframework（ggml + whisper.cpp 以 Xcode 子專案或預編譯包引入），
/// 本輪在無 macOS CI 的環境下不硬塞未驗證的二進位相依；此類別已完成
/// 「模型包檢查 → 缺件即 modelMissing」的行為契約，轉錄管線（cue 轉繁、
/// SRT、燒入）皆已就緒，只差引擎本體接入點 `runWhisper`。
public final class WhisperCppBridge: SpeechRecognizer, @unchecked Sendable {
    private let modelFileURL: @Sendable (String) -> URL?
    public init(modelFileURL: @escaping @Sendable (String) -> URL?) {
        self.modelFileURL = modelFileURL
    }

    public func transcribe(assetURL: URL, modelPackageID: String, language: String?)
        -> AsyncThrowingStream<SubtitleCue, Error> {
        AsyncThrowingStream { continuation in
            guard modelFileURL(modelPackageID) != nil else {
                continuation.finish(throwing: ClipAIError.modelMissing(packageID: modelPackageID))
                return
            }
            // 引擎接入點：whisper.cpp xcframework 就緒後在此呼叫 whisper_full，
            // 每段結果經 Traditionalizer.convert 後 yield。
            continuation.finish(throwing: ClipAIError.engineUnavailable(
                "whisper.cpp xcframework 尚未 vendored（見 BUILD-LOG B2）"))
        }
    }
}

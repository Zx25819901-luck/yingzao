import Foundation

/// 全域錯誤型別（ARCHITECTURE.md §1）。UI 層依此顯示人話訊息；
/// code 字串與 Windows sidecar 的 errors.py 對齊。
public enum ClipAIError: Error, Sendable {
    case assetUnreadable(String)
    case exportFailed(String)
    case modelMissing(packageID: String)
    case modelChecksumMismatch(packageID: String)
    case outOfMemoryBudget
    case cancelled
    case licenseGateClosed
    case schemaInvalid(String)
    case templateSlotUnassigned(String)
    case engineUnavailable(String)

    public var code: String {
        switch self {
        case .assetUnreadable: return "assetUnreadable"
        case .exportFailed: return "exportFailed"
        case .modelMissing: return "modelMissing"
        case .modelChecksumMismatch: return "modelChecksumMismatch"
        case .outOfMemoryBudget: return "outOfMemoryBudget"
        case .cancelled: return "cancelled"
        case .licenseGateClosed: return "licenseGateClosed"
        case .schemaInvalid: return "schemaValidation"
        case .templateSlotUnassigned: return "templateSlotUnassigned"
        case .engineUnavailable: return "engineUnavailable"
        }
    }

    public var userMessage: String {
        switch self {
        case .assetUnreadable(let what): return "無法讀取素材：\(what)"
        case .exportFailed(let why): return "匯出失敗：\(why)"
        case .modelMissing(let id): return "此功能需要的模型包（\(id)）尚未安裝。"
        case .modelChecksumMismatch(let id): return "模型包（\(id)）校驗失敗，請重新下載。"
        case .outOfMemoryBudget: return "記憶體不足，請降低處理解析度後再試。"
        case .cancelled: return "已取消。"
        case .licenseGateClosed: return "此實驗功能尚未開啟。"
        case .schemaInvalid(let why): return "專案檔格式錯誤：\(why)"
        case .templateSlotUnassigned(let slot): return "模板空位 \(slot) 尚未填入素材。"
        case .engineUnavailable(let what): return "引擎尚未整合：\(what)"
        }
    }
}

import Foundation

/// 外接生成 provider 抽象（ARCHITECTURE.md §4.4）——「AI 連結中心」的介面層。
///
/// 本期範圍（用戶 2026-12-22 定案）：只做介面與 provider 抽象，不接真 API、
/// 不發任何網路生成請求。各 provider 以金鑰設定狀態呈現於連結中心 UI；
/// Muse 派工為 dispatch 型（經助理派工，非 API 金鑰）。
public enum GenerationCapability: String, Sendable, CaseIterable {
    case videoGeneration
    case motionTransfer
    case generativeEdit
}

public struct GenerationJob: Sendable {
    public var capability: GenerationCapability
    public var inputs: [String]
    public var params: [String: String]
    public init(capability: GenerationCapability, inputs: [String] = [], params: [String: String] = [:]) {
        self.capability = capability
        self.inputs = inputs
        self.params = params
    }
}

public enum GenerationEvent: Sendable {
    case progress(Double)
    case finished([String])
}

public protocol GenerationProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    /// apiKey = 使用者自備金鑰直連；dispatch = 經 Muse 派工。
    var kind: ProviderKind { get }
    func capabilities() -> [GenerationCapability]
    func submit(_ job: GenerationJob) -> AsyncThrowingStream<GenerationEvent, Error>
}

public enum ProviderKind: String, Sendable {
    case apiKey
    case dispatch
}

/// 連結中心註冊表：本期三家皆為未設定狀態的註冊項。
public struct ProviderRegistry: Sendable {
    public struct Entry: Sendable, Identifiable {
        public var id: String { providerID }
        public var providerID: String
        public var displayName: String
        public var kind: ProviderKind
        public var capabilities: [GenerationCapability]
        public var isConfigured: Bool = false
    }

    public private(set) var entries: [Entry]

    public init() {
        entries = [
            Entry(providerID: "openai", displayName: "OpenAI (GPT)", kind: .apiKey,
                  capabilities: [.videoGeneration, .generativeEdit]),
            Entry(providerID: "google-gemini", displayName: "Google Gemini", kind: .apiKey,
                  capabilities: [.videoGeneration, .motionTransfer, .generativeEdit]),
            Entry(providerID: "claude-dispatch", displayName: "Muse 派工", kind: .dispatch,
                  capabilities: [.videoGeneration, .motionTransfer, .generativeEdit]),
        ]
    }

    public mutating func markConfigured(_ providerID: String) {
        if let i = entries.firstIndex(where: { $0.providerID == providerID }) {
            entries[i].isConfigured = true
        }
    }
}

/// 金鑰保管：只存 Keychain，不落檔案、不進專案檔（本期僅介面，實際呼叫未實作）。
public enum ProviderKeyStore {
    public static func saveKey(_ key: String, for providerID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.yingzao.providers",
            kSecAttrAccount as String: providerID,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public static func hasKey(for providerID: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.yingzao.providers",
            kSecAttrAccount as String: providerID,
            kSecReturnData as String: false,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

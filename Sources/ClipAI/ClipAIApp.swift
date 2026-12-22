import SwiftUI

/// 映造 YingZao（暫名）— target 名稱沿用 ClipAI（bundle id 不變，見 BUILD-LOG）。
@main
struct YingZaoApp: App {
    @StateObject private var assembly = EngineAssembly()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(assembly)
        }
    }
}

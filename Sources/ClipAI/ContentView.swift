import SwiftUI

/// AppShell 四大入口（ARCHITECTURE.md §2.1）：剪輯／修圖美顏／AI 工具／專案庫。
struct RootView: View {
    var body: some View {
        TabView {
            EditorView()
                .tabItem { Label("剪輯", systemImage: "scissors") }
            PhotoView()
                .tabItem { Label("修圖美顏", systemImage: "wand.and.stars") }
            AIToolsView()
                .tabItem { Label("AI 工具", systemImage: "cpu") }
            LibraryView()
                .tabItem { Label("專案庫", systemImage: "folder") }
        }
    }
}

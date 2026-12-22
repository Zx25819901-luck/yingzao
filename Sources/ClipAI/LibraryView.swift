import SwiftUI
import CoreTypes
import ProjectStore
import ModelRuntime
import LabModule

/// 專案庫分頁：專案列表、內建模板、AI 連結中心、實驗區、開源授權。
struct LibraryView: View {
    @EnvironmentObject private var assembly: EngineAssembly
    @State private var projects: [ProjectSummary] = []
    @State private var templates: [ProjectFile] = []
    @State private var status = ""
    @State private var showLicenseGate = false

    var body: some View {
        NavigationStack {
            List {
                Section("我的專案") {
                    if projects.isEmpty {
                        Text("尚無專案").foregroundStyle(.secondary)
                    }
                    ForEach(projects, id: \.id) { summary in
                        VStack(alignment: .leading) {
                            Text(summary.title)
                            Text("更新 \(summary.updatedAt) · \(String(format: "%.0f", summary.duration)) 秒")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("內建模板") {
                    ForEach(templates, id: \.id) { template in
                        HStack {
                            Text(template.templateMeta?.title ?? template.title)
                            Spacer()
                            Text("\(template.slots?.count ?? 0) 個空位")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("套用模板：在剪輯分頁建立專案後加入素材，模板格式與 Windows 版共用同一份（shared/templates）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("AI 連結中心") {
                    ForEach(assembly.providerRegistry.entries) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.displayName)
                                Text(entry.kind == .apiKey ? "自備 API 金鑰" : "經 Muse 派工")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(entry.isConfigured ? "已連結" : "未連結")
                                .font(.caption)
                                .foregroundStyle(entry.isConfigured ? .green : .secondary)
                        }
                    }
                    Text("生成式功能（影片生成/動作移植）需外接算力；本期先備好連結介面，尚未接通任何一家。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("實驗區") {
                    Toggle("換臉（實驗）", isOn: $assembly.labFlags.faceSwapEnabled)
                    Toggle("照片動畫 LivePortrait（實驗）", isOn: $assembly.labFlags.livePortraitEnabled)
                    Text("實驗功能預設關閉。換臉模型權重為非商用/個人測試授權：不上架、不散布、不商用。")
                        .font(.caption).foregroundStyle(.secondary)
                    if assembly.labFlags.faceSwapEnabled && !assembly.labFlags.licenseAcknowledged {
                        Button("閱讀並同意授權聲明") { showLicenseGate = true }
                    }
                }
                Section("關於") {
                    NavigationLink("開源授權") { LicenseView() }
                    Text("映造 YingZao — 本機運算，不使用雲端 AI 算力。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !status.isEmpty {
                    Section { Text(status).font(.callout) }
                }
            }
            .navigationTitle("專案庫")
            .task { reload() }
            .alert("換臉功能授權聲明", isPresented: $showLicenseGate) {
                Button("我了解，僅個人測試使用") {
                    assembly.labFlags.licenseAcknowledged = true
                }
                Button("取消", role: .cancel) {
                    assembly.labFlags.faceSwapEnabled = false
                }
            } message: {
                Text("InSwapper 模型權重由 InsightFace 以「非商用研究/個人測試」授權釋出。本功能僅供你在自己的裝置上個人測試，不得上架、散布或商用。")
            }
        }
    }

    private func reload() {
        projects = (try? assembly.store.listProjects()) ?? []
        templates = (try? BuiltinTemplates.loadAll()) ?? []
    }
}

struct LicenseView: View {
    var body: some View {
        List {
            Section("開源組件授權") {
                Text("whisper.cpp — MIT")
                Text("ONNX Runtime — MIT")
                Text("Real-ESRGAN — BSD-3-Clause")
                Text("MODNet — Apache-2.0")
                Text("U²-Net — Apache-2.0")
                Text("LaMa — Apache-2.0")
                Text("MediaPipe — Apache-2.0")
                Text("LivePortrait — MIT（其內附 InsightFace 偵測模型不使用，偵測一律走 Vision）")
            }
            Section("特別聲明") {
                Text("InSwapper 權重（InsightFace）：非商用研究/個人測試授權，僅於實驗區、預設關閉。")
                    .font(.callout)
            }
        }
        .navigationTitle("開源授權")
    }
}

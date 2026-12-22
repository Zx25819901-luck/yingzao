import SwiftUI
import PhotosUI
import CoreImage
import CoreTypes
import ModelRuntime
import AIFeatures

/// AI 工具分頁：模型包管理（catalog/下載/校驗狀態）＋超解析/去背入口。
/// 模型包未就緒的功能如實顯示未安裝，不假裝可用（ARCHITECTURE.md §4）。
struct AIToolsView: View {
    @EnvironmentObject private var assembly: EngineAssembly
    @State private var installProgress: [String: Double] = [:]
    @State private var status = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var resultImage: UIImage?
    private let ciContext = CIContext()

    var body: some View {
        NavigationStack {
            List {
                Section("模型包") {
                    ForEach(assembly.packageStore.catalog.packages, id: \.packageID) { pkg in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(pkg.packageID).font(.headline)
                                Spacer()
                                stateLabel(for: pkg)
                            }
                            Text("授權：\(pkg.license) · \(pkg.delivery == "builtin" ? "內建" : "首次使用下載")")
                                .font(.caption).foregroundStyle(.secondary)
                            if let p = installProgress[pkg.packageID], p < 1 {
                                ProgressView(value: p)
                            }
                        }
                    }
                }
                Section("超解析（Real-ESRGAN）") {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("選照片做 4x 超解析", systemImage: "photo")
                    }
                    .onChange(of: pickerItem) { _, item in
                        guard let item else { return }
                        Task { await runUpscale(item) }
                    }
                    if let resultImage {
                        Image(uiImage: resultImage)
                            .resizable().scaledToFit().frame(maxHeight: 300)
                    }
                }
                if !status.isEmpty {
                    Section { Text(status).font(.callout) }
                }
            }
            .navigationTitle("AI 工具")
        }
    }

    @ViewBuilder
    private func stateLabel(for pkg: ModelPackage) -> some View {
        let art = pkg.artifact(forPlatform: "ios")
        if assembly.packageStore.isInstalled(pkg.packageID) {
            Text("已安裝").font(.caption).foregroundStyle(.green)
        } else if art?.isInstallable == true {
            Button("下載") { install(pkg.packageID) }
                .font(.caption)
        } else {
            Text("尚未打包").font(.caption).foregroundStyle(.orange)
        }
    }

    private func install(_ packageID: String) {
        Task {
            do {
                for try await p in assembly.packageStore.install(packageID) {
                    installProgress[packageID] = p
                }
                installProgress[packageID] = 1
                status = "\(packageID) 安裝完成並通過校驗。"
            } catch let e as ClipAIError {
                status = e.userMessage
            } catch {
                status = "安裝失敗：\(error.localizedDescription)"
            }
        }
    }

    private func runUpscale(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = CIImage(data: data) else {
                status = "無法載入照片。"
                return
            }
            let service = UpscaleService(engine: assembly.inference)
            let out = try await service.upscale(image: image, variant: .fastX4v3,
                                                progress: { _ in })
            if let cg = ciContext.createCGImage(out, from: out.extent) {
                resultImage = UIImage(cgImage: cg)
            }
            status = "超解析完成。"
        } catch let e as ClipAIError {
            status = e.userMessage
        } catch {
            status = "超解析失敗：\(error.localizedDescription)"
        }
    }
}

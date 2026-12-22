import SwiftUI
import PhotosUI
import CoreImage
import CoreTypes
import ProjectStore
import FilterEngine
import PhotoModule

/// 修圖美顏分頁：選圖 → 濾鏡參數滑桿 → 美顏（瘦臉/下顎線/大眼）→ 即時預覽 → 儲存。
struct PhotoView: View {
    @EnvironmentObject private var assembly: EngineAssembly
    @State private var pickerItem: PhotosPickerItem?
    @State private var original: CIImage?
    @State private var preview: UIImage?
    @State private var exposure = 0.0
    @State private var vibrance = 0.0
    @State private var warmth = 0.0
    @State private var slim = 0.0
    @State private var jaw = 0.0
    @State private var eyes = 0.0
    @State private var status = "選一張照片開始修圖。"
    private let ciContext = CIContext()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let preview {
                        Image(uiImage: preview)
                            .resizable().scaledToFit()
                            .frame(maxHeight: 380)
                            .frame(maxWidth: .infinity)
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(.quaternary)
                            .frame(height: 240)
                            .overlay { Text("尚未選圖").foregroundStyle(.secondary) }
                    }
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("從相簿選照片", systemImage: "photo")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .onChange(of: pickerItem) { _, item in
                        guard let item else { return }
                        Task { await loadPhoto(item) }
                    }

                    GroupBox("修圖") {
                        VStack {
                            slider("曝光", $exposure, -1...1)
                            slider("鮮豔", $vibrance, -1...1)
                            slider("暖色", $warmth, -1...1)
                        }
                    }
                    GroupBox("美顏") {
                        VStack {
                            slider("瘦臉", $slim, 0...1)
                            slider("下顎線", $jaw, 0...1)
                            slider("大眼", $eyes, 0...1)
                        }
                    }
                    Button("套用並儲存到專案") { saveToProject() }
                        .buttonStyle(.bordered)
                        .disabled(original == nil)
                    Text(status).font(.callout)
                }
                .padding(16)
            }
            .navigationTitle("修圖美顏")
        }
        .onChange(of: exposure) { _, _ in refreshPreview() }
        .onChange(of: vibrance) { _, _ in refreshPreview() }
        .onChange(of: warmth) { _, _ in refreshPreview() }
    }

    private func slider(_ title: String, _ value: Binding<Double>,
                        _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 56, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.2f", value.wrappedValue))
                .font(.caption).frame(width: 40)
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = CIImage(data: data) else {
                status = "無法載入照片。"
                return
            }
            original = image
            refreshPreview()
            status = "照片已載入，調整參數即時預覽。"
        } catch {
            status = "載入失敗：\(error.localizedDescription)"
        }
    }

    private func currentChain() -> [FilterStep] {
        var chain: [FilterStep] = []
        if exposure != 0 { chain.append(FilterStep(kind: "exposure", params: ["ev": exposure])) }
        if vibrance != 0 { chain.append(FilterStep(kind: "vibrance", params: ["amount": vibrance])) }
        if warmth != 0 { chain.append(FilterStep(kind: "warmth", params: ["amount": warmth])) }
        return chain
    }

    private func refreshPreview() {
        guard let original else { return }
        let filtered = FilterChain.apply(currentChain(), to: original)
        if let cg = ciContext.createCGImage(filtered, from: filtered.extent) {
            preview = UIImage(cgImage: cg)
        }
    }

    private func saveToProject() {
        guard let original else { return }
        Task {
            do {
                var project = try assembly.store.createProject(name: "修圖專案", aspect: "9:16")
                project.photoSteps = [PhotoStep(type: "filter", chain: currentChain())]
                try assembly.store.saveProject(project)
                if let cg = ciContext.createCGImage(original, from: original.extent),
                   slim + jaw + eyes > 0 {
                    project = try await assembly.photo.applyBeautyAsync(
                        project: project, cgImage: cg,
                        slimFace: slim, jawline: jaw, enlargeEyes: eyes)
                }
                let rendered = try await assembly.photo.render(
                    project: project, sourceImage: original, progress: { _ in })
                let out = FileManager.default.temporaryDirectory
                    .appendingPathComponent("yingzao-photo-\(Int(Date().timeIntervalSince1970)).jpg")
                try assembly.photo.writeJPEG(rendered, to: out)
                status = "已儲存：\(out.lastPathComponent)（參數同步存入專案，可重現）"
            } catch let e as ClipAIError {
                status = e.userMessage
            } catch {
                status = "儲存失敗：\(error.localizedDescription)"
            }
        }
    }
}

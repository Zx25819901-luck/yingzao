import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreTypes
import ProjectStore
import CoreMedia
import AudioIntelligence

/// 剪輯分頁：專案選擇、匯入片段、去靜音、字幕、模板、匯出。
struct EditorView: View {
    @EnvironmentObject private var assembly: EngineAssembly
    @State private var project: ProjectFile?
    @State private var pickerItem: PhotosPickerItem?
    @State private var status = "先建立或選擇一個專案。"
    @State private var busy = false
    @State private var exportURL: URL?
    @State private var candidates: [ScoredSegment] = []

    var body: some View {
        NavigationStack {
            List {
                Section("專案") {
                    if let project {
                        Text(project.title).font(.headline)
                        Text("片段 \(project.clips.count) 段 · 總長 \(String(format: "%.1f", project.duration)) 秒")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("尚未選擇專案").foregroundStyle(.secondary)
                    }
                    Button("建立新專案") { createProject() }
                }
                if let project {
                    Section("加入素材") {
                        PhotosPicker(selection: $pickerItem, matching: .videos) {
                            Label("從相簿選影片", systemImage: "film")
                        }
                        .onChange(of: pickerItem) { _, item in
                            guard let item else { return }
                            Task { await importVideo(item) }
                        }
                    }
                    Section("片段") {
                        ForEach(Array(project.clips.enumerated()), id: \.offset) { _, clip in
                            HStack {
                                Text(clip.clipID).font(.caption).lineLimit(1)
                                Spacer()
                                Text("\(String(format: "%.1f", clip.duration ?? 0)) 秒")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("智慧剪輯") {
                        Button("去靜音（第一段素材）") { runSilenceRemoval() }
                        Button("自動剪輯候選段") { runHighlights() }
                        ForEach(Array(candidates.prefix(5).enumerated()), id: \.offset) { _, seg in
                            Text("候選 \(String(format: "%.0f", seg.start))s 起 · 分數 \(String(format: "%.2f", seg.score))")
                                .font(.caption)
                        }
                        Button("產生字幕（whisper）") { runTranscribe() }
                        if let subs = project.subtitles, !subs.cues.isEmpty {
                            Text("字幕 \(subs.cues.count) 句").font(.caption)
                        }
                    }
                    Section("匯出") {
                        Button(busy ? "處理中…" : "匯出 MP4（直式 9:16）") { runExport() }
                            .disabled(busy)
                        if let exportURL {
                            ShareLink(item: exportURL) {
                                Label("分享／儲存成品", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
                Section {
                    Text(status).font(.callout)
                }
            }
            .navigationTitle("剪輯")
        }
    }

    // MARK: actions

    private func createProject() {
        do {
            project = try assembly.store.createProject(name: "未命名專案", aspect: "9:16")
            status = "專案已建立，從相簿加入影片吧。"
        } catch {
            status = "建立失敗：\(error.localizedDescription)"
        }
    }

    private func importVideo(_ item: PhotosPickerItem) async {
        guard var current = project else { return }
        do {
            guard let movie = try await item.loadTransferable(type: EditorMovieFile.self) else {
                status = "無法載入所選影片。"
                return
            }
            current = try await assembly.editor.importAsset(
                project: current, fileURL: movie.url, type: "video")
            if let asset = current.assets.last {
                current = try assembly.editor.appendClip(project: current, assetID: asset.assetID)
            }
            project = current
            status = "已加入片段。"
        } catch {
            status = "匯入失敗：\(error.localizedDescription)"
        }
    }

    private func firstVideoAssetID() -> String? {
        project?.assets.first { $0.type == "video" }?.assetID
    }

    private func runSilenceRemoval() {
        guard let current = project, let assetID = firstVideoAssetID() else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                project = try await assembly.editor.removeSilence(project: current, assetID: assetID)
                status = "去靜音完成，保留段已寫入時間軸。"
            } catch let e as ClipAIError {
                status = e.userMessage
            } catch {
                status = "去靜音失敗：\(error.localizedDescription)"
            }
        }
    }

    private func runHighlights() {
        guard let current = project, let assetID = firstVideoAssetID() else { return }
        Task {
            do {
                candidates = try await assembly.editor.highlightCandidates(assetID: assetID, project: current)
                status = "候選段已產生（依場景切換＋音量峰值評分）。"
            } catch {
                status = "評分失敗：\(error.localizedDescription)"
            }
        }
    }

    private func runTranscribe() {
        guard let current = project, let assetID = firstVideoAssetID() else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                project = try await assembly.editor.transcribeSubtitles(project: current, assetID: assetID)
                status = "字幕完成。"
            } catch let e as ClipAIError {
                status = e.userMessage
            } catch {
                status = "字幕失敗：\(error.localizedDescription)"
            }
        }
    }

    private func runExport() {
        guard let current = project else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                exportURL = try await assembly.editor.export(
                    project: current, preset: .vertical916, progress: { _ in })
                status = "匯出完成。"
            } catch let e as ClipAIError {
                status = e.userMessage
            } catch {
                status = "匯出失敗：\(error.localizedDescription)"
            }
        }
    }
}

/// PhotosPicker 影片搬運（複製到暫存）。
struct EditorMovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return EditorMovieFile(url: dest)
        }
    }
}

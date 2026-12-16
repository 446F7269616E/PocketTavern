import SwiftUI
import UIKit
import UniformTypeIdentifiers

private extension UTType {
    nonisolated static let pocketTavernBackup = UTType(exportedAs: "com.kunruichen.tavernpocket.backup", conformingTo: .data)
}

private final class BackupFile: Identifiable {
    let url: URL

    init(url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }
}

private struct BackupSavePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let file: BackupFile

    init(file: BackupFile) { self.file = file }

    func makeCoordinator() -> Coordinator { Coordinator(file: file, dismiss: dismiss) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let file: BackupFile
        let dismiss: DismissAction

        init(file: BackupFile, dismiss: DismissAction) {
            self.file = file
            self.dismiss = dismiss
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { dismiss() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { dismiss() }
    }
}

struct BackupExportProgressView: View {
    let progress: Progress

    var body: some View {
        ZStack {
            Color.black.opacity(0.2).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("正在导出 ZIP 备份").font(.headline)
                ProgressView(progress)
                Button(String(localized: "取消")) { progress.cancel() }
                    .buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding()
        }
        .accessibilityAddTraits(.isModal)
    }
}

struct BackupSettingsSection: View {
    @Environment(AppStore.self) private var store
    @State private var backup: BackupFile?
    @State private var importing = false
    @State private var pendingImport: URL?

    var body: some View {
        Section {
            Button(String(localized: "导出全部应用数据"), systemImage: "square.and.arrow.up") {
                Task {
                    do {
                        backup = BackupFile(url: try await store.exportAppData())
                    } catch is CancellationError {
                        return
                    } catch { store.statusMessage = error.localizedDescription }
                }
            }
            Button(String(localized: "导入全部应用数据"), systemImage: "square.and.arrow.down") {
                importing = true
            }
        } footer: {
            Text("备份包含聊天、资源、设置、草稿和回收站，不含本机 API 密钥。")
        }
        .sheet(item: $backup) { file in
            BackupSavePicker(file: file)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .pocketTavernBackup]) { result in
            do { pendingImport = try result.get() }
            catch { store.statusMessage = error.localizedDescription }
        }
        .alert(String(localized: "导入并替换全部数据？"), isPresented: Binding(
            get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }
        ), presenting: pendingImport) { url in
            Button(String(localized: "取消"), role: .cancel) { }
            Button(String(localized: "替换全部数据"), role: .destructive) {
                Task {
                    do { try await store.importAppData(from: url) }
                    catch { store.statusMessage = String(localized: "导入备份失败：\(error.localizedDescription)") }
                }
            }
        } message: { url in
            Text("将用“\(url.lastPathComponent)”替换当前资料和回收站，清除本机 API 密钥并重置授权。")
        }
    }
}

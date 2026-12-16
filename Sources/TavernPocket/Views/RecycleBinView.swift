import SwiftUI

struct RecycleBinView: View {
    @Environment(AppStore.self) private var store
    @State private var snapshot = RecycleBinSnapshot()
    @State private var activeItem: RecycleBinItem?
    @State private var showingClearConfirmation = false
    @State private var isLoading = true
    @State private var error: String?

    private var isBusy: Bool {
        isLoading || activeItem != nil || store.isClearingRecycleBin || store.isRecovering
    }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if isLoading {
                ProgressView()
            } else if snapshot.items.isEmpty {
                ContentUnavailableView(String(localized: "回收站为空"), systemImage: "trash")
            }
            Section {
                LabeledContent(String(localized: "占用空间"),
                               value: ByteCountFormatter.string(fromByteCount: snapshot.bytes, countStyle: .file))
            }
            ForEach(RecycledResourceKind.allCases) { kind in
                let items = snapshot.items.filter { $0.kind == kind }
                if !items.isEmpty {
                    Section(kind.title) {
                        ForEach(items) { item in
                            row(item)
                        }
                    }
                }
            }
        }
        .navigationTitle(String(localized: "回收站"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "清空"), role: .destructive) { showingClearConfirmation = true }
                    .tint(.red)
                    .disabled(isBusy || (snapshot.items.isEmpty && snapshot.bytes == 0))
            }
        }
        .alert(String(localized: "清空回收站？"), isPresented: $showingClearConfirmation) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "永久删除"), role: .destructive) {
                Task { await clear() }
            }
        } message: {
            Text(String(localized: "回收站中的全部内容将永久删除。"))
        }
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func row(_ item: RecycleBinItem) -> some View {
        LabeledContent {
            if activeItem == item {
                ProgressView()
            } else {
                Button(String(localized: "恢复")) { Task { await restore(item) } }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                Text(item.deletedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reload() async {
        do {
            snapshot = try await store.recycleBinSnapshot()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func restore(_ item: RecycleBinItem) async {
        guard !isBusy else { return }
        activeItem = item
        error = nil
        do { try await store.restoreDeletedResource(item) }
        catch { self.error = error.localizedDescription }
        await reload()
        activeItem = nil
    }

    private func clear() async {
        guard !isBusy else { return }
        isLoading = true
        error = nil
        do { try await store.clearRecycleBin() }
        catch { self.error = error.localizedDescription }
        await reload()
    }
}

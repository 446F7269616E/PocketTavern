import SwiftUI

struct ChatDraftNotebookSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: DraftNotebookEditRequest?
    @State private var renaming: ChatDraftNote?
    @State private var renamedTitle = ""
    @State private var deleting: ChatDraftNote?
    @State private var insertionError: String?
    @State private var isInserting = false
    let conversationID: UUID

    private var notebook: ChatDraftNotebook { store.chatDraftNotebook }
    private var isCurrentComposer: Bool {
        store.chatComposer.activeConversationID == conversationID
            && store.state.conversations.contains { $0.id == conversationID }
    }
    private var currentInput: String { isCurrentComposer ? store.chatComposer.draft : "" }

    var body: some View {
        NavigationStack {
            List {
                if let message = insertionError ?? notebook.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                if !currentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(String(localized: "保存当前输入"), systemImage: "square.and.arrow.down") {
                        editing = .init(note: nil, content: currentInput)
                    }
                    .disabled(!notebook.canEdit)
                }
                if notebook.isLoading && !notebook.hasLoaded {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if notebook.notes.isEmpty {
                    LibraryEmptyStateView(title: String(localized: "还没有草稿"), systemImage: "note.text", description: String(localized: "点按加号新建草稿。"))
                        .listRowBackground(Color.clear)
                }
                ForEach(notebook.notes) { note in draftRow(note) }
            }
            .navigationTitle(String(localized: "草稿本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "完成")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(String(localized: "新增草稿"), systemImage: "plus") { editing = .init(note: nil, content: "") }
                        .disabled(!notebook.canEdit)
                }
            }
            .refreshable { insertionError = nil; await notebook.reload() }
            .task { await notebook.reload() }
            .sheet(item: $editing) { request in DraftNotebookEditor(notebook: notebook, request: request) }
            .alert(String(localized: "重命名草稿"), isPresented: renamePresented, presenting: renaming) { note in
                TextField(String(localized: "草稿名称"), text: $renamedTitle)
                Button(String(localized: "保存")) {
                    let title = renamedTitle
                    Task { await notebook.rename(note, to: title) }
                }
                .disabled(renamedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(String(localized: "取消"), role: .cancel) {}
            } message: { _ in EmptyView() }
            .alert(String(localized: "将草稿移到回收站？"), isPresented: deletePresented, presenting: deleting) { note in
                Button(String(localized: "取消"), role: .cancel) {}
                Button(String(localized: "移到回收站"), role: .destructive) { Task { await notebook.delete(note) } }
            } message: { note in
                if let title = note.title { Text(title) }
            }
        }
    }

    private func draftRow(_ note: ChatDraftNote) -> some View {
        Button {
            guard !isInserting else { return }
            isInserting = true
            Task { await insert(note); isInserting = false }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if note.isPinned || note.title != nil {
                    HStack(spacing: 6) {
                        if note.isPinned {
                            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                                .accessibilityLabel(String(localized: "已置顶"))
                        }
                        if let title = note.title { Text(title).font(.headline).lineLimit(1) }
                    }
                }
                Text(String(note.content.prefix(400)))
                    .font(.body).foregroundStyle(Color.primary).lineLimit(4)
                Text(note.updatedAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!notebook.canEdit || !isCurrentComposer || isInserting)
        .accessibilityHint(String(localized: "追加到当前输入框"))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            deleteButton(for: note).tint(.red)
            renameButton(for: note).tint(.gray)
            editButton(for: note)
        }
        .swipeActions(edge: .leading) { pinButton(for: note).tint(.orange) }
        .contextMenu {
            editButton(for: note)
            renameButton(for: note)
            pinButton(for: note)
            deleteButton(for: note, role: .destructive)
        }
    }

    private func editButton(for note: ChatDraftNote) -> some View {
        Button(String(localized: "编辑"), systemImage: "pencil") { editing = .init(note: note, content: note.content) }
            .disabled(!notebook.canEdit)
    }

    private func renameButton(for note: ChatDraftNote) -> some View {
        Button(String(localized: "重命名"), systemImage: "textformat") {
            renamedTitle = note.title ?? ""
            renaming = note
        }
        .disabled(!notebook.canEdit)
    }

    private func pinButton(for note: ChatDraftNote) -> some View {
        Button(note.isPinned ? String(localized: "取消置顶") : String(localized: "置顶"),
               systemImage: note.isPinned ? "pin.slash" : "pin") {
            Task { await notebook.setPinned(!note.isPinned, for: note) }
        }
        .disabled(!notebook.canEdit)
    }

    private func deleteButton(for note: ChatDraftNote, role: ButtonRole? = nil) -> some View {
        Button(String(localized: "移到回收站"), systemImage: "trash", role: role) { deleting = note }
            .disabled(!notebook.canEdit)
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func insert(_ note: ChatDraftNote) async {
        guard let latest = await notebook.resolve(note), isCurrentComposer else { return }
        let existing = store.chatComposer.draft
        let separator = existing.isEmpty || existing.last?.isNewline == true ? "" : "\n"
        let combined = existing + separator + latest.content
        guard combined.count <= 1_048_576 else {
            insertionError = String(localized: "输入内容过长，请先精简当前输入。")
            return
        }
        store.chatComposer.setDraft(combined)
        store.chatComposer.setFocused(true)
        dismiss()
    }
}

private struct DraftNotebookEditRequest: Identifiable {
    let id = UUID()
    let note: ChatDraftNote?
    let content: String
}

private struct DraftNotebookEditor: View {
    @Environment(\.dismiss) private var dismiss
    let notebook: ChatDraftNotebook
    let request: DraftNotebookEditRequest
    @State private var draft: LongTextDraft

    init(notebook: ChatDraftNotebook, request: DraftNotebookEditRequest) {
        self.notebook = notebook
        self.request = request
        _draft = State(initialValue: .nonblank(request.content, changedFrom: request.note?.content, characterLimit: 1_048_576))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error = notebook.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).padding()
                }
                LongTextEditor(draft: draft)
                    .disabled(notebook.isMutating)
                    .padding(.horizontal, 12)
                    .accessibilityLabel(String(localized: "草稿正文"))
            }
            .navigationTitle(request.note == nil ? String(localized: "新增草稿") : String(localized: "编辑草稿"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }.disabled(notebook.isMutating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) {
                        let content = draft.committedText()
                        Task { if await notebook.save(content: content, replacing: request.note) { dismiss() } }
                    }
                    .disabled(!notebook.canEdit || !draft.canSave)
                }
            }
            .interactiveDismissDisabled(notebook.isMutating)
        }
    }
}

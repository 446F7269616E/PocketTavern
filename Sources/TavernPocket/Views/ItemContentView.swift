import SwiftUI

/// Immutable text snapshots are displayed without executing imported HTML/JS.
struct ItemContent: Identifiable {
    let id = UUID()
    let title: String
    let content: String
    let monospaced: Bool
    let preview: String
    let isTruncated: Bool
    let target: ItemContentTarget?

    init(title: String, content: String, monospaced: Bool = false, target: ItemContentTarget? = nil) {
        self.title = title
        self.content = content
        self.monospaced = monospaced
        self.target = target
        let window = content.prefix(100_001)
        isTruncated = window.count > 100_000
        preview = isTruncated ? String(window.prefix(100_000)) : String(window)
    }
}

struct ItemContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var item: ItemContent
    @State private var draft: LongTextDraft?
    private var isEditing: Bool { draft != nil }
    @State private var errorMessage: String?
    private let showsCloseButton: Bool

    init(item: ItemContent, showsCloseButton: Bool = false) {
        _item = State(initialValue: item)
        self.showsCloseButton = showsCloseButton
    }

    var body: some View {
        Group {
            if let draft {
                LongTextEditor(draft: draft, style: item.monospaced ? .subheadline : .body,
                               monospaced: item.monospaced, literalInput: true)
                    .padding(.horizontal, 12)
                    .accessibilityLabel(String(localized: "编辑\(item.title)"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if item.isTruncated {
                            Text(String(localized: "显示前 100,000 个字符，可共享完整内容。"))
                                .font(.footnote).foregroundStyle(Color.secondary)
                        }
                        Text(item.preview.isEmpty ? String(localized: "此条目没有文本内容。") : item.preview)
                            .font(item.monospaced ? .system(.subheadline, design: .monospaced) : .body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isEditing)
        .interactiveDismissDisabled(isEditing)
        .toolbar {
            if isEditing || showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isEditing ? String(localized: "取消") : String(localized: "完成")) {
                        if isEditing { draft = nil }
                        else { dismiss() }
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let draft {
                    Button(String(localized: "保存")) {
                        guard let target = item.target else { return }
                        do {
                            item = try store.saveItemContent(target, text: draft.committedText(), title: item.title)
                            self.draft = nil
                        } catch { errorMessage = error.localizedDescription }
                    }
                    .disabled(!store.isDeveloperMode)
                } else {
                    if store.isDeveloperMode, item.target != nil {
                        Button(String(localized: "编辑")) { draft = LongTextDraft(item.content) }
                    }
                    ShareLink(item: item.content) { Label(String(localized: "共享完整内容"), systemImage: "square.and.arrow.up") }
                }
            }
        }
        .onChange(of: store.isDeveloperMode) { _, enabled in
            if !enabled { draft = nil }
        }
        .alert(String(localized: "无法保存"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(String(localized: "好"), role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

struct ItemContentSheet: View {
    let item: ItemContent

    var body: some View {
        NavigationStack {
            ItemContentView(item: item, showsCloseButton: true)
        }
    }
}

struct ItemContentDestination: View {
    @Environment(AppStore.self) private var store
    let reference: ItemContentReference
    var title: String? = nil
    @State private var item: ItemContent?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let item { ItemContentView(item: item) }
            else if let errorMessage { ContentUnavailableView(String(localized: "无法打开内容"), systemImage: "doc", description: Text(errorMessage)) }
            else { ProgressView() }
        }
        .task {
            do { item = try store.resolveItemContent(reference, title: title) }
            catch { errorMessage = error.localizedDescription }
        }
    }
}

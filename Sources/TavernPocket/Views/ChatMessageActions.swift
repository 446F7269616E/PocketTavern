import SwiftUI
import UIKit

private struct ChatBranchNavigationKey: EnvironmentKey {
    nonisolated static let defaultValue: (@MainActor @Sendable (UUID) -> Void)? = nil
}

extension EnvironmentValues {
    nonisolated var chatBranchNavigation: (@MainActor @Sendable (UUID) -> Void)? {
        get { self[ChatBranchNavigationKey.self] }
        set { self[ChatBranchNavigationKey.self] = newValue }
    }
}

private struct MessageActionTarget: Identifiable {
    let conversationID: UUID
    let messageID: UUID
    let variantID: UUID
    let content: String
    var id: UUID { messageID }

    init(conversationID: UUID, message: ChatMessage) {
        self.conversationID = conversationID
        messageID = message.id
        variantID = message.activeVariantID
        content = message.content
    }
}

private struct ChatMessageActions: ViewModifier {
    let conversationID: UUID
    let messageID: UUID
    let message: ChatMessage?
    let isPinned: Bool
    @State private var editing: MessageActionTarget?
    @State private var deleting: MessageActionTarget?
    @State private var isBranchErrorPresented = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ChatMessageActionMenu(conversationID: conversationID, messageID: messageID, initialMessage: message, isPinned: isPinned,
                                      edit: { editing = .init(conversationID: conversationID, message: $0) },
                                      delete: { deleting = .init(conversationID: conversationID, message: $0) },
                                      branchFailed: { isBranchErrorPresented = true })
            }
            .alert(String(localized: "无法创建分支"), isPresented: $isBranchErrorPresented) {
                Button(String(localized: "好"), role: .cancel) { }
            } message: {
                Text(String(localized: "原消息已变化或聊天正在生成，请稍后重新操作。"))
            }
            .sheet(item: $editing) { ChatMessageEditor(target: $0) }
            .confirmationDialog(String(localized: "删除这条消息？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
                ChatMessageDeleteButton(target: target, completed: { deleting = nil })
            } message: { _ in
                Text(String(localized: "这条消息及其回复版本和消息变量将被删除。"))
            }
    }
}

/// Folded rows resolve complete content only inside an explicit action. The
/// edit/delete target captures its version before opening the editor or dialog.
private struct ChatMessageActionMenu: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatBranchNavigation) private var branchNavigation
    let conversationID: UUID
    let messageID: UUID
    let initialMessage: ChatMessage?
    let isPinned: Bool
    let edit: (ChatMessage) -> Void
    let delete: (ChatMessage) -> Void
    let branchFailed: () -> Void
    private var isBusy: Bool { store.isGenerating(conversationID: conversationID) }

    var body: some View {
        Group {
            Button(String(localized: "编辑"), systemImage: "pencil") { if let target = resolveMessage() { edit(target) } }
                .disabled(isBusy)
            Button(String(localized: "复制"), systemImage: "doc.on.doc") { if let target = resolveMessage() { UIPasteboard.general.string = target.content } }
            Button(isPinned ? String(localized: "取消收藏") : String(localized: "收藏"),
                   systemImage: isPinned ? "star.slash" : "star") {
                if let target = resolveMessage() { store.setChatMessagePinned(conversationID: conversationID, messageID: target.id, pinned: !target.isPinned) }
            }
            Button(String(localized: "创建分支"), systemImage: "arrow.triangle.branch") {
                guard let target = resolveMessage(), let id = store.branchConversation(conversationID: conversationID, through: target.id,
                                                                    variantID: target.activeVariantID) else {
                    branchFailed(); return
                }
                branchNavigation?(id)
            }
            .disabled(isBusy || branchNavigation == nil)
            Divider()
            Button(String(localized: "删除"), systemImage: "trash", role: .destructive) { if let target = resolveMessage() { delete(target) } }
                .disabled(isBusy)
        }
    }

    private func resolveMessage() -> ChatMessage? {
        initialMessage ?? store.state.conversations.first(where: { $0.id == conversationID })?.messages.first(where: { $0.id == messageID })
    }
}

private struct ChatMessageDeleteButton: View {
    @Environment(AppStore.self) private var store
    let target: MessageActionTarget
    let completed: () -> Void

    var body: some View {
        Button(String(localized: "删除消息"), role: .destructive) {
            _ = store.deleteChatMessage(conversationID: target.conversationID, messageID: target.messageID, variantID: target.variantID)
            completed()
        }
    }
}

extension View {
    func chatMessageActions(conversationID: UUID, message: ChatMessage) -> some View {
        modifier(ChatMessageActions(conversationID: conversationID, messageID: message.id, message: message, isPinned: message.isPinned))
    }

    func chatMessageActions(conversationID: UUID, messageID: UUID, isPinned: Bool) -> some View {
        modifier(ChatMessageActions(conversationID: conversationID, messageID: messageID, message: nil, isPinned: isPinned))
    }
}

private struct ChatMessageEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: MessageActionTarget
    @State private var draft: LongTextDraft
    @State private var errorMessage: String?

    init(target: MessageActionTarget) {
        self.target = target
        _draft = State(initialValue: .nonblank(target.content, changedFrom: target.content))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Color.red).padding()
                }
                LongTextEditor(draft: draft)
                    .padding(.horizontal, 12)
                    .accessibilityLabel(String(localized: "消息正文"))
            }
            .navigationTitle(String(localized: "编辑消息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) {
                        if store.editChatMessage(conversationID: target.conversationID, messageID: target.messageID,
                                                 variantID: target.variantID, content: draft.committedText()) { dismiss() }
                        else { errorMessage = String(localized: "原消息已变化或正在生成，请关闭后重新编辑。") }
                    }
                    .disabled(!draft.canSave || store.isGenerating(conversationID: target.conversationID))
                }
            }
        }
    }
}

struct PinnedMessagesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.chatBranchNavigation) private var branchNavigation
    let conversationID: UUID
    let onSelect: (UUID) -> Void

    private var pinned: [ChatMessage] {
        store.state.conversations.first(where: { $0.id == conversationID })?.messages.filter(\.isPinned) ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if pinned.isEmpty {
                    LibraryEmptyStateView(title: String(localized: "还没有收藏消息"), systemImage: "star", description: String(localized: "长按消息后可以收藏。"))
                        .listRowBackground(Color.clear)
                }
                ForEach(pinned) { message in
                    Button {
                        onSelect(message.id)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "star.fill").foregroundStyle(.tint)
                                Text(message.role == .user ? String(localized: "你的消息") : message.role == .system ? String(localized: "系统消息") : String(localized: "角色消息"))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.primary)
                                Spacer()
                                Text(message.createdAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(Color.secondary)
                            }
                            Text(message.content.isEmpty ? String(localized: "此消息没有正文") : String(message.content.prefix(400)))
                                .font(.subheadline).foregroundStyle(Color.secondary).lineLimit(4)
                        }
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .chatMessageActions(conversationID: conversationID, message: message)
                    .accessibilityHint(String(localized: "定位到聊天中的原消息"))
                    .swipeActions(edge: .trailing) {
                        Button(String(localized: "取消收藏"), systemImage: "star.slash") {
                            store.setChatMessagePinned(conversationID: conversationID, messageID: message.id, pinned: false)
                        }
                    }
                }
            }
            .environment(\.chatBranchNavigation, { id in
                dismiss()
                branchNavigation?(id)
            })
            .navigationTitle(String(localized: "收藏消息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
        }
    }
}

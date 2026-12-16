import SwiftUI

struct ChatResponseControls: View {
    @Environment(AppStore.self) private var store
    let conversationID: UUID

    private var chat: Conversation? { store.state.conversations.first { $0.id == conversationID } }
    private var character: ImportedCharacter? { store.state.characters.first { $0.id == chat?.characterID } }
    private var busy: Bool { store.isGenerating(conversationID: conversationID) }

    var body: some View {
        if let chat {
            if chat.isAtOpening, let character, character.greetings.count > 1 {
                let greetings = character.greetings
                let selectedID = store.selectedGreetingID(conversation: chat, character: character)
                let index = greetings.firstIndex { $0.id == selectedID } ?? 0
                HStack(spacing: 0) {
                    arrow(String(localized: "上一条开场白"), systemImage: "chevron.left", disabled: busy || index == 0) {
                        store.switchGreeting(conversationID: conversationID, offset: -1)
                    }
                    counter(String(localized: "开场白"), current: index + 1, total: greetings.count)
                    arrow(String(localized: "下一条开场白"), systemImage: "chevron.right", disabled: busy || index + 1 >= greetings.count) {
                        store.switchGreeting(conversationID: conversationID, offset: 1)
                    }
                }
                .background(Color(.tertiarySystemFill), in: Capsule())
                .frame(maxWidth: .infinity)
            } else if let last = chat.messages.last, last.role == .assistant, !chat.isAtOpening {
                replyControls(last: last)
                .frame(maxWidth: .infinity)
            } else if chat.messages.last?.role == .user, !busy {
                HStack(spacing: 0) {
                    arrow(String(localized: "没有上一个回复版本"), systemImage: "chevron.left", disabled: true) {}
                    Text(String(localized: "回复 0 / 0")).font(.caption.monospacedDigit().weight(.medium)).padding(.horizontal, 8)
                    arrow(String(localized: "重试生成回复"), systemImage: "chevron.right", disabled: false) { regenerate() }
                }
                .background(Color(.tertiarySystemFill), in: Capsule())
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func replyControls(last: ChatMessage) -> some View {
        HStack(spacing: 0) {
                arrow(String(localized: "上一个回复版本"), systemImage: "chevron.left", disabled: busy || last.variantIndex == 0) {
                    store.switchReplyVariant(conversationID: conversationID, messageID: last.id, offset: -1)
                }
                counter(String(localized: "回复"), current: last.variantIndex + 1, total: last.variantCount)
                arrow(last.variantIndex + 1 < last.variantCount ? String(localized: "下一个回复版本") : String(localized: "生成新回复版本"),
                      systemImage: "chevron.right", disabled: busy) {
                    Task { await store.advanceReplyVariant(conversationID: conversationID, messageID: last.id) }
                }
        }
        .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func counter(_ title: String, current: Int, total: Int) -> some View {
        Text("\(title) \(current) / \(total)")
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize()
            .padding(.horizontal, 8)
            .accessibilityLabel(String(localized: "\(title)，第 \(current) 个，共 \(total) 个"))
    }

    private func arrow(_ title: String, systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { action() }
        } label: {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(disabled)
    }

    private func regenerate() {
        Task { await store.regenerateReply(conversationID: conversationID) }
    }
}

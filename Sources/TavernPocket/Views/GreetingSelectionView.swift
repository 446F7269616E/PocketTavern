import SwiftUI

struct GreetingSelectionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID
    let conversationID: UUID
    var onSelect: ((UUID) -> Void)? = nil

    private var character: ImportedCharacter? { store.state.characters.first { $0.id == characterID } }
    private var conversation: Conversation? {
        store.state.conversations.first { $0.id == conversationID && $0.characterID == characterID }
    }

    var body: some View {
        NavigationStack {
            List {
                if let character, let conversation {
                    let options = character.greetings
                    let selectedID = store.selectedGreetingID(conversation: conversation, character: character)
                    Section {
                        Label(conversation.isAtOpening ? String(localized: "替换当前开场白") : String(localized: "使用开场白开始新对话"),
                              systemImage: conversation.isAtOpening ? "arrow.triangle.2.circlepath" : "plus.bubble")
                        if store.isGenerating(conversationID: conversationID) {
                            Text(String(localized: "正在生成回复，完成后可以切换。"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if store.state.selectedConversationID != conversationID {
                            Text(String(localized: "当前会话已变化，请关闭后重新打开列表。"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(conversation.isAtOpening
                             ? String(localized: "当前对话还没有后续消息。选择后会直接替换首条消息。")
                             : String(localized: "当前对话已有后续消息。选择后会创建新对话，原对话与全部历史会保留。"))
                    }
                    Section(String(localized: "\(options.count) 个开场白")) {
                        ForEach(options) { greeting in
                            Button {
                                if store.selectGreeting(greeting.id, characterID: characterID, conversationID: conversationID) {
                                    if let id = store.selectedConversation?.id { onSelect?(id) }
                                    dismiss()
                                }
                            } label: {
                                GreetingOptionRow(greeting: greeting, isSelected: greeting.id == selectedID)
                            }
                            .buttonStyle(.plain)
                            .selectionRowHighlight(isSelected: greeting.id == selectedID)
                            .disabled(store.isGenerating(conversationID: conversationID) || store.state.selectedConversationID != conversationID)
                            .accessibilityLabel(String(localized: "开场白 \(greeting.number)，\(greeting.isDefault ? String(localized: "默认") : String(localized: "备选"))，\(greeting.plainTextPreview)"))
                            .accessibilityValue(greeting.id == selectedID ? String(localized: "当前选择") : "")
                        }
                    }
                } else {
                    LibraryEmptyStateView(title: String(localized: "角色或会话不存在"), systemImage: "text.bubble")
                }
            }
            .navigationTitle(String(localized: "切换开场白"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "完成")) { dismiss() } } }
        }
    }
}

private struct GreetingOptionRow: View {
    let greeting: CharacterGreeting
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(greeting.number)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(greeting.isDefault ? String(localized: "默认开场白") : String(localized: "备选开场白"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(greeting.plainTextPreview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
            SelectionIndicator(isSelected: isSelected)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

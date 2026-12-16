import Foundation

extension AppStore {
    func switchReplyVariant(conversationID: UUID, messageID: UUID, offset: Int) {
        guard !isRecovering, !isGenerating(conversationID: conversationID), state.selectedConversationID == conversationID,
              let chatIndex = state.conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = state.conversations[chatIndex].messages.firstIndex(where: { $0.id == messageID }),
              messageIndex == state.conversations[chatIndex].messages.count - 1,
              state.conversations[chatIndex].messages[messageIndex].role == .assistant else { return }
        let message = state.conversations[chatIndex].messages[messageIndex]
        let next = message.variantIndex + offset
        guard next >= 0, next < message.variantCount else { return }
        guard commitConversationChange(id: conversationID, { chat in
            chat.messages[messageIndex].selectVariant(at: next)
        }) else { return }
        // The presentation cache compares the active variant as well as its
        // content. Other visible messages keep their parsed presentation.
        dispatchPluginEvent("MESSAGE_SWIPED", conversationID: conversationID, messageIndices: [messageIndex])
        persist()
    }

    func switchGreeting(conversationID: UUID, offset: Int) {
        guard !isRecovering, !isGenerating(conversationID: conversationID), state.selectedConversationID == conversationID,
              let chat = state.conversations.first(where: { $0.id == conversationID }), chat.isAtOpening,
              let character = state.characters.first(where: { $0.id == chat.characterID }) else { return }
        let options = character.greetings
        let currentID = selectedGreetingID(conversation: chat, character: character)
        let currentIndex = options.firstIndex(where: { $0.id == currentID }) ?? 0
        let next = currentIndex + offset
        guard options.indices.contains(next) else { return }
        _ = selectGreeting(options[next].id, characterID: character.id, conversationID: conversationID)
    }

    /// Resolve the right-arrow action when it executes. A previous render's
    /// selected index can be stale after rapid left/right taps.
    func advanceReplyVariant(conversationID: UUID, messageID: UUID) async {
        guard !isRecovering, !isGenerating(conversationID: conversationID), state.selectedConversationID == conversationID,
              let chat = state.conversations.first(where: { $0.id == conversationID }),
              let last = chat.messages.last, last.id == messageID, last.role == .assistant,
              !chat.isAtOpening else { return }
        if last.variantIndex + 1 < last.variantCount {
            switchReplyVariant(conversationID: conversationID, messageID: messageID, offset: 1)
        } else {
            await regenerateReply(conversationID: conversationID, swiping: true)
        }
    }

    func regenerateReply(conversationID: UUID, swiping: Bool = false) async {
        guard !isRecovering, !isGenerating(conversationID: conversationID), state.selectedConversationID == conversationID,
              let chat = state.conversations.first(where: { $0.id == conversationID }),
              chat.messages.contains(where: { $0.role == .user }),
              chat.messages.last?.role == .assistant || chat.messages.last?.role == .user else { return }
        await generateReply(to: "", conversationID: conversationID, regenerating: true, swiping: swiping)
    }
}

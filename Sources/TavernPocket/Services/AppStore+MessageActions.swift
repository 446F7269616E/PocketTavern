import Foundation

extension AppStore {
    var chatTools: ChatToolsConfiguration { state.chatTools ?? ChatToolsConfiguration() }

    func setChatTools(_ value: ChatToolsConfiguration) {
        guard !isRecovering else { return }
        state.chatTools = value
        persist()
    }

    /// A branch owns a value snapshot through the selected message, including
    /// response variants and variables. Runtime callbacks keep their old IDs.
    @discardableResult
    func branchConversation(conversationID: UUID, through messageID: UUID, variantID: UUID) -> UUID? {
        guard !isRecovering, !isGenerating(conversationID: conversationID),
              let source = state.conversations.first(where: { $0.id == conversationID }),
              let index = source.messages.firstIndex(where: { $0.id == messageID }),
              source.messages[index].activeVariantID == variantID else { return nil }

        var branch = Conversation(characterID: source.characterID)
        let baseTitle = String(source.title.prefix(100)) + String(localized: " · 分支")
        branch.title = ItemNaming.unique(baseTitle, existing: state.conversations.map(\.title),
                                        fallback: String(localized: "聊天分支"), numbered: true)
        branch.usesDefaultTitle = false
        branch.selectedGreetingID = source.selectedGreetingID
        branch.variables = source.variables
        branch.messages = source.messages.prefix(through: index).map { original in
            var copy = original
            // Message variables may have changed since the active variant was
            // selected; preserve that current value before copying all versions.
            if copy.variants != nil { copy.captureActiveVariant() }
            copy.id = UUID()
            var identities = [original.id: copy.id]
            copy.variants = copy.variants?.map { originalVariant in
                var variant = originalVariant
                let identity = identities[variant.id] ?? UUID()
                identities[variant.id] = identity
                variant.id = identity
                return variant
            }
            return copy
        }
        state.conversations.append(branch)
        updateConversationPreview(at: state.conversations.endIndex - 1)
        do { try persistContentEdits() }
        catch {
            state.conversations.removeAll { $0.id == branch.id }
            statusMessage = String(localized: "聊天和变量保存失败，已保留原记录：\(error.localizedDescription)")
            return nil
        }
        selectConversation(branch.id)
        return branch.id
    }

    @discardableResult
    func editChatMessage(conversationID: UUID, messageID: UUID, variantID: UUID, content: String) -> Bool {
        guard !isRecovering, !isGenerating(conversationID: conversationID),
              let chat = state.conversations.firstIndex(where: { $0.id == conversationID }),
              let index = state.conversations[chat].messages.firstIndex(where: { $0.id == messageID }),
              state.conversations[chat].messages[index].activeVariantID == variantID else { return false }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusMessage = String(localized: "消息内容不能为空。")
            return false
        }
        let conversation = state.conversations[chat]
        let original = conversation.messages[index]
        var editedContent = content
        if original.role != .system, original.content != content {
            editedContent = sourceRegexText(content, placement: original.role == .assistant ? 2 : 1,
                                            conversation: conversation, lastMessageID: conversation.messages.count - 1,
                                            isEdit: true)
        }
        guard commitConversationChange(id: conversationID, { conversation in
            conversation.messages[index].content = editedContent
            // A saved manual edit is complete content, including repaired partial HTML.
            conversation.messages[index].generationState = nil
            conversation.messages[index].generationError = nil
            if conversation.messages[index].variants != nil { conversation.messages[index].captureActiveVariant() }
        }) else { return false }
        invalidateMessagePresentation()
        dispatchPluginEvent("MESSAGE_UPDATED", conversationID: conversationID, messageIndices: [index])
        persist()
        return true
    }

    @discardableResult
    func deleteChatMessage(conversationID: UUID, messageID: UUID, variantID: UUID) -> Bool {
        guard !isRecovering, !isGenerating(conversationID: conversationID),
              let chat = state.conversations.firstIndex(where: { $0.id == conversationID }),
              let index = state.conversations[chat].messages.firstIndex(where: { $0.id == messageID }),
              state.conversations[chat].messages[index].activeVariantID == variantID else { return false }
        guard commitConversationChange(id: conversationID, { conversation in
            conversation.messages.remove(at: index)
            if index == 0 { conversation.selectedGreetingID = nil }
        }) else { return false }
        invalidateMessagePresentation()
        dispatchPluginEvent("MESSAGE_DELETED", conversationID: conversationID, messageIndices: [index])
        persist()
        return true
    }

    func setChatMessagePinned(conversationID: UUID, messageID: UUID, pinned: Bool) {
        guard !isRecovering,
              let chat = state.conversations.firstIndex(where: { $0.id == conversationID }),
              let index = state.conversations[chat].messages.firstIndex(where: { $0.id == messageID }) else { return }
        state.conversations[chat].messages[index].pinnedAt = pinned ? .now : nil
        persist()
    }
}

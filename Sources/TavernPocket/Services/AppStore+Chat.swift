import Foundation

extension AppStore {
    /// The caller owns the save transaction. Only finalized, visible archive
    /// messages participate, including the actual depth of a hidden tail.
    @discardableResult
    func updateConversationPreview(at index: Int) -> Bool {
        let chat = state.conversations[index]
        let preview: ConversationPreview?
        if let source = chat.previewSource {
            let message = source.message
            let display = presentation(for: message, characterID: chat.characterID, depth: source.depth, conversationID: chat.id)
            let text = display.listSnippet
            let body: ConversationPreview.Body
            if !text.isEmpty { body = .text(text) }
            else if display.reasoning?.isEmpty == false { body = .reasoning }
            else if display.text.isEmpty, message.helperData != nil { body = .variables }
            else { body = display.text.isEmpty ? .message : .html }
            preview = .init(isUser: message.role == .user, body: body)
        } else {
            preview = chat.messages.isEmpty ? nil : .init(isUser: false, body: .empty)
        }
        guard preview != chat.listPreview else { return false }
        state.conversations[index].listPreview = preview
        return true
    }

    /// Chats, rather than characters, are the home screen's stable rows. The
    /// initial unbound empty placeholder remains an implementation detail.
    var chatConversations: [Conversation] {
        state.conversations.filter { $0.characterID != nil || !$0.messages.isEmpty }.sorted { left, right in
            if left.isPinned != right.isPinned { return left.isPinned }
            if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
            return left.id.uuidString < right.id.uuidString
        }
    }

    @discardableResult
    func createChat(characterID: UUID) -> UUID? {
        guard state.characters.contains(where: { $0.id == characterID }) else { return nil }
        state.selectedCharacterID = characterID
        createConversation()
        return state.selectedConversationID
    }

    func renameConversation(id: UUID, title: String) {
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !title.isEmpty, let index = state.conversations.firstIndex(where: { $0.id == id }) else { return }
        let characterID = state.conversations[index].characterID
        state.conversations[index].title = ItemNaming.unique(
            title, existing: state.conversations.filter { $0.id != id && $0.characterID == characterID }.map(\.title),
            fallback: ItemNaming.conversationBase
        )
        state.conversations[index].usesDefaultTitle = false
        persist()
    }

    func setConversationPinned(id: UUID, pinned: Bool) {
        guard let index = state.conversations.firstIndex(where: { $0.id == id }) else { return }
        state.conversations[index].isPinned = pinned
        persist()
    }

    @discardableResult
    func deleteConversation(id: UUID) -> Bool {
        guard !isRecovering, let chat = state.conversations.first(where: { $0.id == id }) else { return false }
        let previous = state
        stageConversationRemoval(ids: [id])
        do { try moveToRecycleBin([.init(resourceID: id, kind: .conversations, title: chat.title)], previous: previous) }
        catch {
            state = previous
            statusMessage = String(localized: "删除聊天未保存，原聊天已保留：\(error.localizedDescription)")
            return false
        }
        finishConversationRemoval(ids: [id], keepingDrafts: true)
        return true
    }

    /// The role library presents an explicit confirmation. Stage only the exact
    /// card and its chats; resource cleanup is deferred until the archive commits.
    @discardableResult
    func deleteCharacter(id: UUID) -> Bool {
        guard !isRecovering, let card = state.characters.first(where: { $0.id == id }) else { return false }
        let previous = state
        let chats = state.conversations.filter { $0.characterID == id }
        let chatIDs = Set(chats.map(\.id))
        let deleted = [RecycleBinItem(resourceID: id, kind: .characters, title: card.name)]
            + chats.map { .init(resourceID: $0.id, kind: .conversations, title: $0.title) }
        stageConversationRemoval(ids: chatIDs)
        state.characters.removeAll { $0.id == id }
        if state.selectedCharacterID == id { state.selectedCharacterID = selectedConversation?.characterID }
        let prefix = "character:\(id.uuidString):"
        state.regexEnabledOverrides = state.regexEnabledOverrides.filter { !$0.key.hasPrefix(prefix) }
        state.scriptEnabledOverrides = state.scriptEnabledOverrides.filter { !$0.key.hasPrefix(prefix) }
        state.hiddenScriptIDs = state.hiddenScriptIDs.filter { !$0.hasPrefix(prefix) }
        state.greetingResetCharacterIDs?.remove(id)
        state.helperVariables["character:\(id.uuidString)"] = nil
        state.helperVariables = state.helperVariables.filter { !$0.key.hasPrefix("script:" + prefix) }
        do { try moveToRecycleBin(deleted, previous: previous) }
        catch {
            state = previous
            statusMessage = String(localized: "删除角色卡未保存，原资料已保留：\(error.localizedDescription)")
            return false
        }
        finishConversationRemoval(ids: chatIDs, keepingDrafts: true)
        return true
    }

    /// State-only phase: a failed write can restore the complete original value
    /// without having stopped scripts, removed drafts or torn down other chats.
    private func stageConversationRemoval(ids: Set<UUID>) {
        state.conversations.removeAll { ids.contains($0.id) }
        state.pendingHelperGenerationVariables = state.pendingHelperGenerationVariables.filter { !ids.contains($0.value.conversationID) }
        if let selected = state.selectedConversationID, ids.contains(selected) {
            state.selectedConversationID = nil
            state.selectedCharacterID = nil
        }
    }

    func finishConversationRemoval(ids: Set<UUID>, keepingDrafts: Bool = false) {
        chatGenerationLogs.erase(conversationIDs: ids)
        if let active = chatComposer.activeConversationID, ids.contains(active) {
            chatComposer.deactivate(conversationID: active)
        }
        for id in ids {
            stopGeneration(conversationID: id)
            cancelScriptGenerations(conversationID: id)
            conversationSelections[id] = nil
            generationNotices[id] = nil
        }
        if let active = manualScriptConversationID, ids.contains(active) {
            manualScriptID = nil
            manualScriptConversationID = nil
        }
        for id in ids {
            conversationSessionCache.invalidate(conversationID: id)
            conversationScriptRuntime.invalidate(conversationID: id)
            if keepingDrafts { chatComposer.retainDraftForRecycledChat(id) }
            else { chatComposer.removeDraft(conversationID: id) }
            HelperScriptControls.shared(store: self).removeConversation(id)
            pluginManager.removeConversation(id)
        }
        helperEvents.removeAll { event in
            event["conversationID"]?.stringValue.flatMap(UUID.init(uuidString:)).map(ids.contains) ?? false
        }
        if let id = helperEvent["conversationID"]?.stringValue.flatMap(UUID.init(uuidString:)), ids.contains(id) {
            helperEvent = .null
        }
        // No implicit selection of another chat, and no unrelated CHAT_CHANGED
        // event while the system is dismissing the deleted detail.
        invalidateMessagePresentation()
    }

    func conversations(for characterID: UUID) -> [Conversation] {
        state.conversations.filter { $0.characterID == characterID }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func conversation(for characterID: UUID) -> Conversation? {
        if let selectedConversation, selectedConversation.characterID == characterID { return selectedConversation }
        return conversations(for: characterID).first
    }

    func openCharacter(id: UUID) {
        guard state.characters.contains(where: { $0.id == id }) else { return }
        let conversation = conversation(for: id)
        state.selectedCharacterID = id
        if let conversation { selectConversation(conversation.id) }
        else { createConversation() }
    }

    func makeGreetingMessage(_ greeting: CharacterGreeting, character: ImportedCharacter, conversationID: UUID? = nil) -> ChatMessage? {
        guard !greeting.content.isEmpty else { return nil }
        let name = conversationID.map { generationSource(for: $0)?.userName ?? userName(for: $0) } ?? effectiveUserName
        let activePersona: PlayerPersona?
        let activePreset: ImportedPreset?
        if let conversationID {
            activePersona = sourcePersona(for: conversationID)
            activePreset = sourcePreset(for: conversationID)
        } else {
            activePersona = selectedPersona
            activePreset = selectedPreset
        }
        let lastMessageID = conversationID.flatMap { id in state.conversations.first(where: { $0.id == id }).map { $0.messages.count - 1 } }
        let expanded = MacroExpander.expand(greeting.content, character: character, userName: name, persona: activePersona)
        let text = transformRegex(text: expanded, placement: 2,
                                  additionalScripts: embeddedRegexScripts(character: character, preset: activePreset),
                                  macros: regexMacroValues(character: character, userName: name, lastMessageID: lastMessageID, conversationID: conversationID))
        return ChatMessage(role: .assistant, content: text)
    }

    /// Older archives lack a selection ID. Match their original assistant message
    /// after the same macro/regex pipeline rather than marking an unrelated option.
    func selectedGreetingID(conversation: Conversation, character: ImportedCharacter) -> String? {
        let options = character.greetings
        if let id = conversation.selectedGreetingID {
            return options.contains(where: { $0.id == id }) ? id : nil
        }
        if conversation.messages.isEmpty { return options.first(where: { $0.content.isEmpty })?.id }
        guard let first = conversation.messages.first, first.role == .assistant else { return nil }
        return options.first { makeGreetingMessage($0, character: character, conversationID: conversation.id)?.content == first.content }?.id
    }

    @discardableResult
    func selectGreeting(_ greetingID: String, characterID: UUID, conversationID: UUID) -> Bool {
        guard !isRecovering, let character = state.characters.first(where: { $0.id == characterID }),
              let greeting = character.greetings.first(where: { $0.id == greetingID }),
              let index = state.conversations.firstIndex(where: { $0.id == conversationID && $0.characterID == characterID }),
              state.selectedConversationID == conversationID else {
            statusMessage = String(localized: "角色或会话已变化，请重新打开开场白列表。")
            return false
        }
        guard !isGenerating(conversationID: conversationID) else {
            statusMessage = String(localized: "请等待当前回复完成后切换开场白。")
            return false
        }
        let current = state.conversations[index]
        let resetsHistory = greetingResetsFollowingMessages(characterID: characterID)
        // Selecting the current opening is a no-op, including picker actions.
        // Replacing it would discard its live document and message variables.
        if selectedGreetingID(conversation: current, character: character) == greeting.id { return true }
        if current.isAtOpening || resetsHistory {
            let removedIndices = current.messages.count > 1 ? Array(1..<current.messages.count) : []
            // A fresh message ID isolates the old HTML context. Message variables
            // live in ChatMessage.helperData and are removed with that old message;
            // global, script and conversation variable stores remain untouched.
            let messages = makeGreetingMessage(greeting, character: character, conversationID: conversationID).map { [$0] } ?? []
            guard commitConversationChange(id: conversationID, { chat in
                chat.messages = messages
                chat.selectedGreetingID = greeting.id
            }) else { return false }
            state.selectedCharacterID = characterID
            invalidateMessagePresentation()
            if !removedIndices.isEmpty { dispatchPluginEvent("MESSAGE_DELETED", conversationID: conversationID, messageIndices: removedIndices) }
            dispatchPluginEvent("CHAT_CHANGED", conversationID: conversationID, messageIndices: [])
            dispatchPluginEvent("CHARACTER_FIRST_MESSAGE_SELECTED", conversationID: conversationID, messageIndices: [0])
            persist()
        } else {
            state.selectedCharacterID = characterID
            createConversation(greetingID: greeting.id)
        }
        return true
    }

    func greetingResetsFollowingMessages(characterID: UUID?) -> Bool {
        characterID.map { state.greetingResetCharacterIDs?.contains($0) == true } ?? false
    }

    func setGreetingResetsFollowingMessages(_ enabled: Bool, characterID: UUID) {
        guard !isRecovering, state.characters.contains(where: { $0.id == characterID }) else { return }
        var ids = state.greetingResetCharacterIDs ?? []
        if enabled { ids.insert(characterID) } else { ids.remove(characterID) }
        state.greetingResetCharacterIDs = ids.isEmpty ? nil : ids
        persist()
    }

    /// This is never part of ordinary greeting/page selection. Only a card's
    /// explicit compatibility preference can opt into a same-transaction reset.
    func clearFollowingMessagesForGreetingChange(_ chat: inout Conversation, didChangeGreeting: Bool) -> [Int] {
        guard didChangeGreeting, greetingResetsFollowingMessages(characterID: chat.characterID),
              chat.selectedGreetingID != nil, chat.messages.first?.role == .assistant,
              chat.messages.count > 1 else { return [] }
        let removed = Array(1..<chat.messages.count)
        chat.messages.removeSubrange(1...)
        return removed
    }

    func setWorldBookEntryEnabled(characterID: UUID, entryID: String, enabled: Bool) {
        guard let index = state.characters.firstIndex(where: { $0.id == characterID }) else { return }
        state.characters[index].setWorldBookEntryEnabled(entryID, enabled: enabled)
        persist()
    }

    func setWorldBookEntryMode(characterID: UUID, entryID: String, mode: WorldBookActivationMode) {
        guard let index = state.characters.firstIndex(where: { $0.id == characterID }) else { return }
        state.characters[index].setWorldBookEntryMode(entryID, mode: mode)
        persist()
    }
}

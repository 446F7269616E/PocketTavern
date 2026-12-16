import Foundation

/// Only operation metadata is retained beside the observable draft. Credentials
/// and immutable request messages belong to the lifetime of the stream task.
nonisolated struct ActiveChatGeneration: Sendable {
    let id: UUID
    let conversationID: UUID
    let profileID: UUID
    let connectionOperationID: UUID
    let requestedModel: String
    let profile: APIProfile
    let preset: ImportedPreset?
    let persona: PlayerPersona?
    let userName: String
    let worldBooks: [ImportedWorldBook]
    var presetID: UUID? { preset?.id }
    let regexScripts: [JSONValue]
    let regexEnabledOverrides: [String: Bool]
    let regexRules: [PluginRegexRule]
    let regexMacros: [String: String]
    let replacingMessageID: UUID?
    let generationType: String
    let receivedText: GenerationReceivedText
    let streamSession: GenerationStreamSession
    let streamingEnabled: Bool
    let streamRegexEnabled: Bool
    let regexProcessor: GenerationRegexProcessor
    let finalization: GenerationFinalization
    let log: ChatGenerationLog?
}

extension AppStore {
    func generateReply(to text: String, conversationID requestedID: UUID?, regenerating: Bool = false,
                       swiping: Bool = false,
                       appendingUserMessage: Bool = true, waitForCompletion: Bool = true,
                       onAccepted: (() -> Void)? = nil) async {
        guard let conversationID = requestedID ?? state.selectedConversationID,
              !Task.isCancelled, !isRecovering, !isGenerating(conversationID: conversationID) else { return }
        let swipeTarget = swiping ? state.conversations.first(where: { $0.id == conversationID })?.messages.last.map {
            (messageID: $0.id, variantID: $0.activeVariantID)
        } : nil
        await recoverInterruptedGeneration()
        guard !Task.isCancelled, !isRecovering, !isGenerating(conversationID: conversationID),
              !generationBackgroundExecution.isRestoringCheckpoint,
              !generationBackgroundExecution.hasPendingCheckpoint(conversationID: conversationID) else { return }
        guard recoverHelperGenerationVariables() else { return }
        guard let existing = state.conversations.first(where: { $0.id == conversationID }) else { return }
        if swiping {
            guard let swipeTarget, state.selectedConversationID == conversationID,
                  let last = existing.messages.last, last.role == .assistant,
                  last.id == swipeTarget.messageID, last.activeVariantID == swipeTarget.variantID,
                  last.variantIndex + 1 == last.variantCount else { return }
        }
        guard validateGenerationConnection(conversationID: conversationID), var profile = profile(for: conversationID) else { return }
        if state.selectedConversationID == conversationID { rememberConversationSelection() }
        let key = apiKey(for: profile)
        if let model = connections.state(for: profile.id).models.first(where: { $0.id == profile.model }) {
            profile.modelThinking = model.thinking
        }

        // Capture every selected source before the first suspension. Switching
        // chats, presets, personas or connections cannot redirect this response.
        let character = state.characters.first { $0.id == existing.characterID }
        let preset = preset(for: conversationID)
        let persona = persona(for: conversationID)
        let userName = userName(for: conversationID)
        let generationParameters = preset?.generation.mappingStopSequences {
            MacroExpander.expand($0, character: character, userName: userName, persona: persona)
        }
        let worldBooks = worldBooks(for: conversationID)
        let templateWorldBooks = state.worldBooks
        let settings = state.importedSettings
        let scripts = embeddedRegexScripts(character: character, preset: preset)
        let regexOverrides = state.regexEnabledOverrides
        let regexRules = pluginManager.resolvedRegexRules(additionalScripts: scripts, enabledOverrides: regexOverrides)
        let regexMacros = regexMacroValues(character: character, userName: userName, lastMessageID: existing.messages.count, conversationID: conversationID)
        let replacingMessageID = regenerating && existing.messages.last?.role == .assistant ? existing.messages.last?.id : nil
        let generationType = swiping ? "swipe" : regenerating ? "regenerate" : "normal"
        let draft = GenerationDraft(conversationID: conversationID,
                                    outputSpeed: runtimeConfiguration.streamingOutputSpeed, modelName: profile.model)
        let log = beginChatGenerationLog(id: draft.id, conversationID: conversationID,
                                         origin: .init(generationType: generationType), model: profile.model,
                                         credential: key,
                                         targets: [.init(messageID: replacingMessageID ?? draft.id,
                                                         variantID: draft.id, role: .assistant)])
        if regenerating || !appendingUserMessage {
            if let input = existing.messages.last(where: { $0.role == .user }) { log?.addTarget(.init(input)) }
        }
        var sentMessageTarget: (messageID: UUID, variantID: UUID)?
        if !regenerating && appendingUserMessage {
            log?.record(.input, content: text)
            let input = PluginRegexRuntime.transform(text, rules: regexRules, placement: 1, isPrompt: false,
                                                     macros: regexMacros, log: log, phase: "source")
            let message = ChatMessage(role: .user, content: input)
            log?.addTarget(.init(message))
            log?.record(.archive, name: ChatMessage.Role.user.rawValue, content: input)
            mutateConversation(id: conversationID) { current in
                current.messages.append(message)
            }
            sentMessageTarget = (message.id, message.activeVariantID)
        }
        guard let count = state.conversations.first(where: { $0.id == conversationID })?.messages.count else { return }
        let allowsTemplates = runtimeConfiguration.enabled && runtimeConfiguration.runScripts
        let requestRegexMacros = regexMacroValues(character: character, userName: userName,
                                                lastMessageID: count - (replacingMessageID == nil ? 1 : 2), conversationID: conversationID)
        let operation = ActiveChatGeneration(
            id: draft.id, conversationID: conversationID, profileID: profile.id,
            connectionOperationID: connections.beginGeneration(profileID: profile.id),
            requestedModel: profile.model, profile: profile, preset: preset, persona: persona, userName: userName, worldBooks: worldBooks,
            regexScripts: scripts, regexEnabledOverrides: regexOverrides, regexRules: regexRules, regexMacros: requestRegexMacros,
            replacingMessageID: replacingMessageID, generationType: generationType, receivedText: GenerationReceivedText(),
            streamSession: GenerationStreamSession(draft: draft),
            streamingEnabled: runtimeConfiguration.streamingEnabled,
            streamRegexEnabled: runtimeConfiguration.streamingEnabled && runtimeConfiguration.streamRegexEnabled,
            regexProcessor: GenerationRegexProcessor(rules: regexRules.map(\.raw), macros: requestRegexMacros, log: log),
            finalization: GenerationFinalization(), log: log
        )
        ChatDiagnostics.record("generation.preparing")
        activeGenerations[conversationID] = operation
        chatComposer.setSending(true, conversationID: conversationID)
        setGenerationNotice(nil, conversationID: conversationID)
        generationBackgroundExecution.begin(operationID: operation.id, enabled: runtimeConfiguration.backgroundGenerationEnabled) { [weak self] in
            self?.expireBackgroundGeneration(operationID: operation.id, conversationID: operation.conversationID)
        }
        conversationScriptRuntime.beginGeneration(store: self, conversationID: conversationID, operationID: operation.id)
        onAccepted?()
        guard ownsGeneration(operation) else { return }

        // AppStore owns this operation. Navigating, replacing a SwiftUI view or
        // cancelling the initiating UI task must not stop an accepted request.
        let task = Task { @MainActor [weak self, sentMessageTarget] in
            guard let self, self.ownsGeneration(operation) else { return }
            await Task.yield()
            guard !Task.isCancelled, self.ownsGeneration(operation) else { return }
            do { try await self.conversationScriptRuntime.prepareForEvents(conversationID: conversationID) }
            catch {
                if !(error is CancellationError), !Task.isCancelled, self.ownsGeneration(operation) {
                    self.reportGenerationScriptFailure(error, conversationID: conversationID)
                }
            }
            guard !Task.isCancelled, self.ownsGeneration(operation) else { return }
            if let target = sentMessageTarget {
                await self.dispatchGenerationEvent("MESSAGE_SENT", operation: operation, target: target)
                guard self.ownsGeneration(operation), !Task.isCancelled else { return }
                await self.dispatchGenerationEvent("USER_MESSAGE_RENDERED", operation: operation, target: target)
                guard self.ownsGeneration(operation), !Task.isCancelled else { return }
            }
            await self.dispatchGenerationEvent("GENERATION_STARTED", operation: operation, generationType: generationType)
            guard !Task.isCancelled, self.ownsGeneration(operation) else { return }
            let injections: [ScriptPromptInjection]
            do {
                let hub = HelperRuntimeEventHub.shared
                if allowsTemplates {
                    try await hub.emit(store: self, conversationID: conversationID, event: "GENERATION_AFTER_COMMANDS",
                                       arguments: [.string(generationType), .object([:]), .bool(false)], log: log)
                }
                try Task.checkCancellation()
                guard self.ownsGeneration(operation) else { return }
                injections = try await hub.collectPromptInjections(store: self, conversationID: conversationID, log: log)
                log?.recordInjections(injections)
            } catch {
                guard self.ownsGeneration(operation) else { return }
                await self.finishGeneration(operation, state: error is CancellationError ? .stopped : .failed, error: error).value
                return
            }
            guard !Task.isCancelled, self.ownsGeneration(operation) else { return }
            guard var snapshot = self.state.conversations.first(where: { $0.id == conversationID }) else {
                await self.finishGeneration(operation, state: .failed, error: APIClientError.invalidResponse).value
                return
            }
            if let replacingMessageID {
                guard snapshot.messages.last?.id == replacingMessageID else {
                    await self.finishGeneration(operation, state: .stopped, error: CancellationError()).value
                    return
                }
                snapshot.messages.removeLast()
            }
            let templateVariables = PromptTemplateVariables.snapshot(store: self, conversation: snapshot, preset: preset)
            // Let SwiftUI publish the accepted turn while the ordered writer
            // encodes/saves the snapshot. No request starts before durability.
            do { try await self.persistForGeneration() }
            catch {
                guard self.ownsGeneration(operation) else { return }
                await self.finishGeneration(operation, state: .failed, error: error).value
                return
            }
            guard self.ownsGeneration(operation) else { return }
            guard !Task.isCancelled else {
                await self.finishGeneration(operation, state: .stopped, error: CancellationError()).value
                return
            }
            let preparation = Task { [promptBuilder = self.promptBuilder, snapshot] in
                try await promptBuilder.messages(
                    conversation: snapshot, character: character, worldBooks: worldBooks,
                    preset: preset, userName: userName, persona: persona, settings: settings,
                    generationType: generationType,
                    templateVariables: templateVariables, allowsTemplates: allowsTemplates,
                    templateWorldBooks: templateWorldBooks, scriptPrompts: injections,
                    historyTransform: { message, depth in
                        guard message.role != .system else { return message.content }
                        return await operation.regexProcessor.promptText(message.content,
                            placement: message.role == .assistant ? 2 : 1, depth: depth, messageID: message.id)
                    },
                    worldInfoTransform: { content, depth in
                        await operation.regexProcessor.worldInfoText(content, depth: depth)
                    },
                    worldInfoObserver: ChatGenerationLog.worldInfoObserver(for: log)
                )
            }
            self.generationPreparationTasks[operation.id] = preparation
            let messages: [APIChatMessage]
            do { messages = try await preparation.value }
            catch {
                guard self.ownsGeneration(operation) else { return }
                self.generationPreparationTasks[operation.id] = nil
                await self.finishGeneration(operation, state: error is CancellationError ? .stopped : .failed, error: error).value
                return
            }
            guard self.ownsGeneration(operation) else { return }
            self.generationPreparationTasks[operation.id] = nil
            guard !Task.isCancelled else {
                await self.finishGeneration(operation, state: .stopped, error: CancellationError()).value
                return
            }
            if let failure = self.capturedGenerationConnectionFailure(profile: profile, apiKey: key, conversationID: conversationID) {
                await self.finishGeneration(operation, state: .failed, error: APIClientError.invalidConfiguration(failure)).value
                return
            }
            log?.recordPrompts(messages)
            self.updateGenerationPhase(.requesting, operationID: operation.id)
            ChatDiagnostics.record("generation.prompt.messages", count: messages.count)
            ChatDiagnostics.record("generation.prompt.characters", count: messages.reduce(0) { $0 + $1.content.utf16.count })
            let stream = self.apiClient.stream(profile: profile, apiKey: key, messages: messages,
                                              generation: generationParameters, streaming: operation.streamingEnabled,
                                              receivedText: operation.receivedText, log: log)
            await self.consumeGeneration(stream, operation: operation)
        }
        generationTasks[operation.id] = task
        // The operation is registered before an optional early return, so a
        // second trigger observes isGenerating without scheduling another task.
        // Awaiting never ties cancellation to a transient web document or view.
        if waitForCompletion { await task.value }
    }

    /// Freeze and cancel the network immediately. Source regex finalization runs
    /// off the UI actor before the operation becomes available for another send.
    func stopGeneration(conversationID: UUID) {
        guard let operation = generation(for: conversationID) else { return }
        guard operation.finalization.task == nil else { return }
        _ = operation.receivedText.freeze()
        let task = generationTasks[operation.id]
        generationPreparationTasks[operation.id]?.cancel()
        task?.cancel()
        generationTasks[operation.id] = finishGeneration(operation, state: .stopped, error: CancellationError())
    }

    /// Recovery waits for the frozen reply to be saved before taking or replacing
    /// state snapshots. Awaiting does not propagate the caller's cancellation.
    func awaitGenerationFinalization() async {
        let operations = Array(activeGenerations.values) + Array(finishingGenerations.values)
        for operation in operations {
            if let task = operation.finalization.task ?? generationTasks[operation.id] { await task.value }
        }
        for record in Array(scriptGenerationTasks.values) { _ = try? await record.task.value }
    }

    private func consumeGeneration(_ stream: AsyncThrowingStream<APIStreamUpdate, Error>,
                                   operation: ActiveChatGeneration) async {
        do {
            var reachedCompletion = false
            for try await update in stream {
                try Task.checkCancellation()
                guard ownsGeneration(operation) else { return }
                // Some compatible services ignore stream:false. Keep accepting
                // their partial text for Stop, but display only the final reply.
                if operation.streamingEnabled {
                    let visible = operation.streamRegexEnabled
                        ? try await operation.regexProcessor.presentation(receivedText: operation.receivedText)
                        : update
                    try Task.checkCancellation()
                    guard ownsGeneration(operation) else { return }
                    if var draft = generationDraft(for: operation.conversationID), draft.id == operation.id,
                       draft.output != visible.output || draft.thought != visible.thought ||
                        visible.responseModel.map({ $0 != draft.modelName }) == true {
                        if !visible.output.isEmpty || !visible.thought.isEmpty {
                            if draft.phase != .streaming { ChatDiagnostics.record("generation.streaming") }
                            draft.phase = .streaming
                        }
                        draft.output = visible.output
                        draft.thought = visible.thought
                        if let model = visible.responseModel { draft.modelName = model }
                        publishGenerationDraft(draft, operation: operation)
                    }
                }
                // The terminal snapshot also carries accepted text. A bounded
                // transport can replace its pending nonterminal publication, so
                // deliver that final revision before handing the row to archival.
                if update.isComplete {
                    reachedCompletion = true
                    break
                }
            }
            try Task.checkCancellation()
            guard ownsGeneration(operation) else { return }
            // The client requires a protocol terminal marker. Retain this guard
            // for alternate transports rather than treating an early EOF as done.
            guard reachedCompletion else { throw APIStreamingError.interrupted }
            await finishGeneration(operation, state: .completed).value
        } catch {
            guard ownsGeneration(operation) else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                await finishGeneration(operation, state: .stopped, error: CancellationError()).value
            } else {
                await finishGeneration(operation, state: .failed, error: error).value
            }
        }
    }

    private func updateGenerationPhase(_ phase: GenerationPhase, operationID: UUID) {
        guard let operation = activeGenerations.values.first(where: { $0.id == operationID }),
              var draft = generationDraft(for: operation.conversationID), draft.phase != phase else { return }
        ChatDiagnostics.record("generation." + phase.rawValue)
        draft.phase = phase
        publishGenerationDraft(draft, operation: operation)
    }

    /// Freeze synchronously, then apply source rules off the UI actor. Every
    /// terminal path shares this task and commits the matching operation once.
    private func finishGeneration(_ operation: ActiveChatGeneration, state completion: MessageGenerationState,
                                  error: Error? = nil) -> Task<Void, Never> {
        if let task = operation.finalization.task { return task }
        ChatDiagnostics.record("generation.finalizing")
        let received = operation.receivedText.freeze()
        operation.log?.recordReceived(received)
        // Stop/failure/completion never leave a visual typing backlog running
        // while final source rules are computed off the main actor.
        if var draft = generationDraft(for: operation.conversationID), draft.id == operation.id {
            draft.phase = .finalizing
            draft.modelName = received.responseModel ?? operation.requestedModel
            if !operation.streamRegexEnabled {
                draft.output = received.output
                draft.thought = received.thought
            }
            publishGenerationDraft(draft, operation: operation)
        }
        let task = Task { @MainActor [weak self] in
            defer { operation.finalization.task = nil }
            let source = await operation.regexProcessor.sourceText(from: received)
            guard let self, self.ownsGeneration(operation) else { return }
            await self.commitGeneration(operation, state: completion, received: received, source: source, error: error)
        }
        operation.finalization.task = task
        return task
    }

    /// Only this main-actor transaction replaces the live draft, updates the
    /// captured chat, settles connection state and dispatches final events.
    private func commitGeneration(_ operation: ActiveChatGeneration, state completion: MessageGenerationState,
                                  received: APIStreamUpdate, source: GenerationRegexText, error: Error?) async {
        guard ownsGeneration(operation) else { return }
        let pendingVariables = pendingGenerationVariables(conversationID: operation.conversationID).flatMap { pending in
            pending.operationID == operation.id && pending.messageID == (operation.replacingMessageID ?? operation.id)
                && pending.variantID == operation.id ? pending : nil
        }
        finishingGenerations[operation.conversationID] = operation
        activeGenerations[operation.conversationID] = nil
        generationPreparationTasks.removeValue(forKey: operation.id)?.cancel()
        if completion == .failed, let error {
            operation.log?.record(.error, content: GenerationFailure.message(for: error))
        }
        defer {
            chatGenerationLogs.finish(operation.log, state: completion)
            generationBackgroundExecution.end(operationID: operation.id)
            generationTasks[operation.id] = nil
            if finishingGenerations[operation.conversationID]?.id == operation.id { finishingGenerations[operation.conversationID] = nil }
            chatComposer.setSending(isGenerating(conversationID: operation.conversationID), conversationID: operation.conversationID)
            conversationScriptRuntime.endGeneration(conversationID: operation.conversationID, operationID: operation.id)
        }

        var receivedIndex: Int?
        if !received.output.isEmpty || !received.thought.isEmpty || pendingVariables != nil,
           let index = state.conversations.firstIndex(where: { $0.id == operation.conversationID }) {
            // All terminal states apply source exactly once to frozen raw text.
            // Display and prompt rules never change archived message content.
            // Archival belongs to the operation's receiver, even when the
            // transient presentation draft is absent or has not shown its tail.
            var message = ChatMessage(id: operation.id, role: .assistant, content: source.output)
            message.reasoning = source.thought.nonEmpty
            message.generationState = completion
            message.modelName = received.responseModel ?? operation.requestedModel
            message.generationError = completion == .failed ? GenerationFailure.message(for: error ?? APIClientError.invalidResponse) : nil
            message.helperData = pendingVariables?.data
            if source.output.isEmpty, source.thought.isEmpty, pendingVariables != nil {
                message.generationState = completion == .completed ? .stopped : completion
                message.generationError = String(localized: "本次回复没有正文，已保留变量记录。")
            }
            if let replacingID = operation.replacingMessageID {
                if let targetIndex = state.conversations[index].messages.firstIndex(where: { $0.id == replacingID }) {
                    state.conversations[index].messages[targetIndex].appendVariant(message)
                    receivedIndex = targetIndex
                }
            } else {
                state.conversations[index].messages.append(message)
                receivedIndex = state.conversations[index].messages.count - 1
            }
            if receivedIndex != nil {
                operation.log?.addTarget(.init(messageID: operation.replacingMessageID ?? message.id,
                                                variantID: message.activeVariantID, role: .assistant))
                operation.log?.record(.archive, name: ChatMessage.Role.assistant.rawValue,
                    content: JSONValue.object(["content": .string(source.output), "reasoning": .string(source.thought)]).prettyPrintedString())
            }
            if receivedIndex != nil, !source.output.isEmpty || !source.thought.isEmpty {
                state.conversations[index].recordUnreadAssistantReply(message.activeVariantID)
            }
            state.conversations[index].updatedAt = .now
            if receivedIndex != nil { updateConversationPreview(at: index) }
            // Presentation entries already validate content, variant and depth.
            // Finalizing one reply must not discard the rest of the transcript.
        }

        if receivedIndex != nil, pendingVariables != nil { clearPendingGenerationVariables(conversationID: operation.conversationID, operationID: operation.id) }

        switch completion {
        case .completed:
            connections.recordGeneration(profileID: operation.profileID, operationID: operation.connectionOperationID)
            if receivedIndex == nil { setGenerationNotice(String(localized: "本次响应没有正文或可显示的思考过程。"), conversationID: operation.conversationID) }
        case .stopped:
            connections.recordGeneration(profileID: operation.profileID, operationID: operation.connectionOperationID,
                                         error: CancellationError())
        case .failed:
            let failure = error ?? APIClientError.invalidResponse
            connections.recordGeneration(profileID: operation.profileID, operationID: operation.connectionOperationID,
                                         error: failure)
            let detail = GenerationFailure.message(for: failure)
            setGenerationNotice(receivedIndex == nil ? detail : String(localized: "生成中断，已保留收到的部分内容：\n\(detail)"), conversationID: operation.conversationID)
        }

        // Publish lifecycle events only after the reply and provisional variables
        // have committed together. Keep received text in memory on a disk error.
        if isRecovering { return }
        do { try persistContentEdits() }
        catch {
            if let pendingVariables { setPendingGenerationVariables(pendingVariables) }
            setGenerationNotice(String(localized: "回复和变量尚未保存：\(error.localizedDescription)"), conversationID: operation.conversationID)
            HelperSnapshotSession.refreshExisting(store: self, conversationID: operation.conversationID)
            return
        }
        generationBackgroundExecution.clearCheckpoint(operationID: operation.id)
        generationBackgroundExecution.end(operationID: operation.id)

        let archivedState = state
        if receivedIndex != nil {
            let type = operation.generationType
            let target = (messageID: operation.replacingMessageID ?? operation.id, variantID: operation.id)
            await dispatchGenerationEvent(completion == .completed ? "MESSAGE_RECEIVED" : "MESSAGE_UPDATED",
                                          operation: operation, target: target, generationType: type)
            // Native presentation has accepted the saved message. This is the
            // host's display event, independent of a later HTML document ready.
            await dispatchGenerationEvent("CHARACTER_MESSAGE_RENDERED", operation: operation,
                                          target: target, generationType: type)
            if operation.replacingMessageID != nil {
                await dispatchGenerationEvent("MESSAGE_SWIPED", operation: operation, target: target)
            }
        }
        if completion == .stopped {
            await dispatchGenerationEvent("GENERATION_STOPPED", operation: operation)
        }
        let endedTarget = receivedIndex.map { _ in
            (messageID: operation.replacingMessageID ?? operation.id, variantID: operation.id)
        }
        await dispatchGenerationEvent("GENERATION_ENDED", operation: operation, target: endedTarget)
        // The archive transaction already succeeded. Only event-side changes
        // (including native plugin edits) need a second save.
        if state != archivedState { persist() }
    }

    private func dispatchGenerationEvent(_ event: String, operation: ActiveChatGeneration,
                                         target: (messageID: UUID, variantID: UUID)? = nil,
                                         generationType: String? = nil) async {
        guard !isRecovering, generationSource(for: operation.conversationID)?.id == operation.id else { return }
        var indices: [Int] = []
        if let target {
            guard let messages = state.conversations.first(where: { $0.id == operation.conversationID })?.messages,
                  let index = messages.lastIndex(where: { $0.id == target.messageID && $0.activeVariantID == target.variantID }) else { return }
            indices = [index]
        }
        let eventToken = chatGenerationLogs.startRuntime(log: operation.log, conversationID: operation.conversationID)
        defer { chatGenerationLogs.endRuntime(eventToken, conversationID: operation.conversationID) }
        operation.log?.record(.script, name: event, content: JSONValue.object([
            "message_id": target.map { .string($0.messageID.uuidString) } ?? .null,
            "variant_id": target.map { .string($0.variantID.uuidString) } ?? .null,
            "generation_type": generationType.map(JSONValue.string) ?? .null
        ]).prettyPrintedString())
        do {
            try await dispatchPluginEventAndWait(event, conversationID: operation.conversationID,
                                                messageIndices: indices, generationType: generationType, log: operation.log)
        } catch is CancellationError {
            return
        } catch {
            operation.log?.record(.script, name: event, content: ScriptErrorSummary.message(error))
            guard generationSource(for: operation.conversationID)?.id == operation.id else { return }
            reportGenerationScriptFailure(error, conversationID: operation.conversationID)
        }
    }

    private func reportGenerationScriptFailure(_ error: Error, conversationID: UUID) {
        guard !isRecovering else { return }
        let message = ScriptErrorSummary.message(error)
        appendHelperLog(message)
        setGenerationNotice(String(localized: "脚本事件处理失败：\(message)"), conversationID: conversationID)
    }

    /// A killed process cannot restore unreceived text. Recover only the exact
    /// acknowledged variable record; never attach it to a different chat/page.
    @discardableResult
    func recoverHelperGenerationVariables() -> Bool {
        guard !isRecovering else { return false }
        let pendingRecords = allPendingGenerationVariables.filter {
            !isGenerating(conversationID: $0.conversationID)
                && !generationBackgroundExecution.hasPendingCheckpoint(conversationID: $0.conversationID)
        }
        guard !pendingRecords.isEmpty else { return true }
        let previous = state
        for pending in pendingRecords {
            if let chatIndex = state.conversations.firstIndex(where: { $0.id == pending.conversationID }) {
                let previousSource = state.conversations[chatIndex].previewSource
                var recovered = ChatMessage(id: pending.variantID, role: .assistant, content: "")
                recovered.helperData = pending.data
                recovered.generationState = .stopped
                recovered.generationError = String(localized: "上次回复尚未完成，已恢复保存的变量记录。")
                if let messageIndex = state.conversations[chatIndex].messages.firstIndex(where: { $0.id == pending.messageID }) {
                    var message = state.conversations[chatIndex].messages[messageIndex]
                    if message.activeVariantID == pending.variantID {
                        if message.helperData == nil {
                            message.helperData = pending.data
                            if message.variants != nil { message.captureActiveVariant() }
                        }
                    } else if let index = message.variants?.firstIndex(where: { $0.id == pending.variantID }) {
                        if message.variants?[index].helperData == nil { message.variants?[index].helperData = pending.data }
                    } else { message.appendVariant(recovered) }
                    state.conversations[chatIndex].messages[messageIndex] = message
                } else if pending.messageID == pending.variantID {
                    state.conversations[chatIndex].messages.append(recovered)
                }
                state.conversations[chatIndex].updatedAt = .now
                if previousSource != state.conversations[chatIndex].previewSource { updateConversationPreview(at: chatIndex) }
            }
            clearPendingGenerationVariables(conversationID: pending.conversationID, operationID: pending.operationID)
        }
        do { try persistContentEdits(); return true }
        catch {
            state = previous
            statusMessage = String(localized: "恢复变量记录失败，原记录已保留：\(error.localizedDescription)")
            return false
        }
    }
}

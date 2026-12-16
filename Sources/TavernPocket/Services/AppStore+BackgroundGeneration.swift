import Foundation

extension AppStore {
    func performScriptGeneration(profile: APIProfile, apiKey: String, messages: [APIChatMessage],
                                 generation: GenerationParameters?, streaming: Bool, conversationID: UUID,
                                 log: ChatGenerationLog? = nil, onUpdate: @escaping @MainActor (APIStreamUpdate) async throws -> Void) async throws -> String {
        guard !isRecovering, !generationBackgroundExecution.isRestoringCheckpoint,
              !generationBackgroundExecution.hasPendingCheckpoint(conversationID: conversationID) else { throw CancellationError() }
        if let failure = capturedGenerationConnectionFailure(profile: profile, apiKey: apiKey, conversationID: conversationID) {
            throw APIClientError.invalidConfiguration(failure)
        }
        let operationID = UUID()
        let connectionID = connections.beginGeneration(profileID: profile.id)
        let task = Task { @MainActor [apiClient] in
            let received = GenerationReceivedText()
            defer { log?.recordReceived(received.freeze()) }
            var latest: APIStreamUpdate?
            var reachedCompletion = false
            for try await update in apiClient.stream(profile: profile, apiKey: apiKey, messages: messages,
                                                      generation: generation, streaming: streaming,
                                                      receivedText: received, log: log) {
                try Task.checkCancellation()
                if streaming { try await onUpdate(update) }
                latest = update
                if update.isComplete { reachedCompletion = true }
            }
            try Task.checkCancellation()
            guard reachedCompletion else { throw APIStreamingError.interrupted }
            return latest?.text ?? ""
        }
        scriptGenerationTasks[operationID] = ScriptGenerationTaskRecord(conversationID: conversationID, task: task)
        generationBackgroundExecution.begin(operationID: operationID, enabled: runtimeConfiguration.backgroundGenerationEnabled) {
            task.cancel()
        }
        defer {
            scriptGenerationTasks[operationID] = nil
            generationBackgroundExecution.end(operationID: operationID)
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            connections.recordGeneration(profileID: profile.id, operationID: connectionID)
            return result
        } catch {
            connections.recordGeneration(profileID: profile.id, operationID: connectionID, error: error)
            throw error
        }
    }

    func expireBackgroundGeneration(operationID: UUID, conversationID: UUID) {
        guard let operation = generation(for: conversationID), operation.id == operationID else { return }
        let received = operation.receivedText.freeze()
        let variables = pendingGenerationVariables(conversationID: operation.conversationID).flatMap { value in
            value.operationID == operationID ? value : nil
        }
        let checkpoint = InterruptedGenerationCheckpoint(
            operationID: operation.id, conversationID: operation.conversationID,
            replacingMessageID: operation.replacingMessageID,
            modelName: received.responseModel ?? operation.requestedModel,
            output: received.text, thought: received.reasoning, variables: variables,
            regexRules: operation.regexRules.map(\.raw), regexMacros: operation.regexMacros, createdAt: .now)
        do { try generationBackgroundExecution.saveCheckpoint(checkpoint) }
        catch {
            setGenerationNotice(String(localized: "后台回复暂存失败：\(error.localizedDescription)"), conversationID: operation.conversationID)
        }
        stopGeneration(conversationID: operation.conversationID)
    }

    func recoverInterruptedGeneration() async {
        guard !isRecovering, !generationBackgroundExecution.isRestoringCheckpoint else { return }
        let checkpoints: [InterruptedGenerationCheckpoint]
        do { checkpoints = try generationBackgroundExecution.beginCheckpointRestoration() }
        catch {
            statusMessage = String(localized: "无法恢复后台回复，已保留暂存资料：\(error.localizedDescription)")
            return
        }
        guard !checkpoints.isEmpty else { return }
        defer { generationBackgroundExecution.endCheckpointRestoration() }
        let revision = recoveryRevision
        for checkpoint in checkpoints {
            guard !isRecovering, recoveryRevision == revision else { return }
            guard !isGenerating(conversationID: checkpoint.conversationID) else { continue }
            await restoreInterruptedGeneration(checkpoint, recoveryRevision: revision)
        }
    }

    private func restoreInterruptedGeneration(_ checkpoint: InterruptedGenerationCheckpoint, recoveryRevision: UUID) async {
        guard let conversation = state.conversations.first(where: { $0.id == checkpoint.conversationID }) else {
            generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
            return
        }
        let existing = conversation.messages.contains { message in
            message.id == checkpoint.operationID || message.activeVariantID == checkpoint.operationID ||
                message.variants?.contains(where: { $0.id == checkpoint.operationID }) == true
        }
        if existing {
            do {
                try persistContentEdits()
                generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
            } catch {
                setGenerationNotice(String(localized: "后台回复尚未保存：\(error.localizedDescription)"), conversationID: checkpoint.conversationID)
            }
            return
        }
        if let replacingID = checkpoint.replacingMessageID, !conversation.messages.contains(where: { $0.id == replacingID }) {
            generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
            return
        }
        let raw = APIStreamUpdate(text: checkpoint.output, reasoning: checkpoint.thought, isComplete: false,
                                  responseModel: checkpoint.modelName)
        let source = await GenerationRegexProcessor(rules: checkpoint.regexRules, macros: checkpoint.regexMacros).sourceText(from: raw)
        guard !isRecovering, !isGenerating(conversationID: checkpoint.conversationID), recoveryRevision == self.recoveryRevision,
              let chatIndex = state.conversations.firstIndex(where: { $0.id == checkpoint.conversationID }) else { return }
        let variables = pendingGenerationVariables(conversationID: checkpoint.conversationID).flatMap {
            $0.operationID == checkpoint.operationID ? $0 : nil
        } ?? checkpoint.variables
        guard !checkpoint.output.isEmpty || !checkpoint.thought.isEmpty || variables != nil else {
            generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
            return
        }
        var message = ChatMessage(id: checkpoint.operationID, role: .assistant, content: source.output)
        message.reasoning = source.thought.nonEmpty
        message.modelName = checkpoint.modelName
        message.generationState = .stopped
        message.createdAt = checkpoint.createdAt
        message.helperData = variables?.data
        if let replacingID = checkpoint.replacingMessageID {
            guard let messageIndex = state.conversations[chatIndex].messages.firstIndex(where: { $0.id == replacingID }) else {
                generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
                return
            }
            state.conversations[chatIndex].messages[messageIndex].appendVariant(message)
        } else {
            state.conversations[chatIndex].messages.append(message)
        }
        if !source.output.isEmpty || !source.thought.isEmpty {
            state.conversations[chatIndex].recordUnreadAssistantReply(checkpoint.operationID)
        }
        state.conversations[chatIndex].updatedAt = .now
        updateConversationPreview(at: chatIndex)
        clearPendingGenerationVariables(conversationID: checkpoint.conversationID, operationID: checkpoint.operationID)
        do {
            try persistContentEdits()
            generationBackgroundExecution.clearCheckpoint(operationID: checkpoint.operationID)
        } catch {
            setGenerationNotice(String(localized: "后台回复尚未保存：\(error.localizedDescription)"), conversationID: checkpoint.conversationID)
        }
    }
}

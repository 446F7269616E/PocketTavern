import Foundation

/// Moves this app's support folder and user resource folder together.
/// Staging permits rollback if removal fails; source files and photos are untouched.
actor AppRecoveryFiles {
    static let shared = AppRecoveryFiles()
    struct Staged: Sendable {
        struct Directory: Sendable { let original: URL; let staged: URL }
        let directories: [Directory]
        var path: String { directories.map(\.staged.path).joined(separator: "\n") }
    }
    func stage() throws -> Staged? {
        let support = try AppResourcePaths.supportDirectory(create: false)
        let documents = try AppResourcePaths.documentsDirectory(create: false)
        var directories: [Staged.Directory] = []
        do {
            for directory in [support, documents] where FileManager.default.fileExists(atPath: directory.path) {
                let staged = support.deletingLastPathComponent().appendingPathComponent("TavernPocket-Erasing-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.moveItem(at: directory, to: staged)
                directories.append(.init(original: directory, staged: staged))
            }
        } catch {
            try restore(Staged(directories: directories))
            throw error
        }
        return directories.isEmpty ? nil : Staged(directories: directories)
    }
    func restore(_ staged: Staged?) throws {
        guard let staged else { return }
        for directory in staged.directories where FileManager.default.fileExists(atPath: directory.staged.path) {
            guard !FileManager.default.fileExists(atPath: directory.original.path) else { throw CocoaError(.fileWriteFileExists) }
            try FileManager.default.moveItem(at: directory.staged, to: directory.original)
        }
    }
    func remove(_ staged: Staged?) throws {
        guard let staged else { return }
        for directory in staged.directories.reversed() { try FileManager.default.removeItem(at: directory.staged) }
    }
}

extension AppStore {
    /// Restores app preferences and source-defined switches, retaining libraries,
    /// histories, variables, API configurations and their local keys.
    func restoreDefaultSettings() async {
        guard !isRecovering, !isClearingRecycleBin else { return }
        isRecovering = true
        defer { isRecovering = false }
        stopWorkForRecovery()
        await awaitGenerationFinalization()
        generationBackgroundExecution.end()
        await chatComposer.suspendPersistence()
        await chatDraftNotebook.suspendPersistence()
        await ChatBackgroundStore.shared.beginRecovery()
        let original = state
        state.theme = .blue
        state.chatAppearance = ChatAppearance(inheritImported: false)
        state.chatBackground = nil
        state.chatTools = nil
        if var speech = state.speechPlayback {
            speech.mode = .system
            state.speechPlayback = speech
        }
        state.developerMode = nil
        state.advancedDeveloperMode = nil
        state.generationLoggingEnabled = nil
        state.runtimeSettings = TavernHelperConfiguration()
        state.regexEnabledOverrides = [:]; state.scriptEnabledOverrides = [:]; state.hiddenScriptIDs = []
        state.greetingResetCharacterIDs = nil
        state.selectedPresetID = nil; state.selectedPersonaID = nil
        state.selectedWorldBookIDs = []
        state.selectedProfileID = state.profiles.first?.id
        state.userName = "User"
        for index in state.characters.indices {
            state.characters[index].worldBookEntryOverrides = [:]
            state.characters[index].worldBookEntryModeOverrides = [:]
        }
        for index in state.presets.indices { state.presets[index].promptEnabledOverrides = [:] }
        do {
            try saveRecoveryState()
            invalidateMessagePresentation()
            resolvedAppearanceCache = nil
            conversationSessionCache.invalidateAll()
            presetRuntimeSessionCache.invalidateAll()
            conversationScriptRuntime.invalidateAll()
            synchronizeConversationCacheLimit()
            chatAppearanceSerializationCache.reset()
            conversationSelections.removeAll()
            generationNotices.removeAll()
            recoveryRevision = UUID()
            try? await ChatBackgroundStore.shared.clear()
            ExternalServiceConsent.reset()
            ModelServiceConsent.shared.reset()
            statusMessage = nil
        } catch {
            state = original
            statusMessage = String(localized: "恢复设置失败：\(error.localizedDescription)")
        }
        await chatComposer.resumePersistence()
        await chatDraftNotebook.resumePersistence()
        generationBackgroundExecution.setEnabled(runtimeConfiguration.backgroundGenerationEnabled)
        await ChatBackgroundStore.shared.endRecovery()
    }

    /// Called only by the confirmed destructive action in RecoverySettingsView.
    func eraseAllLocalData() async {
        guard !isRecovering, !isClearingRecycleBin else { return }
        isRecovering = true
        defer { isRecovering = false }
        stopWorkForRecovery()
        await awaitGenerationFinalization()
        generationBackgroundExecution.end()
        await chatComposer.suspendPersistence()
        await chatDraftNotebook.suspendPersistence()
        await ChatBackgroundStore.shared.beginRecovery()
        await finishPendingStateWrites()
        var staged: AppRecoveryFiles.Staged?
        var filesErased = false
        do {
            staged = try await AppRecoveryFiles.shared.stage()
            do { try await AppRecoveryFiles.shared.remove(staged) }
            catch {
                // Restore whatever remains if filesystem removal fails.
                try await AppRecoveryFiles.shared.restore(staged)
                staged = nil
                throw error
            }
            staged = nil
            filesErased = true
            resetAfterReplacement()
            state = AppState()
            allowPersistenceAfterRecovery()
            try saveRecoveryState()
            await refreshAfterReplacement()
        } catch {
            let keyNotice = filesErased ? String(localized: "本机 API 密钥已移除。") : ""
            let fileNotice = staged.map { String(localized: "资料暂存位置：\($0.path)") } ?? ""
            statusMessage = String(localized: "删除数据未完成：\(error.localizedDescription)\n\(keyNotice)\(fileNotice)")
        }
        await chatComposer.resumePersistence(erasing: filesErased, save: staged == nil)
        await chatDraftNotebook.resumePersistence(erasing: filesErased, save: staged == nil)
        generationBackgroundExecution.setEnabled(runtimeConfiguration.backgroundGenerationEnabled)
        await ChatBackgroundStore.shared.endRecovery()
    }

    private func resetAfterReplacement() {
        ExternalServiceConsent.reset()
        ModelServiceConsent.shared.reset()
        generationBackgroundExecution.resetAfterErase()
        pluginManager.clearForRecovery()
        helperLogs = []; helperEvents = []; helperEvent = .null; helperEventSequence = 0
        lastScriptResult = nil; manualScriptID = nil; manualScriptConversationID = nil
        resolvedAppearanceCache = nil
        invalidateMessagePresentation()
        conversationSessionCache.invalidateAll()
        presetRuntimeSessionCache.invalidateAll()
        conversationScriptRuntime.invalidateAll()
        chatAppearanceSerializationCache.reset()
        conversationSelections.removeAll()
        generationNotices.removeAll()
    }

    private func refreshAfterReplacement() async {
        synchronizeConversationCacheLimit()
        statusMessage = nil
        await AvatarThumbnailStore.shared.clear()
        await NativeWorldInfoRetriever.shared.clear()
        PluginRegexRuntime.clear()
        recoveryRevision = UUID()
    }

    private func beginBackupOperation() throws {
        guard isLoaded, !isRecovering, !isClearingRecycleBin, !isGenerating,
              scriptGenerationTasks.isEmpty, !pluginManager.isInstalling,
              !generationBackgroundExecution.isRestoringCheckpoint else {
            throw BackupError.busy
        }
        isRecovering = true
    }

    func exportAppData() async throws -> URL {
        try beginBackupOperation()
        let progress = Progress(totalUnitCount: -1)
        backupProgress = progress
        defer {
            backupProgress = nil
            isRecovering = false
        }
        guard !generationBackgroundExecution.hasPendingCheckpoint else { throw BackupError.busy }
        try await chatComposer.saveDrafts()
        await chatDraftNotebook.flush()
        if progress.isCancelled { throw CancellationError() }
        try await saveCurrentSnapshot()
        if progress.isCancelled { throw CancellationError() }
        return try await AppBackup().export(preferences: .current(), progress: progress)
    }

    func importAppData(from url: URL) async throws {
        try beginBackupOperation()
        defer { isRecovering = false }
        let backup = AppBackup()
        let prepared = try await backup.prepare(url)
        stopWorkForRecovery()
        await awaitGenerationFinalization()
        generationBackgroundExecution.end()
        await chatComposer.suspendPersistence()
        await chatDraftNotebook.suspendPersistence()
        await ChatBackgroundStore.shared.beginRecovery()
        await finishPendingStateWrites()
        let installation: BackupInstallation
        do {
            installation = try await backup.install(prepared)
        } catch {
            await backup.discard(prepared)
            await chatComposer.resumePersistence()
            await chatDraftNotebook.resumePersistence()
            await ChatBackgroundStore.shared.endRecovery()
            throw error
        }
        resetAfterReplacement()
        adoptBackup(prepared)
        prepared.preferences.apply()
        pluginManager.load()
        await chatComposer.resumePersistence(erasing: true, restoredDrafts: prepared.drafts)
        await chatDraftNotebook.resumePersistence(erasing: true)
        generationBackgroundExecution.setEnabled(runtimeConfiguration.backgroundGenerationEnabled)
        await ChatBackgroundStore.shared.endRecovery()
        await backup.discard(prepared)
        await refreshAfterReplacement()
        do {
            try await backup.finish(installation)
            statusMessage = pluginManager.lastErrorMessage ?? String(localized: "应用数据已导入")
        } catch {
            statusMessage = String(localized: "应用数据已导入，旧资料清理失败：\(error.localizedDescription)")
        }
    }

    private enum BackupError: LocalizedError {
        case busy
        var errorDescription: String? { String(localized: "请等待生成、下载或恢复完成后再试。") }
    }

    private func stopWorkForRecovery() {
        ModelServiceConsent.shared.endAllPreviews()
        chatGenerationLogs.erase()
        stopAllGenerations()
        for profile in state.profiles { connections.invalidate(profile.id) }
        pluginManager.cancelForRecovery()
        manualScriptID = nil; manualScriptConversationID = nil
        if let id = chatComposer.activeConversationID { chatComposer.deactivate(conversationID: id) }
        for chat in state.conversations { HelperScriptControls.shared(store: self).removeConversation(chat.id) }
    }
}

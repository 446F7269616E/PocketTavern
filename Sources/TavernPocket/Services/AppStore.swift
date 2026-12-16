import Foundation
import Observation

@MainActor
@Observable final class AppStore {
    @ObservationIgnored private var persistence = StatePersistence()
    private let credentials = LocalCredentialStore()
    let importer = SillyTavernImporter()
    @ObservationIgnored let apiClient = APIClient()
    @ObservationIgnored let promptBuilder = PromptBuilder()
    private let scriptRuntime = TavernHelperRuntime()
    let pluginManager = PluginManager()
    let connections = APIConnectionManager()
    let chatComposer = ChatComposerState()
    let chatDraftNotebook = ChatDraftNotebook()
    let chatGenerationLogs = ChatGenerationLogArchive()
    @ObservationIgnored let generationBackgroundExecution = GenerationBackgroundExecution()
    private var canPersistState = true
    @ObservationIgnored private let messagePresentationCache = MessagePresentationCache()
    @ObservationIgnored let conversationSessionCache = ConversationSessionCache()
    @ObservationIgnored let presetRuntimeSessionCache = ConversationSessionCache()
    @ObservationIgnored let conversationScriptRuntime = ConversationScriptRuntimeOwner()
    @ObservationIgnored let chatAppearanceSerializationCache = ChatAppearanceSerializationCache()
    @ObservationIgnored private var messagePluginRevision = -1
    @ObservationIgnored let runtimeScriptProjectionCache = RuntimeScriptProjectionCache()
    @ObservationIgnored var resolvedAppearanceCache: (key: ChatAppearanceCacheKey, value: ChatAppearance)?

    var state = AppState()
    var isLoaded = false
    private(set) var conversationStorageBytes: [UUID: Int64] = [:]
    var recoveryRevision = UUID()
    var isRecovering = false
    var backupProgress: Progress?
    private(set) var isClearingRecycleBin = false
    var activeGenerations: [UUID: ActiveChatGeneration] = [:]
    var finishingGenerations: [UUID: ActiveChatGeneration] = [:]
    @ObservationIgnored var generationTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var scriptGenerationTasks: [UUID: ScriptGenerationTaskRecord] = [:]
    @ObservationIgnored var generationPreparationTasks: [UUID: Task<[APIChatMessage], Error>] = [:]
    @ObservationIgnored var conversationSelections: [UUID: ConversationGenerationSelection] = [:]
    @ObservationIgnored var generationNotices: [UUID: String] = [:]
    var isGenerating: Bool { !activeGenerations.isEmpty || !finishingGenerations.isEmpty }
    var statusMessage: String?
    var lastScriptResult: ScriptRunResult?
    var helperLogs: [RuntimeLogRecord] = []
    var helperEvent: JSONValue = .null
    var helperEventSequence = 0
    var helperEvents: [JSONValue] = []
    var manualScriptID: String?
    var manualScriptConversationID: UUID?

    init() {
        chatComposer.onPersistenceError = { [weak self] message in self?.statusMessage = message }
    }

    var isDeveloperMode: Bool { state.developerMode == true }
    var isAdvancedDeveloperMode: Bool { isDeveloperMode && state.advancedDeveloperMode == true }
    var isGenerationLoggingEnabled: Bool { state.generationLoggingEnabled == true }

    func setDeveloperMode(_ enabled: Bool) {
        guard !isRecovering else { return }
        state.developerMode = enabled
        if !enabled { state.advancedDeveloperMode = nil }
        persist()
    }

    func setAdvancedDeveloperMode(_ enabled: Bool) {
        guard !isRecovering, isDeveloperMode, enabled != isAdvancedDeveloperMode else { return }
        state.advancedDeveloperMode = enabled
        persist()
    }

    func setGenerationLoggingEnabled(_ enabled: Bool) {
        guard !isRecovering, enabled != isGenerationLoggingEnabled else { return }
        state.generationLoggingEnabled = enabled
        if !enabled { chatGenerationLogs.erase() }
        persist()
    }

    func load() {
        guard !isLoaded else { return }
        let isFirstLaunch = AppLaunchPreferences.needsFirstLaunchWelcome()
        do {
            if let saved = try persistence.load() {
                state = saved.state
                conversationStorageBytes = saved.storage.conversationBytes
                if FirstLaunchCharacters.installLegacyAvatars(in: &state) { persist() }
            } else if isFirstLaunch {
                state = FirstLaunchCharacters.makeState()
                for index in state.conversations.indices { updateConversationPreview(at: index) }
                AppLaunchPreferences.scheduleInitialChatSetup()
                persist()
            }
        } catch {
            canPersistState = false
            statusMessage = String(localized: "无法读取已有资料，已保留原存档：\(error.localizedDescription)")
        }
        if state.selectedConversationID == nil { state.selectedConversationID = state.conversations.first?.id }
        var migratedConnections = false
        for index in state.profiles.indices where !state.profiles[index].isEnabled || state.profiles[index].reasoning != nil {
            state.profiles[index].isEnabled = true
            state.profiles[index].reasoning = nil
            migratedConnections = true
        }
        if let current = selectedConversation { state.selectedCharacterID = current.characterID }
        pluginManager.load()
        _ = recoverHelperGenerationVariables()
        if state.runtimeSettings == nil, let migrated = pluginManager.legacyRuntimeConfiguration {
            state.runtimeSettings = migrated
            persist()
        }
        migrateScriptVariableScopes()
        if migratedConnections { persist() }
        synchronizeConversationCacheLimit()
        generationBackgroundExecution.setEnabled(runtimeConfiguration.backgroundGenerationEnabled)
        isLoaded = true
    }

    var theme: AppTheme { state.theme }

    func selectTheme(_ theme: AppTheme) {
        guard state.theme != theme else { return }
        state.theme = theme
        invalidateMessagePresentation()
        persist()
    }

    var runtimeConfiguration: TavernHelperConfiguration {
        var settings = state.runtimeSettings ?? TavernHelperConfiguration()
        if !AppEdition.allowsAuthorCode { settings.runScripts = false }
        if !AppEdition.allowsExternalResources {
            settings.allowExternalResources = false
            settings.hasExternalResourceDecision = false
        }
        return settings
    }

    @discardableResult
    func setRuntimeConfiguration(_ configuration: TavernHelperConfiguration,
                                 externalResourceAccessConfirmed: Bool = false) -> Bool {
        guard !isRecovering else { return false }
        let previous = state.runtimeSettings
        let current = runtimeConfiguration
        var configuration = configuration
        if !AppEdition.allowsAuthorCode { configuration.runScripts = previous?.runScripts ?? true }
        if AppEdition.allowsExternalResources {
            guard !configuration.allowExternalResources || current.allowExternalResources || externalResourceAccessConfirmed else { return false }
            if current.allowExternalResources && !configuration.allowExternalResources { configuration.hasExternalResourceDecision = true }
        } else {
            configuration.allowExternalResources = previous?.allowExternalResources ?? false
            configuration.hasExternalResourceDecision = previous?.hasExternalResourceDecision ?? false
        }
        state.runtimeSettings = configuration
        do { try persistContentEdits() }
        catch {
            state.runtimeSettings = previous
            statusMessage = String(localized: "设置尚未保存：\(error.localizedDescription)")
            return false
        }
        if AppEdition.allowsExternalResources,
           current.allowExternalResources != configuration.allowExternalResources
            || current.hasExternalResourceDecision != configuration.hasExternalResourceDecision {
            HelperExternalResourceConsent.shared.configurationDidChange(store: self)
        }
        synchronizeConversationCacheLimit()
        generationBackgroundExecution.setEnabled(configuration.backgroundGenerationEnabled)
        return true
    }

    func synchronizeConversationCacheLimit() {
        conversationSessionCache.setConversationLimit(runtimeConfiguration.cachedConversationCount)
    }

    @discardableResult
    func markAssistantRepliesRead(conversationID: UUID, replyIDs: Set<UUID>) -> Bool {
        guard !isRecovering, !replyIDs.isEmpty,
              let index = state.conversations.firstIndex(where: { $0.id == conversationID }) else { return false }
        let previous = state.conversations[index].unreadAssistantReplyIDs
        state.conversations[index].markAssistantRepliesRead(replyIDs)
        guard state.conversations[index].unreadAssistantReplyIDs != previous else { return true }
        do { try persistContentEdits(); return true }
        catch {
            state.conversations[index].unreadAssistantReplyIDs = previous
            statusMessage = error.localizedDescription
            return false
        }
    }

    var selectedProfile: APIProfile? {
        if let id = state.selectedProfileID { return state.profiles.first { $0.id == id } }
        if let id = state.selectedConversationID, conversationSelections[id] != nil { return nil }
        return state.profiles.first
    }

    var selectedCharacterID: UUID? { state.selectedCharacterID }
    var selectedPresetID: UUID? { state.selectedPresetID }

    var selectedPreset: ImportedPreset? {
        state.presets.first { $0.id == state.selectedPresetID }
    }

    var selectedCharacter: ImportedCharacter? {
        state.characters.first { $0.id == state.selectedCharacterID }
    }

    var selectedPersona: PlayerPersona? {
        state.personas.first { $0.id == state.selectedPersonaID }
    }

    var effectiveUserName: String {
        selectedPersona?.name ?? state.userName.nonEmpty ?? "User"
    }

    var selectedWorldBooks: [ImportedWorldBook] {
        state.worldBooks.filter { state.selectedWorldBookIDs.contains($0.id) }
    }

    var selectedConversation: Conversation? {
        state.conversations.first { $0.id == state.selectedConversationID }
    }

    var activeScripts: [TavernScript] {
        currentRuntimeScriptProjection().all
    }

    @discardableResult
    func upsertProfile(_ profile: APIProfile, apiKey: String) -> Bool {
        guard !isRecovering else { return false }
        var profile = profile
        profile.isEnabled = true
        profile.reasoning = nil
        profile.name = uniqueProfileName(profile.name, excluding: profile.id)
        guard let url = URL(string: profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            statusMessage = String(localized: "请填写完整的 http 或 https API 地址。")
            return false
        }
        let previousProfile = state.profiles.first { $0.id == profile.id }
        let previousKey: String
        do {
            previousKey = try credentials.value(for: .chat(profile.id)) ?? ""
            try credentials.save(apiKey, for: .chat(profile.id))
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
        if previousProfile?.hasSameConnectionConfiguration(as: profile) != true || previousKey != apiKey {
            connections.invalidate(profile.id)
            resetConversationModels(profileID: profile.id, model: profile.model)
        }
        if let index = state.profiles.firstIndex(where: { $0.id == profile.id }) {
            state.profiles[index] = profile
        } else {
            state.profiles.append(profile)
        }
        if (try? ModelServiceRecipient(profile: profile)).map(ModelServiceConsent.shared.isAllowed) != true {
            ModelServiceConsent.shared.removeSavedGrant(profileID: profile.id)
        }
        state.selectedProfileID = profile.id
        statusMessage = String(localized: "连接已保存，密钥仅保存在此 App 内，可通过“删除全部数据”移除。")
        persist()
        return true
    }

    func uniqueProfileName(_ name: String, excluding id: UUID) -> String {
        ItemNaming.unique(name, existing: state.profiles.filter { $0.id != id }.map(\.name), fallback: String(localized: "API 连接"))
    }

    func selectProfile(_ id: UUID) {
        state.selectedProfileID = id
        persist()
    }

    func apiKey(for profile: APIProfile) -> String {
        (try? credentials.value(for: .chat(profile.id))) ?? ""
    }

    func deleteProfile(_ profile: APIProfile) {
        guard !isRecovering else { return }
        rememberConversationSelection()
        do { try credentials.save(nil, for: .chat(profile.id)) }
        catch {
            statusMessage = error.localizedDescription
            return
        }
        connections.invalidate(profile.id)
        ModelServiceConsent.shared.remove(profileID: profile.id)
        state.profiles.removeAll { $0.id == profile.id }
        if state.selectedProfileID == profile.id { state.selectedProfileID = nil }
        persist()
    }

    func createConversation(greetingID: String? = nil) {
        rememberConversationSelection()
        var conversation = Conversation(characterID: state.selectedCharacterID)
        let existingTitles = state.conversations.filter { $0.characterID == conversation.characterID }.map(\.title)
        conversation.title = ItemNaming.newConversationTitle(existing: existingTitles)
        if let character = selectedCharacter {
            let options = character.greetings
            if let greeting = options.first(where: { $0.id == greetingID }) ?? options.first {
                conversation.selectedGreetingID = greeting.id
                if let message = makeGreetingMessage(greeting, character: character) {
                    conversation.messages.append(message)
                }
            }
        }
        state.conversations.append(conversation)
        if let active = chatComposer.activeConversationID {
            chatComposer.deactivate(conversationID: active)
        }
        state.selectedConversationID = conversation.id
        updateConversationPreview(at: state.conversations.endIndex - 1)
        dispatchPluginEvent("CHAT_CHANGED", conversationID: conversation.id)
        persist()
    }

    func selectConversation(_ id: UUID) {
        guard let conversation = state.conversations.first(where: { $0.id == id }) else { return }
        guard state.selectedConversationID != id || state.selectedCharacterID != conversation.characterID else { return }
        rememberConversationSelection()
        // Revoke input synchronously with selection. Old native/Helper callbacks
        // must not act during the gap before SwiftUI delivers onDisappear.
        if let active = chatComposer.activeConversationID, active != id {
            chatComposer.deactivate(conversationID: active)
        }
        state.selectedConversationID = id
        restoreConversationSelection(id)
        state.selectedCharacterID = conversation.characterID
        if let notice = generationNotices.removeValue(forKey: id) { statusMessage = notice }
        // Navigation is a small preference, not a reason to encode every card,
        // avatar and message synchronously while opening a chat.
        persistence.saveSelection(id)
        dispatchPluginEvent("CHAT_CHANGED", conversationID: id)
    }

    func selectCharacter(_ id: UUID?) {
        if let id { openCharacter(id: id); return }
        state.selectedCharacterID = nil
        if let conversation = state.conversations.filter({ $0.characterID == nil }).max(by: { $0.updatedAt < $1.updatedAt }) {
            selectConversation(conversation.id)
        } else { createConversation() }
        persist()
    }

    func selectPreset(_ id: UUID?) {
        guard id != state.selectedPresetID else { return }
        invalidateMessagePresentation()
        state.selectedPresetID = id
        if let conversationID = state.selectedConversationID { dispatchPluginEvent("PRESET_CHANGED", conversationID: conversationID) }
        persist()
    }

    func updateUserName(_ name: String) {
        state.userName = name
        persist()
    }

    func setPresetPromptEnabled(presetID: UUID, identifier: String, enabled: Bool) {
        guard let original = state.presets.first(where: { $0.id == presetID }) else { return }
        var updated = original
        updated.setPromptEnabled(identifier, enabled: enabled)
        do { try savePresetEdits(updated, replacing: original) }
        catch { statusMessage = String(localized: "保存本地资料失败：\(error.localizedDescription)") }
    }

    func selectPersona(_ id: UUID?) {
        state.selectedPersonaID = id
        persist()
    }

    @discardableResult
    func savePersona(_ original: PlayerPersona?, name: String, description: String) -> Bool {
        guard !isRecovering else { return false }
        guard original != nil || isAdvancedDeveloperMode else {
            statusMessage = ContentEditingError.advancedDeveloperModeRequired.localizedDescription
            return false
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        var persona = original ?? PlayerPersona(name: name, description: description, raw: .object([:]))
        let index = original.flatMap { original in state.personas.firstIndex { $0.id == original.id } }
        if let original {
            guard let index, state.personas[index] == original else {
                statusMessage = ContentEditingError.changed.localizedDescription
                return false
            }
        }
        persona.name = ItemNaming.unique(name, existing: state.personas.filter { $0.id != persona.id }.map(\.name),
                                         fallback: String(localized: "人设卡"))
        persona.description = description
        let previous = state.personas
        let previousSelection = state.selectedPersonaID
        if let index { state.personas[index] = persona }
        else { state.personas.append(persona) }
        state.selectedPersonaID = persona.id
        do {
            try persistContentEdits(requiringResource: original.map { .init(kind: .personas, id: $0.id) })
            return true
        } catch {
            state.personas = previous
            state.selectedPersonaID = previousSelection
            statusMessage = String(localized: "保存本地资料失败：\(error.localizedDescription)")
            return false
        }
    }

    func deletePersona(_ persona: PlayerPersona) {
        guard !isRecovering, let current = state.personas.first(where: { $0.id == persona.id }) else { return }
        let previous = state
        state.personas.removeAll { $0.id == persona.id }
        if state.selectedPersonaID == persona.id { state.selectedPersonaID = nil }
        do { try moveToRecycleBin([.init(resourceID: current.id, kind: .personas, title: current.name)], previous: previous) }
        catch { state = previous; statusMessage = error.localizedDescription }
    }

    func toggleWorldBook(_ book: ImportedWorldBook) {
        if state.selectedWorldBookIDs.contains(book.id) {
            state.selectedWorldBookIDs.remove(book.id)
        } else {
            state.selectedWorldBookIDs.insert(book.id)
        }
        persist()
    }

    func submit(_ text: String, conversationID: UUID? = nil, onAccepted: (() -> Void)? = nil) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasPrefix("/") {
            guard let id = conversationID ?? state.selectedConversationID else { return }
            let notice: String
            do { notice = try await executeHelperSlash(trimmed, context: .init(conversationID: id), onAccepted: onAccepted) }
            catch { notice = error.localizedDescription }
            if !notice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               state.conversations.contains(where: { $0.id == id }) {
                setGenerationNotice(notice, conversationID: id)
            }
            return
        }
        guard let id = conversationID ?? state.selectedConversationID, !isGenerating(conversationID: id) else { return }
        await generateReply(to: trimmed, conversationID: id, onAccepted: onAccepted)
    }

    func runScript(_ script: TavernScript) {
        guard AppEdition.allowsAuthorCode, allowsLoadedPluginScript(script), let conversation = selectedConversation else { return }
        let result = scriptRuntime.execute(script: script, variables: conversation.variables)
        lastScriptResult = result
        mutateSelectedConversation { conversation in
            conversation.variables = result.variables
            for message in result.queuedUserMessages {
                conversation.messages.append(ChatMessage(role: .user, content: message))
            }
        }
        statusMessage = result.summary
        persist()
    }

    func runSlash(_ command: String, conversationID: UUID?) throws -> String {
        guard let id = conversationID ?? state.selectedConversationID,
              let conversation = state.conversations.first(where: { $0.id == id }) else { throw HelperSlashPipeline.error(String(localized: "没有可用对话。")) }
        if let result = try runNativeHelperSlash(command, conversationID: conversation.id) { return result }
        let character = state.characters.first { $0.id == conversation.characterID }
        let pluginResult = pluginManager.executeSlash(command, conversation: conversation, character: character, userName: effectiveUserName)
        if pluginResult.handled {
            applyPluginResult(pluginResult, conversationID: conversation.id)
            if let error = pluginResult.error { throw HelperSlashPipeline.error(error) }
            return String(localized: "命令已运行。")
        }
        if let error = pluginResult.error { throw HelperSlashPipeline.error(error) }
        let transient = ScriptBridgeState(variables: conversation.variables)
        var rejection: String?
        let result = TavernHelperRuntime.executeSlash(command, state: transient, onRejected: { rejection = $0 })
        if let rejection { throw HelperSlashPipeline.error(rejection) }
        mutateConversation(id: conversation.id) { current in
            current.variables = transient.variables
            current.messages += transient.queuedUserMessages.map { ChatMessage(role: .user, content: $0) }
        }
        return result
    }

    func mutateSelectedConversation(_ change: (inout Conversation) -> Void) {
        guard let id = state.selectedConversationID else { return }
        mutateConversation(id: id, change)
    }

    func mutateConversation(id: UUID, _ change: (inout Conversation) -> Void) {
        guard let index = state.conversations.firstIndex(where: { $0.id == id }) else { return }
        let previousSource = state.conversations[index].previewSource
        change(&state.conversations[index])
        state.conversations[index].updatedAt = .now
        if previousSource != state.conversations[index].previewSource { updateConversationPreview(at: index) }
    }

    func refreshConversationPreviewOnEntry(id: UUID) {
        guard canPersistState, !isRecovering, state.selectedConversationID == id,
              let index = state.conversations.firstIndex(where: { $0.id == id }),
              updateConversationPreview(at: index) else { return }
        let revision = recoveryRevision
        let chat = state.conversations[index]
        persistence.enqueuePreviewSave(for: chat) { [weak self] result in
            Task { @MainActor in
                guard let self, self.recoveryRevision == revision, !self.isRecovering,
                      let current = self.state.conversations.first(where: { $0.id == id }),
                      current.updatedAt == chat.updatedAt, current.listPreview == chat.listPreview else { return }
                switch result {
                case .success(let bytes):
                    if let bytes, self.conversationStorageBytes[id] != bytes { self.conversationStorageBytes[id] = bytes }
                case .failure(let error):
                    self.statusMessage = String(localized: "保存本地资料失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// Native message actions follow the same save-before-notify rule as Helper
    /// writes, so an MVU listener cannot observe a failed edit as a saved record.
    @discardableResult
    func commitConversationChange(id: UUID, _ change: (inout Conversation) -> Void) -> Bool {
        guard !isRecovering, let index = state.conversations.firstIndex(where: { $0.id == id }) else { return false }
        let previous = state.conversations[index]
        mutateConversation(id: id, change)
        do { try persistContentEdits(); return true }
        catch {
            state.conversations[index] = previous
            statusMessage = String(localized: "聊天和变量保存失败，已保留原记录：\(error.localizedDescription)")
            return false
        }
    }

    func dispatchPluginEvent(_ event: String, conversationID: UUID, messageIndices: [Int]? = nil,
                             generationType: String? = nil, log: ChatGenerationLog? = nil,
                             enqueueDelivery: Bool = true) {
        helperEventSequence += 1
        let conversation = state.conversations.first { $0.id == conversationID }
        let indices = messageIndices ?? [max(0, (conversation?.messages.count ?? 1) - 1)]
        let targets: [JSONValue] = indices.compactMap { index in
            guard let messages = conversation?.messages, messages.indices.contains(index) else { return nil }
            let message = messages[index]
            return .object(["message_id": .number(Double(index)), "uuid": .string(message.id.uuidString),
                            "variant_uuid": .string(message.activeVariantID.uuidString)])
        }
        var fields: [String: JSONValue] = [
            "sequence": .number(Double(helperEventSequence)), "name": .string(event),
            "conversationID": .string(conversationID.uuidString),
            "messageIndices": .array(indices.map { .number(Double($0)) }),
            "messageTargets": .array(targets),
            "generationType": generationType.map(JSONValue.string) ?? .null
        ]
        // Start and stop have no public message argument. A deferred swipe
        // still belongs to one specific version of the existing row.
        if event == "GENERATION_STARTED" || event == "GENERATION_STOPPED",
           let operation = generationSource(for: conversationID), let rowID = operation.replacingMessageID,
           let row = conversation?.messages.last, row.id == rowID {
            let version = event == "GENERATION_STARTED" ? operation.id : row.activeVariantID
            fields["replyTarget"] = .object(["uuid": .string(rowID.uuidString),
                                             "variant_uuid": .string(version.uuidString)])
        }
        helperEvent = .object(fields)
        helperEvents.append(helperEvent)
        if helperEvents.count > 200 { helperEvents.removeFirst(helperEvents.count - 200) }
        guard let conversation else { return }
        let character = state.characters.first { $0.id == conversation.characterID }
        let result = pluginManager.dispatch(event: event, conversation: conversation, character: character,
                                            userName: generationSource(for: conversationID)?.userName ?? userName(for: conversationID),
                                            log: log)
        if result.handled { applyPluginResult(result, conversationID: conversationID) }
        else if let error = result.error { setGenerationNotice(error, conversationID: conversationID) }
        // A script listener must see this event's committed message before it
        // runs, even while a sheet prevents the chat view from reconfiguring.
        HelperSnapshotSession.refreshExisting(store: self, conversationID: conversationID)
        if enqueueDelivery { conversationScriptRuntime.enqueueEventDelivery(store: self, conversationID: conversationID) }
    }

    private func applyPluginResult(_ result: PluginRuntimeResult, conversationID: UUID) {
        mutateConversation(id: conversationID) { conversation in
            conversation.messages = result.messages
            conversation.variables = result.variables
        }
        if let error = result.error { setGenerationNotice(error, conversationID: conversationID) }
    }

    func invalidateMessagePresentation() { messagePresentationCache.removeAll() }

    func presentation(for message: ChatMessage, characterID: UUID?, depth suppliedDepth: Int? = nil,
                      conversationID: UUID? = nil) -> MessagePresentation {
        let revision = pluginManager.presentationRevision
        if messagePluginRevision != revision {
            messagePresentationCache.removeAll()
            messagePluginRevision = revision
        }
        let context = regexDisplayContext(for: message.id, characterID: characterID, conversationID: conversationID)
        let depth = suppliedDepth ?? regexDepth(for: message.id, conversationID: context.conversationID)
        func displayLog() -> ChatGenerationLog? {
            guard isGenerationLoggingEnabled, let id = context.conversationID else { return nil }
            return chatGenerationLogs.displayLog(in: id, for: message)
        }
        let preset = context.conversationID.flatMap { sourcePreset(for: $0) }
        return messagePresentationCache.value(message: message, conversationID: context.conversationID,
                                              characterID: context.character?.id, presetID: preset?.id,
                                              presetRegex: preset?.raw.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [],
                                              macros: context.macros,
                                              depth: depth, appearance: chatAppearance, accent: theme.accent,
                                              allowsNativeHTML: runtimeConfiguration.htmlEnabled,
                                              renderMarkdown: runtimeConfiguration.markdownEnabled,
                                              renderCodeBlocks: runtimeConfiguration.renderingPolicy(isModelMessage: message.role == .assistant).renderCodeBlocks) {
            regexDisplayText(for: message, characterID: context.character?.id, depth: depth,
                             conversationID: context.conversationID, log: displayLog())
        } transformReasoning: {
            regexDisplayReasoning(for: message, characterID: context.character?.id, depth: depth,
                                  conversationID: context.conversationID, log: displayLog())
        }
    }

    func messageRenderingPolicy(for message: ChatMessage, characterID: UUID?, conversationID: UUID? = nil) -> MessageRenderingPolicy {
        let hasHTMLDisplayTransform = message.role != .assistant && message.role != .system
            && presentation(for: message, characterID: characterID, conversationID: conversationID).hasHTMLDisplayTransform
        return runtimeConfiguration.renderingPolicy(isModelMessage: message.role == .assistant,
                                                    hasHTMLDisplayTransform: hasHTMLDisplayTransform)
    }

    func messageRenderingPolicy(context: HelperRuntimeContext) -> MessageRenderingPolicy {
        guard let conversation = state.conversations.first(where: { $0.id == context.conversationID }),
              let message = conversation.messages.first(where: { $0.id == context.messageID }),
              context.messageVariantID == nil || message.activeVariantID == context.messageVariantID else {
            return MessageRenderingPolicy(renderCodeBlocks: runtimeConfiguration.htmlEnabled, scriptsEnabled: false,
                                          renderMarkdown: runtimeConfiguration.markdownEnabled)
        }
        return messageRenderingPolicy(for: message, characterID: conversation.characterID, conversationID: conversation.id)
    }

    func displayText(for message: ChatMessage, characterID: UUID? = nil, conversationID: UUID? = nil) -> String {
        regexDisplayText(for: message, characterID: characterID, conversationID: conversationID)
    }

    func finishPendingStateWrites() async { await persistence.finishPendingWrites() }

    func adoptBackup(_ prepared: AppBackup.Prepared) {
        persistence = prepared.writer
        state = prepared.loaded.state
        conversationStorageBytes = prepared.loaded.storage.conversationBytes
        persistence.saveSelection(state.selectedConversationID)
        canPersistState = true
    }

    func allowPersistenceAfterRecovery() {
        persistence.resetAfterErasing()
        conversationStorageBytes = [:]
        canPersistState = true
    }
    func saveRecoveryState(requiringResource resource: StoredResourceID? = nil) throws {
        guard canPersistState else { throw CocoaError(.fileReadCorruptFile) }
        applyPersistenceResult(try persistence.save(state, requiringResource: resource))
    }

    func persistContentEdits(requiringResource resource: StoredResourceID? = nil) throws {
        guard !isRecovering else { throw CancellationError() }
        try saveRecoveryState(requiringResource: resource)
    }

    func moveToRecycleBin(_ items: [RecycleBinItem], previous: AppState) throws {
        guard !isRecovering, !isClearingRecycleBin, canPersistState else { throw ContentEditingError.unavailable }
        applyPersistenceResult(try persistence.moveToRecycleBin(items, from: previous, saving: state))
    }

    func recycleChatBackground() {
        guard !isRecovering, !isClearingRecycleBin, canPersistState, let background = state.chatBackground else { return }
        var next = state
        next.chatBackground = nil
        do {
            let result = try persistence.recycleBackground(background, saving: next)
            state = next
            applyPersistenceResult(result)
        } catch { statusMessage = error.localizedDescription }
    }

    func recycleBinSnapshot() async throws -> RecycleBinSnapshot {
        try await persistence.recycleBinSnapshot()
    }

    func restoreDeletedResource(_ item: RecycleBinItem) async throws {
        guard !isRecovering, !isClearingRecycleBin else { throw ContentEditingError.unavailable }
        switch item.kind {
        case .notes:
            try await chatDraftNotebook.restoreFromRecycleBin(item)
        case .plugins:
            try pluginManager.restoreFromRecycleBin(item)
        default:
            guard canPersistState else { throw ContentEditingError.unavailable }
            let restored = try persistence.restoreFromRecycleBin(item, to: state)
            state = restored.state
            applyPersistenceResult(restored.storage)
        }
        resolvedAppearanceCache = nil
        invalidateMessagePresentation()
    }

    func clearRecycleBin() async throws {
        guard !isRecovering, !isClearingRecycleBin else { throw ContentEditingError.unavailable }
        isClearingRecycleBin = true
        defer { isClearingRecycleBin = false }
        await chatDraftNotebook.suspendPersistence()
        do {
            let purgedChatIDs = try await persistence.clearRecycleBin()
            for id in purgedChatIDs { chatComposer.removeDraft(conversationID: id) }
            if !purgedChatIDs.isEmpty { await chatComposer.flushDrafts() }
            await chatDraftNotebook.resumePersistence()
        } catch {
            await chatDraftNotebook.resumePersistence()
            throw error
        }
    }

    /// Submit the immutable snapshot to the same ordered writer used by the
    /// synchronous transactions. Encoding and atomic IO do not block the UI.
    func persistForGeneration() async throws {
        guard !isRecovering else { throw CancellationError() }
        try await saveCurrentSnapshot()
    }

    func saveCurrentSnapshot() async throws {
        guard canPersistState else { throw CocoaError(.fileReadCorruptFile) }
        // Enqueue synchronously before yielding MainActor. A newer synchronous
        // transaction must never overtake this older captured snapshot.
        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<StatePersistenceResult, Error>) in
            persistence.enqueueSave(state) { continuation.resume(with: $0) }
        }
        applyPersistenceResult(result)
    }

    func persist() {
        guard !isRecovering else { return }
        guard canPersistState else {
            statusMessage = String(localized: "原存档读取失败，本次更改暂未写入，以保留已有资料。")
            return
        }
        do { applyPersistenceResult(try persistence.save(state)) }
        catch { statusMessage = String(localized: "保存本地资料失败：\(error.localizedDescription)") }
    }

    func refreshExternalResourceChanges() async {
        guard isLoaded, !isRecovering, canPersistState else { return }
        let revision = recoveryRevision
        do {
            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<StatePersistenceResult, Error>) in
                persistence.enqueueRefresh { continuation.resume(with: $0) }
            }
            guard !isRecovering, recoveryRevision == revision else { return }
            if applyPersistenceResult(result) { persist() }
            let previousPluginRevision = pluginManager.presentationRevision
            pluginManager.refreshExternalResources()
            if pluginManager.presentationRevision != previousPluginRevision {
                conversationSessionCache.invalidateAll()
                presetRuntimeSessionCache.invalidateAll()
                conversationScriptRuntime.invalidateAll()
                invalidateMessagePresentation()
            }
        } catch {
            statusMessage = String(localized: "无法更新本地资源：\(error.localizedDescription)")
        }
    }

    @discardableResult
    private func applyPersistenceResult(_ result: StatePersistenceResult) -> Bool {
        if conversationStorageBytes != result.conversationBytes { conversationStorageBytes = result.conversationBytes }
        guard !result.removed.isEmpty else { return false }
        let affected = !Set(state.conversations.map(\.id)).isDisjoint(with: result.removed.ids(.conversations))
            || !Set(state.characters.map(\.id)).isDisjoint(with: result.removed.ids(.characters))
            || !Set(state.characterDrafts.map(\.id)).isDisjoint(with: result.removed.ids(.characterDrafts))
            || !Set(state.presets.map(\.id)).isDisjoint(with: result.removed.ids(.presets))
            || !Set(state.worldBooks.map(\.id)).isDisjoint(with: result.removed.ids(.worldBooks))
            || !Set(state.personas.map(\.id)).isDisjoint(with: result.removed.ids(.personas))
            || (state.importedTheme != nil && !result.removed.ids(.theme).isEmpty)
        guard affected else { return false }
        let previousChatIDs = Set(state.conversations.map(\.id))
        let removedChats = result.removed.apply(to: &state)
        finishConversationRemoval(ids: removedChats.intersection(previousChatIDs))
        resolvedAppearanceCache = nil
        presetRuntimeSessionCache.invalidateAll()
        conversationScriptRuntime.invalidateAll()
        invalidateMessagePresentation()
        return true
    }
}

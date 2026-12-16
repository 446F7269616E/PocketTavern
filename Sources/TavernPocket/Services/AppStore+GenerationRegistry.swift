import Foundation

nonisolated struct ConversationGenerationSelection {
    var profileID: UUID?
    var model: String?
    let presetID: UUID?
    let personaID: UUID?
    let worldBookIDs: Set<UUID>
}

@MainActor struct ScriptGenerationTaskRecord {
    let conversationID: UUID
    let task: Task<String, Error>
}

extension AppStore {
    func generation(for conversationID: UUID) -> ActiveChatGeneration? {
        activeGenerations[conversationID]
    }

    func generationSource(for conversationID: UUID) -> ActiveChatGeneration? {
        activeGenerations[conversationID] ?? finishingGenerations[conversationID]
    }

    func sourcePreset(for conversationID: UUID) -> ImportedPreset? {
        if let operation = generationSource(for: conversationID) { return operation.preset }
        return preset(for: conversationID)
    }

    func sourcePersona(for conversationID: UUID) -> PlayerPersona? {
        if let operation = generationSource(for: conversationID) { return operation.persona }
        return persona(for: conversationID)
    }

    func generationDraft(for conversationID: UUID) -> GenerationDraft? {
        generation(for: conversationID)?.streamSession.draft
    }

    func isGenerating(conversationID: UUID) -> Bool {
        activeGenerations[conversationID] != nil || finishingGenerations[conversationID] != nil
    }

    func ownsGeneration(_ operation: ActiveChatGeneration) -> Bool {
        activeGenerations[operation.conversationID]?.id == operation.id
    }

    func publishGenerationDraft(_ draft: GenerationDraft, operation: ActiveChatGeneration) {
        guard ownsGeneration(operation), draft.id == operation.id else { return }
        operation.streamSession.publish(draft)
    }

    func stopAllGenerations() {
        for id in Array(activeGenerations.keys) { stopGeneration(conversationID: id) }
        for task in generationPreparationTasks.values { task.cancel() }
        for record in scriptGenerationTasks.values { record.task.cancel() }
    }

    func cancelScriptGenerations(conversationID: UUID) {
        for record in scriptGenerationTasks.values where record.conversationID == conversationID { record.task.cancel() }
    }

    func setGenerationNotice(_ message: String?, conversationID: UUID) {
        if state.selectedConversationID == conversationID { statusMessage = message }
        else { generationNotices[conversationID] = message }
    }

    func rememberConversationSelection() {
        guard let id = state.selectedConversationID else { return }
        conversationSelections[id] = ConversationGenerationSelection(
            profileID: selectedProfile?.id, model: selectedProfile?.model,
            presetID: state.selectedPresetID, personaID: state.selectedPersonaID,
            worldBookIDs: state.selectedWorldBookIDs)
    }

    func restoreConversationSelection(_ conversationID: UUID) {
        guard let choice = conversationSelections[conversationID] else { return }
        state.selectedProfileID = choice.profileID
        if let index = state.profiles.firstIndex(where: { $0.id == choice.profileID }) {
            state.selectedProfileID = state.profiles[index].id
            if let model = choice.model { state.profiles[index].model = model }
        }
        state.selectedPresetID = choice.presetID.flatMap { id in state.presets.contains(where: { $0.id == id }) ? id : nil }
        state.selectedPersonaID = choice.personaID.flatMap { id in state.personas.contains(where: { $0.id == id }) ? id : nil }
        state.selectedWorldBookIDs = choice.worldBookIDs.intersection(Set(state.worldBooks.map(\.id)))
    }

    func resetConversationModels(profileID: UUID, model: String) {
        for id in Array(conversationSelections.keys) where conversationSelections[id]?.profileID == profileID {
            conversationSelections[id]?.model = model
        }
    }

    func profile(for conversationID: UUID) -> APIProfile? {
        guard state.selectedConversationID != conversationID, let choice = conversationSelections[conversationID] else { return selectedProfile }
        guard var profile = state.profiles.first(where: { $0.id == choice.profileID }) else { return nil }
        if let model = choice.model { profile.model = model }
        return profile
    }

    func preset(for conversationID: UUID) -> ImportedPreset? {
        guard state.selectedConversationID != conversationID, let choice = conversationSelections[conversationID] else { return selectedPreset }
        return state.presets.first { $0.id == choice.presetID }
    }

    func persona(for conversationID: UUID) -> PlayerPersona? {
        guard state.selectedConversationID != conversationID, let choice = conversationSelections[conversationID] else { return selectedPersona }
        return state.personas.first { $0.id == choice.personaID }
    }

    func worldBooks(for conversationID: UUID) -> [ImportedWorldBook] {
        let global = globalWorldBooks(for: conversationID)
        guard let characterID = state.conversations.first(where: { $0.id == conversationID })?.characterID,
              let linked = state.characters.first(where: { $0.id == characterID })?.linkedWorldBookIDs,
              !linked.isEmpty else { return global }
        let byID = Dictionary(state.worldBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<UUID>()
        let attached = linked.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
        return attached + global.filter { !seen.contains($0.id) }
    }

    func globalWorldBooks(for conversationID: UUID) -> [ImportedWorldBook] {
        guard state.selectedConversationID != conversationID, let choice = conversationSelections[conversationID] else { return selectedWorldBooks }
        return state.worldBooks.filter { choice.worldBookIDs.contains($0.id) }
    }

    func userName(for conversationID: UUID) -> String {
        persona(for: conversationID)?.name ?? state.userName.nonEmpty ?? "User"
    }
}

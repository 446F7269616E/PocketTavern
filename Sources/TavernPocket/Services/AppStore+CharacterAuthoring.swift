import Foundation

extension AppStore {
    func characterAuthoringSession(for target: CharacterCardAuthoringTarget) throws -> CharacterCardAuthoringSession {
        try requireCharacterAuthoring()
        guard let character = authoringCharacters(at: target.location).first(where: { $0.id == target.id }) else {
            throw ContentEditingError.unavailable
        }
        return .init(target: target, expected: character, recoveryID: recoveryRevision)
    }

    func createCharacterDraft() throws -> CharacterCardAuthoringTarget {
        try requireCharacterAuthoring()
        guard isAdvancedDeveloperMode else { throw ContentEditingError.advancedDeveloperModeRequired }
        let character = CharacterCardAuthoringContent.blank()
        let previous = state
        state.characterDrafts.append(character)
        do { try persistContentEdits() }
        catch { state = previous; throw error }
        return .init(id: character.id, location: .draft)
    }

    func saveCharacterAuthoring(_ session: CharacterCardAuthoringSession,
                                content: CharacterCardAuthoringContent, publish: Bool = false) throws -> CharacterCardAuthoringSession {
        try requireCharacterAuthoring()
        guard session.recoveryID == recoveryRevision else { throw ContentEditingError.changed }
        let target = session.target
        let characters = authoringCharacters(at: target.location)
        guard let index = characters.firstIndex(where: { $0.id == target.id }) else { throw ContentEditingError.unavailable }
        let current = characters[index]
        guard current.raw == session.expected.raw, current.name == session.expected.name,
              current.avatarData == session.expected.avatarData else { throw ContentEditingError.changed }
        guard content.card.id == current.id, !publish || target.location == .draft else { throw ContentEditingError.unavailable }
        if !isAdvancedDeveloperMode, publish || AuthoredContentChanges.addsCharacterContent(to: content, from: current) {
            throw ContentEditingError.advancedDeveloperModeRequired
        }

        let promotesToLibrary = publish || target.location == .library
        var content = content
        if content.name != current.name || publish {
            content.name = content.name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if promotesToLibrary {
            guard !content.name.isEmpty else {
                throw ContentEditingError.invalid(String(localized: "请填写角色名称后保存。"))
            }
            guard !state.characters.contains(where: { $0.id != current.id && $0.name == content.name }) else {
                throw ContentEditingError.invalid(String(localized: "已有同名角色卡，请更换名称。"))
            }
        }
        guard try JSONEncoder().encode(content.card.raw).count <= 32 * 1_024 * 1_024 else {
            throw ContentEditingError.invalid(String(localized: "内容超过 32 MB，请缩小后再保存。"))
        }
        var updated = current
        updated.name = content.name
        updated.raw = content.card.raw
        updated.avatarData = content.card.avatarData
        let previous = state
        if target.location == .library {
            if current.worldBookEntries != updated.worldBookEntries || !content.preservesWorldBookOverrides {
                reconcileWorldBookOverrides(previous: current, next: &updated, preservesOverrides: content.preservesWorldBookOverrides)
            }
            reconcileCharacterRegexOverrides(previous: current, next: updated)
        }

        if publish {
            guard !state.characters.contains(where: { $0.id == updated.id }) else { throw ContentEditingError.changed }
            state.characterDrafts.remove(at: index)
            state.characters.append(updated)
        } else if target.location == .draft {
            state.characterDrafts[index] = updated
        } else {
            state.characters[index] = updated
        }

        let resource = StoredResourceID(kind: target.location.resourceKind, id: target.id)
        do { try persistContentEdits(requiringResource: resource) }
        catch { state = previous; throw error }
        if promotesToLibrary { invalidateMessagePresentation() }
        return .init(target: .init(id: updated.id, location: promotesToLibrary ? .library : .draft),
                     expected: updated, recoveryID: recoveryRevision)
    }

    func deleteCharacterDraft(_ session: CharacterCardAuthoringSession) throws {
        try requireCharacterAuthoring()
        let target = session.target
        guard target.location == .draft, session.recoveryID == recoveryRevision else { throw ContentEditingError.changed }
        guard let index = state.characterDrafts.firstIndex(where: { $0.id == target.id }) else { throw ContentEditingError.unavailable }
        guard state.characterDrafts[index] == session.expected else { throw ContentEditingError.changed }
        let previous = state
        state.characterDrafts.remove(at: index)
        do { try moveToRecycleBin([.init(resourceID: target.id, kind: .characterDrafts, title: session.expected.authoringDisplayName)], previous: previous) }
        catch { state = previous; throw error }
    }

    private func requireCharacterAuthoring() throws {
        guard isDeveloperMode else { throw ContentEditingError.developerModeRequired }
        guard !isRecovering else { throw ContentEditingError.changed }
    }

    private func authoringCharacters(at location: CharacterCardAuthoringLocation) -> [ImportedCharacter] {
        location == .draft ? state.characterDrafts : state.characters
    }

    private func reconcileCharacterRegexOverrides(previous: ImportedCharacter, next: ImportedCharacter) {
        let path = ["extensions", "regex_scripts"]
        let old = previous.data.value(at: path)?.arrayValue ?? []
        let new = next.data.value(at: path)?.arrayValue ?? []
        guard old != new else { return }
        let prefix = "character:\(previous.id.uuidString)"
        let newRules = Dictionary(uniqueKeysWithValues: EmbeddedRegexProjection.entries(in: new, prefix: prefix).map { ($0.id, $0.raw) })
        for rule in EmbeddedRegexProjection.entries(in: old, prefix: prefix) {
            if newRules[rule.id] == nil || newRules[rule.id]?["disabled"]?.boolValue != rule.raw["disabled"]?.boolValue {
                state.regexEnabledOverrides[rule.id] = nil
            }
        }
    }

    private func reconcileWorldBookOverrides(previous: ImportedCharacter, next: inout ImportedCharacter,
                                             preservesOverrides: Bool) {
        guard preservesOverrides else {
            next.worldBookEntryOverrides = [:]
            next.worldBookEntryModeOverrides = [:]
            return
        }
        let old = Dictionary(uniqueKeysWithValues: previous.worldBookEntries.map { ($0.id, $0) })
        let new = Dictionary(uniqueKeysWithValues: next.worldBookEntries.map { ($0.id, $0) })
        next.worldBookEntryOverrides = next.worldBookEntryOverrides.filter { id, _ in
            new[id] != nil && new[id]?.enabled == old[id]?.enabled
        }
        next.worldBookEntryModeOverrides = next.worldBookEntryModeOverrides.filter { id, _ in
            new[id] != nil && new[id]?.activationMode == old[id]?.activationMode
        }
    }
}

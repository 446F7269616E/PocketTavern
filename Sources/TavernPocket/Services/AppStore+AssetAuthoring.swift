import Foundation

extension AppStore {
    func savePresetEdits(_ updated: ImportedPreset, replacing original: ImportedPreset) throws {
        guard updated != original else { return }
        guard let index = state.presets.firstIndex(where: { $0.id == original.id }) else { throw ContentEditingError.unavailable }
        guard updated.id == original.id, state.presets[index] == original else { throw ContentEditingError.changed }
        try validatePresetCreationPermission(raw: updated.raw, original: original)
        try withAssetAuthoringTransaction(requiring: .init(kind: .presets, id: original.id)) {
            state.presets[index] = updated
        }
    }

    func saveWorldBookActivationSettings(_ draft: WorldBookActivationSettingsDraft,
                                         original: SillyTavernSettings?, recoveryID: UUID) throws {
        try requireAssetAuthoring(recoveryID: recoveryID)
        guard state.importedSettings == original else { throw ContentEditingError.changed }
        guard draft.hasChanges else { return }
        let raw = JSONValue.object(draft.settings)
        try validateAssetAuthoringSize(raw)
        try withAssetAuthoringTransaction {
            state.importedSettings = .init(raw: raw)
        }
    }

    func saveAuthoredWorldBook(original: ImportedWorldBook?, raw: JSONValue, recoveryID: UUID) throws {
        try requireAssetAuthoring(recoveryID: recoveryID)
        if !isAdvancedDeveloperMode, original == nil || AuthoredContentChanges.addsWorldBookEntries(to: raw, from: original?.raw) {
            throw ContentEditingError.advancedDeveloperModeRequired
        }
        guard var fields = raw.objectValue,
              raw["entries"]?.objectValue != nil || raw["entries"]?.arrayValue != nil else {
            throw ContentEditingError.invalid(String(localized: "世界书必须包含有效的 entries。"))
        }
        let proposed = fields["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !proposed.isEmpty else { throw ContentEditingError.invalid(String(localized: "请输入名称。")) }
        try validateAssetAuthoringSize(raw)
        try withAssetAuthoringTransaction(requiring: original.map { .init(kind: .worldBooks, id: $0.id) }) {
            let excludedID = original?.id
            let name = ItemNaming.unique(proposed, existing: state.worldBooks.filter { $0.id != excludedID }.map(\.name),
                                         fallback: String(localized: "世界书"))
            fields["name"] = .string(name)
            if let original {
                guard let index = state.worldBooks.firstIndex(where: { $0.id == original.id }) else { throw ContentEditingError.unavailable }
                guard state.worldBooks[index] == original else { throw ContentEditingError.changed }
                state.worldBooks[index].name = name
                state.worldBooks[index].raw = .object(fields)
                state.worldBooks[index].importedAt = .now
            } else { state.worldBooks.append(ImportedWorldBook(name: name, raw: .object(fields))) }
        }
    }

    func deleteAuthoredWorldBook(_ original: ImportedWorldBook) throws {
        try requireAssetAuthoring()
        try withAssetAuthoringTransaction(recycling: .init(resourceID: original.id, kind: .worldBooks, title: original.name)) {
            guard let index = state.worldBooks.firstIndex(where: { $0.id == original.id }) else { throw ContentEditingError.unavailable }
            guard state.worldBooks[index] == original else { throw ContentEditingError.changed }
            state.worldBooks.remove(at: index)
            state.selectedWorldBookIDs.remove(original.id)
        }
    }

    func saveAuthoredPreset(original: ImportedPreset?, template: ImportedPreset?, raw: JSONValue,
                            editedEnabledIDs: Set<String>, removedIDs: Set<String>, recoveryID: UUID) throws {
        try requireAssetAuthoring(recoveryID: recoveryID)
        try validatePresetCreationPermission(raw: raw, original: original)
        guard var fields = raw.objectValue else { throw ContentEditingError.invalid(String(localized: "预设必须为 JSON 对象。")) }
        let proposed = fields["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !proposed.isEmpty else { throw ContentEditingError.invalid(String(localized: "请输入名称。")) }
        try validateAssetAuthoringSize(raw)
        try withAssetAuthoringTransaction(requiring: original.map { .init(kind: .presets, id: $0.id) }) {
            let excludedID = original?.id
            let name = ItemNaming.unique(proposed, existing: state.presets.filter { $0.id != excludedID }.map(\.name),
                                         fallback: String(localized: "未命名预设"))
            fields["name"] = .string(name)
            let apiFamily = original?.apiFamily ?? template?.apiFamily ?? "openai"
            var value = original ?? ImportedPreset(name: name, apiFamily: apiFamily, raw: .object(fields))
            if original == nil, let template { value.promptEnabledOverrides = template.promptEnabledOverrides }
            value.name = name
            value.raw = .object(fields)
            value.importedAt = .now
            for id in editedEnabledIDs.union(removedIDs) { value.promptEnabledOverrides[id] = nil }
            if let original {
                guard let index = state.presets.firstIndex(where: { $0.id == original.id }) else { throw ContentEditingError.unavailable }
                guard state.presets[index] == original else { throw ContentEditingError.changed }
                state.presets[index] = value
            } else { state.presets.append(value) }
        }
    }

    func deleteAuthoredPreset(_ original: ImportedPreset) throws {
        try requireAssetAuthoring()
        let wasSelected = state.selectedPresetID == original.id
        try withAssetAuthoringTransaction(recycling: .init(resourceID: original.id, kind: .presets, title: original.name)) {
            guard let index = state.presets.firstIndex(where: { $0.id == original.id }) else { throw ContentEditingError.unavailable }
            guard state.presets[index] == original else { throw ContentEditingError.changed }
            state.presets.remove(at: index)
            if wasSelected { state.selectedPresetID = nil }
        }
        if wasSelected, let conversationID = state.selectedConversationID { dispatchPluginEvent("PRESET_CHANGED", conversationID: conversationID) }
    }

    private func requireAssetAuthoring(recoveryID: UUID? = nil) throws {
        guard isDeveloperMode else { throw ContentEditingError.developerModeRequired }
        guard !isRecovering, recoveryID == nil || recoveryID == recoveryRevision else { throw ContentEditingError.changed }
    }

    func validatePresetCreationPermission(raw: JSONValue, original: ImportedPreset?) throws {
        guard !isAdvancedDeveloperMode else { return }
        guard let original, !AuthoredContentChanges.addsPresetContent(to: raw, from: original) else {
            throw ContentEditingError.advancedDeveloperModeRequired
        }
    }

    private func validateAssetAuthoringSize(_ raw: JSONValue) throws {
        guard try JSONEncoder().encode(raw).count <= 32 * 1_024 * 1_024 else {
            throw ContentEditingError.invalid(String(localized: "内容超过 32 MB，请缩小后再保存。"))
        }
    }

    private func withAssetAuthoringTransaction(requiring resource: StoredResourceID? = nil,
                                               recycling item: RecycleBinItem? = nil,
                                               _ mutate: () throws -> Void) throws {
        let previous = state
        do {
            try mutate()
            if let item { try moveToRecycleBin([item], previous: previous) }
            else { try persistContentEdits(requiringResource: resource) }
        } catch {
            state = previous
            throw error
        }
        invalidateMessagePresentation()
        resolvedAppearanceCache = nil
    }
}

enum AuthoredContentChanges {
    static func addsCharacterContent(to updated: CharacterCardAuthoringContent, from original: ImportedCharacter) -> Bool {
        let previous = CharacterCardAuthoringContent(card: original)
        if let book = updated.embeddedWorldBook {
            if previous.embeddedWorldBook == nil || !updated.preservesWorldBookOverrides
                || addsWorldBookEntries(to: book, from: previous.embeddedWorldBook) { return true }
        }
        for key in ["alternate_greetings", "group_only_greetings", "tags"] {
            if (updated.value([key])?.arrayValue?.count ?? 0) > (previous.value([key])?.arrayValue?.count ?? 0) { return true }
        }
        let notesKey = ["creator_notes_multilingual"]
        let notes = updated.value(notesKey)?.objectValue ?? [:]
        let originalNotes = previous.value(notesKey)?.objectValue ?? [:]
        return !Set(notes.keys).isSubset(of: originalNotes.keys)
            || addsIdentifiedRows(updated.regexRules, to: previous.regexRules, id: { $0["id"]?.identifierValue })
            || addsScripts(to: updated.value(["extensions"]), from: previous.value(["extensions"]), scope: .character)
    }

    static func addsWorldBookEntries(to updated: JSONValue, from original: JSONValue?) -> Bool {
        guard updated["entries"] != original?["entries"] else { return false }
        let existing = Set(original.map { WorldBookEntry.parseEntries(in: $0).map(\.id) } ?? [])
        return WorldBookEntry.parseEntries(in: updated).contains { !existing.contains($0.id) }
    }

    static func addsPresetContent(to updated: JSONValue, from original: ImportedPreset) -> Bool {
        if updated["prompts"] != original.raw["prompts"] {
            let previous = promptIdentifiers(in: original.raw)
            let projected = previous.isEmpty && original.raw["prompts"]?.arrayValue?.isEmpty != false
                ? PresetEditingDraft.Prompt.standardOrder : original.promptItems.filter(\.marker).map(\.id)
            let builtIns = Set(projected).subtracting(previous)
            if addsIdentifiers(promptIdentifiers(in: updated), to: previous + builtIns.sorted()) { return true }
        }
        let previousExtensions = original.raw["extensions"]
        let extensions = updated["extensions"]
        guard extensions != previousExtensions else { return false }
        return addsIdentifiedRows(extensions?["regex_scripts"]?.arrayValue ?? [],
                                  to: previousExtensions?["regex_scripts"]?.arrayValue ?? [], id: { $0["id"]?.identifierValue })
            || addsScripts(to: extensions, from: previousExtensions, scope: .preset)
    }

    private static func promptIdentifiers(in raw: JSONValue) -> [String] {
        (raw["prompts"]?.arrayValue ?? []).enumerated().compactMap { index, row in
            guard row.objectValue != nil else { return nil }
            return row["identifier"]?.identifierValue ?? row["id"]?.identifierValue ?? "prompt-\(index)"
        }
    }

    private static func addsScripts(to updated: JSONValue?, from original: JSONValue?, scope: ScriptScope) -> Bool {
        func trees(_ extensions: JSONValue?, legacy: Bool) -> [JSONValue] {
            let path = legacy ? ["TavernHelper_scripts"] : HelperExtensionTable(extensions: extensions).scriptsPath
            return extensions?.value(at: path)?.arrayValue ?? []
        }
        for legacy in [false, true] {
            let previous = trees(original, legacy: legacy)
            let proposed = trees(updated, legacy: legacy)
            guard proposed != previous else { continue }
            let existing = TavernScript.flattened(from: previous, scope: scope)
            let scripts = TavernScript.flattened(from: proposed, scope: scope)
            let explicitIDs = scripts.compactMap { $0.raw["id"]?.identifierValue }
            if scripts.count > existing.count || addsIdentifiers(explicitIDs, to: existing.map(\.id)) {
                return true
            }
        }
        return false
    }

    private static func addsIdentifiedRows(_ updated: [JSONValue], to original: [JSONValue], id: (JSONValue) -> String?) -> Bool {
        guard updated != original else { return false }
        let rows = updated.filter { $0.objectValue != nil || $0.stringValue != nil }
        let previous = original.filter { $0.objectValue != nil || $0.stringValue != nil }
        if rows.count > previous.count { return true }
        return addsIdentifiers(rows.compactMap(id), to: previous.compactMap(id))
    }

    private static func addsIdentifiers(_ updated: [String], to original: [String]) -> Bool {
        var counts: [String: Int] = [:]
        for id in original { counts[id, default: 0] += 1 }
        for id in updated {
            guard let count = counts[id], count > 0 else { return true }
            counts[id] = count - 1
        }
        return false
    }
}

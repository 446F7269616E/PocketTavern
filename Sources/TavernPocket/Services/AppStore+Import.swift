import Foundation

extension AppStore {
    func importDocument(at url: URL, kind: ImportKind = .automatic) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            try importData(Data(contentsOf: url), fileName: url.lastPathComponent, kind: kind)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func importDocuments(at urls: [URL], kind: ImportKind = .automatic) {
        var imported: [String] = []
        var failures: [String] = []
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                try importData(Data(contentsOf: url), fileName: url.lastPathComponent, kind: kind)
                imported.append(url.lastPathComponent)
            } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
        }
        var parts: [String] = []
        if !imported.isEmpty { parts.append(String(localized: "已导入 \(imported.count) 个文件。")) }
        if !failures.isEmpty { parts.append(failures.joined(separator: "\n")) }
        statusMessage = parts.joined(separator: "\n\n").nonEmpty
    }

    func importData(_ data: Data, fileName: String, kind: ImportKind = .automatic) throws {
        guard !isRecovering else { throw CancellationError() }
        invalidateMessagePresentation()
        if kind == .plugins || (kind == .automatic && pluginManager.canImport(data: data, fileName: fileName)) {
            try pluginManager.importData(data, fileName: fileName)
            migrateScriptVariableScopes()
            statusMessage = pluginManager.statusMessage ?? String(localized: "已导入插件。")
            return
        }
        let artifact = try importer.importArtifact(data: data, fileName: fileName)
        if kind == .personas, case let .character(character) = artifact {
            upsertPersona(PlayerPersona(name: character.name, description: character.description, raw: character.raw, avatarData: character.avatarData))
            statusMessage = String(localized: "已将“\(character.name)”导入为人设卡。")
            persist()
            return
        }
        guard accepts(artifact, for: kind) else {
            throw AppImportError.wrongKind(kind.title)
        }
        switch artifact {
        case let .theme(raw):
            state.importedTheme = raw
            state.chatAppearance = ChatAppearance(inheritImported: true)
            statusMessage = String(localized: "已导入主题。")
        case let .settings(settings):
            state.importedSettings = settings
            if let userName = settings.userName?.nonEmpty { state.userName = userName }
            settings.playerPersonas.forEach(upsertPersona)
            if let importedSelection = settings.playerPersonas.first(where: { $0.id == settings.selectedPersonaID }) {
                state.selectedPersonaID = state.personas.first(where: { $0.sourceIdentifier == importedSelection.sourceIdentifier || $0.name == importedSelection.name })?.id
            }
            statusMessage = String(localized: "已导入 SillyTavern 设置；未知字段已原样保留。")
        case let .preset(preset):
            try importPreset(preset)
            return
        case .character(var character):
            character.isStarterExample = false
            upsert(character)
            statusMessage = String(localized: "已导入角色卡“\(character.name)”。")
        case let .worldBook(book):
            upsert(book)
            if let id = state.worldBooks.first(where: { $0.name == book.name })?.id { state.selectedWorldBookIDs.insert(id) }
            statusMessage = String(localized: "已导入世界书“\(book.name)”（\(book.entryCount) 条）。")
        case let .personas(personas):
            personas.forEach(upsertPersona)
            statusMessage = String(localized: "已导入 \(personas.count) 张人设卡。")
        }
        migrateScriptVariableScopes()
        persist()
    }

    private func accepts(_ artifact: ImportedArtifact, for kind: ImportKind) -> Bool {
        switch (kind, artifact) {
        case (.automatic, _), (.characters, .character), (.presets, .preset), (.worldBooks, .worldBook), (.personas, .personas), (.personas, .settings), (.themes, .theme): true
        default: false
        }
    }

    private func upsertPersona(_ persona: PlayerPersona) {
        if let index = state.personas.firstIndex(where: { $0.id == persona.id || $0.name == persona.name }) {
            let id = state.personas[index].id
            state.personas[index] = persona
            state.personas[index].id = id
        } else { state.personas.append(persona) }
    }

    private func importPreset(_ incoming: ImportedPreset) throws {
        let previous = state
        let match = state.presets.firstIndex { $0.importFingerprint == incoming.importFingerprint }
            ?? state.presets.firstIndex {
                $0.importFingerprint == nil && $0.name == incoming.name && $0.apiFamily == incoming.apiFamily && $0.raw == incoming.raw
            }
        let preset: ImportedPreset
        if let match {
            state.presets[match].importFingerprint = incoming.importFingerprint
            preset = state.presets[match]
        } else {
            var version = incoming
            version.name = ItemNaming.unique(incoming.name, existing: state.presets.map(\.name), fallback: String(localized: "未命名预设"))
            state.presets.append(version)
            preset = version
        }
        state.selectedPresetID = preset.id
        do {
            try persistContentEdits(requiringResource: match.map { _ in .init(kind: .presets, id: preset.id) })
        } catch {
            state = previous
            throw error
        }
        if previous.selectedPresetID != preset.id, let conversationID = state.selectedConversationID {
            dispatchPluginEvent("PRESET_CHANGED", conversationID: conversationID)
        }
        statusMessage = String(localized: "已导入预设“\(preset.name)”。")
    }

    private func upsert(_ character: ImportedCharacter) {
        if let index = state.characters.firstIndex(where: { $0.name == character.name }) {
            let id = state.characters[index].id
            let enabled = state.characters[index].worldBookEnabled
            let overrides = state.characters[index].worldBookEntryOverrides
            let modeOverrides = state.characters[index].worldBookEntryModeOverrides
            let avatar = state.characters[index].avatarData
            state.characters[index] = character
            state.characters[index].id = id
            state.characters[index].worldBookEnabled = enabled
            state.characters[index].worldBookEntryOverrides = overrides
            state.characters[index].worldBookEntryModeOverrides = modeOverrides
            if state.characters[index].avatarData == nil { state.characters[index].avatarData = avatar }
        } else { state.characters.append(character) }
    }

    private func upsert(_ book: ImportedWorldBook) {
        if let index = state.worldBooks.firstIndex(where: { $0.name == book.name }) {
            let id = state.worldBooks[index].id
            state.worldBooks[index] = book
            state.worldBooks[index].id = id
        } else { state.worldBooks.append(book) }
    }

}

private enum AppImportError: LocalizedError {
    case wrongKind(String)
    var errorDescription: String? {
        switch self { case let .wrongKind(kind): String(localized: "文件内容不是\(kind)。可以选择自动识别重新导入。") }
    }
}


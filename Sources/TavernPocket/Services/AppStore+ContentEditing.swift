import Foundation

extension AppStore {
    func itemContent(_ reference: ItemContentReference, title: String? = nil) -> ItemContent? {
        do { return try resolveItemContent(reference, title: title) }
        catch { statusMessage = error.localizedDescription; return nil }
    }

    func resolveItemContent(_ reference: ItemContentReference, title: String? = nil) throws -> ItemContent {
        var source: ItemContentSource
        var path: [String] = []
        var format: ItemContentFormat = .json
        var defaultTitle = String(localized: "内容")
        var scriptPath: [String]?
        var stableScriptID: String?
        switch reference {
        case .preset(let id), .presetGeneration(let id):
            guard let preset = state.presets.first(where: { $0.id == id }) else { throw ContentEditingError.unavailable }
            source = .preset(id); defaultTitle = preset.name
        case .prompt(let id, let identifier):
            guard let preset = state.presets.first(where: { $0.id == id }),
                  let prompt = preset.promptItems.first(where: { $0.id == identifier }) else { throw ContentEditingError.unavailable }
            source = .preset(id); defaultTitle = prompt.name
            if let prompts = preset.raw["prompts"]?.arrayValue, !prompts.isEmpty {
                guard let index = prompts.enumerated().first(where: {
                    ($0.element["identifier"]?.identifierValue ?? $0.element["id"]?.identifierValue ?? "prompt-\($0.offset)") == identifier
                })?.offset else { throw ContentEditingError.unavailable }
                path = ["prompts", String(index)]
                if !prompt.content.isEmpty { path.append("content"); format = .text }
            } else {
                let options: [[String]] = identifier == "main" ? [["main_prompt"], ["system_prompt"], ["instruct", "system_prompt"]]
                    : identifier == "nsfw" ? [["nsfw_prompt"]] : [["post_history_instructions"], ["jailbreak_prompt"]]
                guard let existing = options.first(where: { preset.raw.value(at: $0)?.stringValue != nil }) else { throw ContentEditingError.unavailable }
                path = existing; format = .text
            }
        case .worldBookEntry(let id, let entryID):
            guard let character = state.characters.first(where: { $0.id == id }),
                  let entry = character.worldBookEntries.first(where: { $0.id == entryID }) else { throw ContentEditingError.unavailable }
            source = .character(id); defaultTitle = entry.name; format = .text
            guard let base = [["data", "character_book"], ["character_book"]].first(where: { character.raw.value(at: $0) != nil }) else { throw ContentEditingError.unavailable }
            guard let book = character.raw.value(at: base), let index = character.worldBookEntries.firstIndex(where: { $0.id == entryID }) else { throw ContentEditingError.unavailable }
            path = base + (try worldBookEntryPath(book, index: index)) + ["content"]
        case .regex(let ruleID, let characterID):
            let locations: [(ItemContentSource, [String], String)] = [(.settings, ["extension_settings", "regex"], "global")]
                + state.characters.filter { $0.id == characterID }.map {
                    (.character($0.id), ($0.raw["data"] != nil ? ["data"] : []) + ["extensions", "regex_scripts"], "character:\($0.id.uuidString)")
                }
                + state.presets.map { (.preset($0.id), ["extensions", "regex_scripts"], "preset:\($0.id.uuidString)") }
            guard let located = locations.compactMap({ location -> (ItemContentSource, [String], JSONValue)? in
                guard let root = try? contentSource(location.0), let rows = root.value(at: location.1)?.arrayValue,
                      let index = EmbeddedRegexProjection.entries(in: rows, prefix: location.2).first(where: { $0.id == ruleID })?.index else { return nil }
                return (location.0, location.1 + [String(index)], rows[index])
            }).first else { throw ContentEditingError.unavailable }
            source = located.0; path = located.1; defaultTitle = located.2["scriptName"]?.stringValue ?? String(localized: "正则")
        case .script(let entryID, let showRaw):
            guard let entry = managedScripts.first(where: { $0.id == entryID }) else { throw ContentEditingError.unavailable }
            defaultTitle = entry.script.name; stableScriptID = entry.legacyRuntimeID
            if let pluginID = entry.pluginID {
                let prefix = "plugin:\(pluginID.uuidString):"
                guard entry.id.hasPrefix(prefix) else { throw ContentEditingError.unavailable }
                let originalID = String(entry.id.dropFirst(prefix.count))
                source = .pluginScript(pluginID, originalID); stableScriptID = originalID
            } else {
                let location = try embeddedScriptLocation(entry)
                source = location.0; scriptPath = location.1
                path = location.1
            }
            if !showRaw {
                let raw = try contentSource(source)
                if raw.value(at: path)?.objectValue != nil { path.append("content") }
                format = .text
            }
        case .pluginScript(let pluginID, let scriptID, let showRaw):
            guard let plugin = pluginManager.plugins.first(where: { $0.id == pluginID }),
                  let script = plugin.scripts.first(where: { $0.id == scriptID }) else { throw ContentEditingError.unavailable }
            source = .pluginScript(pluginID, scriptID); defaultTitle = script.name; stableScriptID = script.id
            if !showRaw { if script.raw.objectValue != nil { path = ["content"] }; format = .text }
        case .pluginRegex(let pluginID, let ruleID): source = .pluginRegex(pluginID, ruleID); defaultTitle = String(localized: "正则")
        case .pluginModule(let id): source = .pluginModule(id); format = .text; defaultTitle = String(localized: "插件源代码")
        case .pluginManifest(let id): source = .pluginManifest(id); defaultTitle = String(localized: "插件清单")
        }
        let root = try contentSource(source)
        let value: JSONValue
        if let existing = root.value(at: path) { value = existing }
        else if format == .text { value = .string("") }
        else { throw ContentEditingError.unavailable }
        let content: String
        if format == .text { guard let text = value.stringValue else { throw ContentEditingError.invalid(String(localized: "此条目的文本字段格式不正确。")) }; content = text }
        else { content = value.prettyPrintedString() }
        let target = ItemContentTarget(reference: reference, source: source, path: path, expectedSource: root, format: format,
                                       recoveryID: recoveryRevision, scriptPath: scriptPath, stableScriptID: stableScriptID)
        return ItemContent(title: title ?? defaultTitle, content: content, monospaced: format == .json || stableScriptID != nil || source.isModule, target: target)
    }

    func saveItemContent(_ target: ItemContentTarget, text: String, title: String) throws -> ItemContent {
        guard isDeveloperMode else { throw ContentEditingError.developerModeRequired }
        guard !isRecovering, target.recoveryID == recoveryRevision else { throw ContentEditingError.changed }
        guard text.utf8.count <= 32 * 1_024 * 1_024 else { throw ContentEditingError.invalid(String(localized: "内容超过 32 MB，请缩小后再保存。")) }
        let current = try contentSource(target.source)
        guard current == target.expectedSource else { throw ContentEditingError.changed }
        let replacement: JSONValue
        if target.format == .text { replacement = .string(text) }
        else {
            do { replacement = try JSONValue.decode(data: Data(text.utf8)) }
            catch { throw ContentEditingError.invalid(String(localized: "JSON 格式不正确：\(error.localizedDescription)")) }
            guard let previous = current.value(at: target.path), previous.sameContainerKind(as: replacement) else {
                throw ContentEditingError.invalid(String(localized: "请保留原 JSON 的对象、数组或文本类型。"))
            }
            for key in ["id", "uid", "identifier"] where current.value(at: target.path)?[key] != replacement[key] {
                throw ContentEditingError.invalid(String(localized: "不能修改条目的 \(key)，以保留开关、变量和引用关系。"))
            }
        }
        if case .regex = target.reference {
            guard replacement["findRegex"]?.stringValue != nil, replacement["replaceString"]?.stringValue != nil else {
                throw ContentEditingError.invalid(String(localized: "正则必须保留 findRegex 和 replaceString 文本字段。"))
            }
        }
        if case .prompt = target.reference, replacement.objectValue != nil,
           let content = replacement["content"], content.stringValue == nil {
            throw ContentEditingError.invalid(String(localized: "提示项的 content 必须为文本。"))
        }
        var updated = try current.replacingContent(at: target.path, with: replacement)
        if case .preset(let id) = target.source {
            try validatePresetCreationPermission(raw: updated, original: state.presets.first { $0.id == id })
        }
        if case .preset = target.reference {
            // Editing an entire preset may change anonymous script bodies too.
            // Pin their existing path identities before that content-derived ID
            // can drift away from saved switches and script variable scopes.
            let base = ["extensions", "tavern_helper", "scripts"]
            if let trees = current.value(at: base)?.arrayValue {
                let oldScripts = TavernScript.flattened(from: trees, scope: .preset)
                let paths = scriptLeafPaths(trees, base: base)
                for (script, path) in zip(oldScripts, paths) where script.raw["id"] == nil {
                    guard var node = updated.value(at: path)?.objectValue,
                          node["id"] == nil, node["type"]?.stringValue != "folder", node["content"]?.stringValue != nil else { continue }
                    node["id"] = .string(script.id)
                    updated = try updated.replacingContent(at: path, with: .object(node))
                }
            }
        }
        if let stableID = target.stableScriptID {
            let objectPath = target.scriptPath ?? []
            if var script = updated.value(at: objectPath)?.objectValue {
                guard script["content"]?.stringValue != nil else { throw ContentEditingError.invalid(String(localized: "脚本 JSON 必须保留 content 文本字段。")) }
                guard script["type"]?.stringValue != "folder" else { throw ContentEditingError.invalid(String(localized: "不能将正在编辑的脚本改为文件夹。")) }
                for key in ["enabled", "disabled", "disable", "scope"] where current.value(at: objectPath)?[key] != script[key] {
                    throw ContentEditingError.invalid(String(localized: "请保留脚本的 \(key)；运行开关请在管理页修改。"))
                }
                if let originalID = current.value(at: objectPath)?["id"], script["id"] != originalID { throw ContentEditingError.invalid(String(localized: "不能修改脚本 ID。")) }
                if script["id"] == nil { script["id"] = .string(stableID) }
                updated = try updated.replacingContent(at: objectPath, with: .object(script))
            }
        }
        try validateContentSource(target.source, updated: updated)
        switch target.source {
        case .pluginScript, .pluginRegex, .pluginModule, .pluginManifest:
            try pluginManager.saveEditedContent(source: target.source, expected: current, replacement: updated)
        default:
            let previous = state
            do {
                try replaceContentSource(target.source, with: updated)
                try persistContentEdits()
            } catch { state = previous; throw error }
        }
        invalidateMessagePresentation()
        resolvedAppearanceCache = nil
        return try resolveItemContent(target.reference, title: title)
    }

    private func contentSource(_ source: ItemContentSource) throws -> JSONValue {
        switch source {
        case .character(let id): if let value = state.characters.first(where: { $0.id == id }) { return value.raw }
        case .preset(let id): if let value = state.presets.first(where: { $0.id == id }) { return value.raw }
        case .settings: if let value = state.importedSettings { return value.raw }
        case .pluginScript(let id, let scriptID): if let value = pluginManager.plugins.first(where: { $0.id == id })?.scripts.first(where: { $0.id == scriptID }) { return value.raw }
        case .pluginRegex(let id, let ruleID): if let value = pluginManager.plugins.first(where: { $0.id == id })?.regexRules.first(where: { $0.id == ruleID }) { return value.raw }
        case .pluginModule(let id): if let value = pluginManager.plugins.first(where: { $0.id == id })?.moduleSource { return .string(value) }
        case .pluginManifest(let id): if let value = pluginManager.plugins.first(where: { $0.id == id })?.manifest { return value.raw }
        }
        throw ContentEditingError.unavailable
    }

    private func replaceContentSource(_ source: ItemContentSource, with raw: JSONValue) throws {
        switch source {
        case .character(let id):
            guard let index = state.characters.firstIndex(where: { $0.id == id }) else { throw ContentEditingError.unavailable }
            state.characters[index].raw = raw
        case .preset(let id):
            guard let index = state.presets.firstIndex(where: { $0.id == id }) else { throw ContentEditingError.unavailable }
            state.presets[index].raw = raw
            state.presets[index].importedAt = .now
            if let name = raw["name"]?.stringValue?.nonEmpty {
                state.presets[index].name = ItemNaming.unique(name, existing: state.presets.filter { $0.id != id }.map(\.name), fallback: String(localized: "未命名预设"))
            }
        case .settings:
            guard state.importedSettings != nil else { throw ContentEditingError.unavailable }
            state.importedSettings?.raw = raw
            state.importedSettings?.importedAt = .now
        default: throw ContentEditingError.unavailable
        }
    }

    private func validateContentSource(_ source: ItemContentSource, updated: JSONValue) throws {
        switch source {
        case .preset:
            guard updated.objectValue != nil else { throw ContentEditingError.invalid(String(localized: "预设必须为 JSON 对象。")) }
            if let prompts = updated["prompts"], prompts.arrayValue == nil { throw ContentEditingError.invalid(String(localized: "prompts 必须为数组。")) }
        case .pluginRegex:
            guard updated["findRegex"]?.stringValue != nil, updated["replaceString"]?.stringValue != nil else { throw ContentEditingError.invalid(String(localized: "正则必须保留 findRegex 和 replaceString 文本字段。")) }
        default: break
        }
    }

    private func worldBookEntryPath(_ book: JSONValue, index: Int) throws -> [String] {
        if let rows = book["entries"]?.arrayValue {
            let valid = rows.indices.filter { rows[$0].objectValue != nil }
            guard valid.indices.contains(index) else { throw ContentEditingError.unavailable }
            return ["entries", String(valid[index])]
        }
        if let rows = book["entries"]?.objectValue {
            let keys = rows.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { rows[$0]?.objectValue != nil }
            guard keys.indices.contains(index) else { throw ContentEditingError.unavailable }
            return ["entries", keys[index]]
        }
        throw ContentEditingError.unavailable
    }

    private func embeddedScriptLocation(_ entry: ManagedTavernScript) throws -> (ItemContentSource, [String]) {
        let source: ItemContentSource
        let candidates: [[String]]
        switch entry.script.scope {
        case .character:
            guard let card = state.characters.first(where: { entry.id.hasPrefix("character:\($0.id.uuidString):") }) else { throw ContentEditingError.unavailable }
            source = .character(card.id)
            let base = card.raw["data"] != nil ? ["data"] : []
            let table = HelperExtensionTable(extensions: card.data["extensions"])
            candidates = [base + ["extensions"] + table.characterScriptsPath]
        case .preset:
            guard let preset = state.presets.first(where: { entry.id.hasPrefix("preset:\($0.id.uuidString):") }) else { throw ContentEditingError.unavailable }
            source = .preset(preset.id); candidates = [["extensions", "tavern_helper", "scripts"]]
        case .global:
            source = .settings; candidates = [["extension_settings", "tavern_helper", "script", "scripts"], ["extension_settings", "TavernHelper", "script", "scripts"]]
        }
        let root = try contentSource(source)
        guard let base = candidates.first(where: { root.value(at: $0)?.arrayValue != nil }), let trees = root.value(at: base)?.arrayValue else { throw ContentEditingError.unavailable }
        let scripts = TavernScript.flattened(from: trees, scope: entry.script.scope)
        let paths = scriptLeafPaths(trees, base: base)
        guard scripts.count == paths.count, let index = scripts.firstIndex(where: { $0.id == entry.legacyRuntimeID }) else { throw ContentEditingError.unavailable }
        return (source, paths[index])
    }

    private func scriptLeafPaths(_ nodes: [JSONValue], base: [String]) -> [[String]] {
        nodes.enumerated().flatMap { index, node -> [[String]] in
            let path = base + [String(index)]
            if node["type"]?.stringValue == "folder" { return scriptLeafPaths(node["scripts"]?.arrayValue ?? [], base: path + ["scripts"]) }
            return node.objectValue != nil && (node["type"]?.stringValue == "script" || node["content"]?.stringValue != nil) ? [path] : []
        }
    }
}

private extension ItemContentSource {
    var isModule: Bool { if case .pluginModule = self { return true }; return false }
}

private extension JSONValue {
    func sameContainerKind(as other: JSONValue) -> Bool {
        switch (self, other) {
        case (.object, .object), (.array, .array), (.string, .string), (.bool, .bool), (.number, .number), (.null, .null): true
        default: false
        }
    }

    func replacingContent(at path: [String], with value: JSONValue) throws -> JSONValue {
        guard let key = path.first else { return value }
        let tail = Array(path.dropFirst())
        switch self {
        case .object(var fields):
            if fields[key] == nil, tail.isEmpty { fields[key] = value; return .object(fields) }
            guard let existing = fields[key] else { throw ContentEditingError.unavailable }
            fields[key] = try existing.replacingContent(at: tail, with: value)
            return .object(fields)
        case .array(var rows):
            guard let index = Int(key), rows.indices.contains(index) else { throw ContentEditingError.unavailable }
            rows[index] = try rows[index].replacingContent(at: tail, with: value)
            return .array(rows)
        default: throw ContentEditingError.unavailable
        }
    }
}

import Foundation

struct ManagedRegexRule: Identifiable {
    let id: String
    let name: String
    let source: String
    let enabled: Bool
}

struct ManagedRegexRuleGroup: Identifiable {
    let id: String
    let name: String
    let status: String?
    let rules: [ManagedRegexRule]
}

/// One identity projection for execution, management and editing. Source indices
/// remain intact even when malformed rows are skipped or IDs are duplicated.
enum EmbeddedRegexProjection {
    struct Entry {
        let id: String
        let index: Int
        let raw: JSONValue
    }

    static func entries(in rows: [JSONValue], prefix: String) -> [Entry] {
        var usedIDs: Set<String> = []
        return rows.enumerated().compactMap { index, raw in
            guard raw.objectValue != nil,
                  raw["findRegex"]?.stringValue != nil,
                  raw["replaceString"]?.stringValue != nil else { return nil }
            let baseID = prefix + ":" + (raw["id"]?.identifierValue?.nonEmpty ?? String(index))
            var id = baseID
            if !usedIDs.insert(id).inserted {
                id = baseID + ":duplicate:\(index)"
                while !usedIDs.insert(id).inserted { id += ":duplicate" }
            }
            return Entry(id: id, index: index, raw: raw)
        }
    }
}

extension AppStore {
    func regexRuleGroups(characterID: UUID?) -> [ManagedRegexRuleGroup] {
        var groups: [ManagedRegexRuleGroup] = []
        func append(rows: [JSONValue], prefix: String, name: String, status: String? = nil) {
            let rules = EmbeddedRegexProjection.entries(in: rows, prefix: prefix).map { entry in
                ManagedRegexRule(id: entry.id, name: entry.raw["scriptName"]?.stringValue?.nonEmpty ?? String(localized: "未命名正则"),
                                 source: name, enabled: state.regexEnabledOverrides[entry.id] ?? !(entry.raw["disabled"]?.boolValue ?? false))
            }
            guard !rules.isEmpty else { return }
            groups.append(ManagedRegexRuleGroup(id: prefix, name: name, status: status, rules: rules))
        }
        if let character = state.characters.first(where: { $0.id == characterID }) {
            append(rows: character.data.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [],
                   prefix: "character:\(character.id.uuidString)", name: String(localized: "角色卡 · \(character.name)"))
        }
        if let preset = selectedPreset {
            append(rows: preset.raw.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [],
                   prefix: "preset:\(preset.id.uuidString)", name: String(localized: "预设 · \(preset.name)"),
                   status: String(localized: "当前预设"))
        }
        return groups
    }

    func regexRules(characterID: UUID?) -> [ManagedRegexRule] {
        let character = characterID.flatMap { id in state.characters.first { $0.id == id } }
        let embedded = embeddedRegexScripts(character: character, preset: selectedPreset).map { raw in
            ManagedRegexRule(id: raw["id"]?.stringValue ?? "", name: raw["scriptName"]?.stringValue?.nonEmpty ?? String(localized: "未命名正则"),
                             source: raw["_tp_source"]?.stringValue ?? String(localized: "内嵌正则"), enabled: !(raw["disabled"]?.boolValue ?? false))
        }
        return embedded + pluginManager.plugins.filter { $0.enabled && $0.canEnable }.flatMap { plugin in
            plugin.regexRules.map { rule in
                let id = "plugin:\(plugin.id.uuidString):\(rule.id)"
                return ManagedRegexRule(id: id, name: rule.name, source: plugin.name,
                                        enabled: state.regexEnabledOverrides[id] ?? rule.enabled)
            }
        }
    }

    func setRegexEnabled(_ id: String, enabled: Bool) {
        guard !id.isEmpty, state.regexEnabledOverrides[id] != enabled else { return }
        state.regexEnabledOverrides[id] = enabled
        invalidateMessagePresentation()
        persist()
    }

    func transformRegex(text: String, placement: Int, isPrompt: Bool = false, additionalScripts: [JSONValue] = [], isMarkdown: Bool = false, depth: Int? = nil, isEdit: Bool = false, macros: [String: String]? = nil) -> String {
        pluginManager.transform(text: text, placement: placement, isPrompt: isPrompt, additionalScripts: additionalScripts,
                                isMarkdown: isMarkdown, depth: depth, enabledOverrides: state.regexEnabledOverrides,
                                isEdit: isEdit, macros: macros ?? regexMacroValues(character: selectedCharacter))
    }

    func sourceRegexText(_ text: String, placement: Int, conversation: Conversation, lastMessageID: Int,
                         isEdit: Bool = false) -> String {
        let character = state.characters.first { $0.id == conversation.characterID }
        return transformRegex(text: text, placement: placement,
                              additionalScripts: embeddedRegexScripts(character: character, preset: sourcePreset(for: conversation.id)),
                              isEdit: isEdit, macros: regexMacroValues(character: character, lastMessageID: lastMessageID,
                                                                      conversationID: conversation.id))
    }

    func regexDepth(for messageID: UUID, conversationID: UUID? = nil) -> Int? {
        let chats = conversationID.map { id in state.conversations.filter { $0.id == id } }
            ?? state.conversations
        guard let chat = chats.first(where: { $0.messages.contains(where: { $0.id == messageID }) }),
              let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        return chat.messages.count - index - 1
    }

    /// Display projections belong to the message's conversation even while a
    /// different chat is selected or an outgoing native host is being detached.
    func regexDisplayContext(for messageID: UUID, characterID: UUID?, conversationID: UUID?)
        -> (conversationID: UUID?, character: ImportedCharacter?, macros: [String: String]) {
        let conversation = conversationID.flatMap { id in state.conversations.first { $0.id == id } }
            ?? (conversationID == nil ? state.conversations.first { chat in chat.messages.contains { $0.id == messageID } } : nil)
        let resolvedCharacterID: UUID?
        if let conversation { resolvedCharacterID = conversation.characterID }
        else { resolvedCharacterID = characterID }
        let character = resolvedCharacterID.flatMap { id in state.characters.first { $0.id == id } }
        return (conversation?.id ?? conversationID, character,
                regexMacroValues(character: character, lastMessageID: (conversation?.messages.count ?? 0) - 1,
                                 conversationID: conversation?.id ?? conversationID))
    }

    func regexDisplayText(for message: ChatMessage, characterID: UUID? = nil, depth: Int? = nil,
                          conversationID: UUID? = nil, log: ChatGenerationLog? = nil) -> String {
        guard message.role != .system else { return message.content }
        let context = regexDisplayContext(for: message.id, characterID: characterID, conversationID: conversationID)
        return pluginManager.transform(text: message.content, placement: message.role == .assistant ? 2 : 1,
                                       additionalScripts: embeddedRegexScripts(character: context.character, preset: context.conversationID.flatMap { sourcePreset(for: $0) }),
                                       isMarkdown: true, depth: depth ?? regexDepth(for: message.id, conversationID: context.conversationID),
                                       enabledOverrides: state.regexEnabledOverrides, macros: context.macros,
                                       log: log, messageID: message.id)
    }

    func regexDisplayReasoning(for message: ChatMessage, characterID: UUID? = nil, depth: Int? = nil,
                               conversationID: UUID? = nil, log: ChatGenerationLog? = nil) -> String? {
        guard let reasoning = message.reasoning else { return nil }
        let context = regexDisplayContext(for: message.id, characterID: characterID, conversationID: conversationID)
        return pluginManager.transform(text: reasoning, placement: 6,
                                       additionalScripts: embeddedRegexScripts(character: context.character, preset: context.conversationID.flatMap { sourcePreset(for: $0) }),
                                       isMarkdown: true, depth: depth ?? regexDepth(for: message.id, conversationID: context.conversationID),
                                       enabledOverrides: state.regexEnabledOverrides, macros: context.macros,
                                       log: log, messageID: message.id).nonEmpty
    }

    func regexMacroValues(character: ImportedCharacter?, userName: String? = nil, lastMessageID: Int? = nil,
                          conversationID: UUID? = nil) -> [String: String] {
        let name = userName ?? conversationID.map { generationSource(for: $0)?.userName ?? self.userName(for: $0) } ?? effectiveUserName
        let description = conversationID.map { sourcePersona(for: $0)?.description ?? "" } ?? selectedPersona?.description ?? ""
        let messageID = lastMessageID ?? conversationID.flatMap { id in state.conversations.first(where: { $0.id == id }).map { $0.messages.count - 1 } }
            ?? (selectedConversation?.messages.count ?? 0) - 1
        return ["char": character?.promptName ?? "", "user": name,
                "description": character?.description ?? "", "personality": character?.personality ?? "",
                "scenario": character?.scenario ?? "", "persona": description, "lastmessageid": String(messageID)]
    }

    func embeddedRegexScripts(character: ImportedCharacter?, preset: ImportedPreset?) -> [JSONValue] {
        func tagged(_ rows: [JSONValue], prefix: String, source: String) -> [JSONValue] {
            EmbeddedRegexProjection.entries(in: rows, prefix: prefix).map { entry in
                var value = entry.raw.objectValue ?? [:]
                value["id"] = .string(entry.id)
                value["_tp_source"] = .string(source)
                value["_tp_scope"] = .string(prefix.components(separatedBy: ":").first ?? "global")
                if let enabled = state.regexEnabledOverrides[entry.id] { value["disabled"] = .bool(!enabled) }
                return .object(value)
            }
        }
        return tagged(state.importedSettings?.raw.value(at: ["extension_settings", "regex"])?.arrayValue ?? [], prefix: "global", source: String(localized: "全局"))
            + tagged(character?.data.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [], prefix: "character:\(character?.id.uuidString ?? "")", source: String(localized: "角色卡 · \(character?.name ?? "")"))
            + tagged(preset?.raw.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [], prefix: "preset:\(preset?.id.uuidString ?? "")", source: String(localized: "预设 · \(preset?.name ?? "")"))
    }
}

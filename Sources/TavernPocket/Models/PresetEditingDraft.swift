import Foundation

/// Retains the source envelope and order groups while exposing the current
/// chat-completion order as editable values.
nonisolated struct PresetEditingDraft {
    nonisolated struct Prompt: Identifiable, Equatable {
        let id: String
        var fields: [String: JSONValue]?
        var enabled: Bool

        var name: String { fields?["name"]?.stringValue?.nonEmpty ?? id }
        var isMarker: Bool { fields?["marker"]?.boolValue == true || Self.markers.contains(id) }
        var isPinned: Bool { isMarker || ["main", "nsfw", "jailbreak", "enhanceDefinitions"].contains(id) || fields?["system_prompt"]?.boolValue == true }

        static let markers: Set<String> = ["worldInfoBefore", "worldInfoAfter", "personaDescription",
                                          "charDescription", "charPersonality", "scenario", "dialogueExamples", "chatHistory"]
        static let standardOrder = ["main", "worldInfoBefore", "personaDescription", "charDescription", "charPersonality",
                                    "scenario", "nsfw", "worldInfoAfter", "dialogueExamples", "chatHistory", "jailbreak"]

        static func definition(_ id: String, name: String, content: String = "") -> [String: JSONValue] {
            ["identifier": .string(id), "name": .string(name), "content": .string(content),
             "system_prompt": .bool(standardOrder.contains(id)), "marker": .bool(markers.contains(id)),
             "role": .string("system"), "injection_position": .number(0), "forbid_overrides": .bool(false)]
        }
    }

    private let preset: ImportedPreset
    private let records: [JSONValue]?
    private let order: Order
    private let baselineUsed: [Prompt]
    private let baselineUnused: [Prompt]
    private let hasMalformedOrder: Bool
    var settings: [String: JSONValue]
    var used: [Prompt]
    var unused: [Prompt]

    init(preset: ImportedPreset, name: String) {
        self.preset = preset
        var fields = preset.raw.objectValue ?? [:]
        fields["name"] = .string(name)
        records = fields.removeValue(forKey: "prompts")?.arrayValue
        let orderValue = fields.removeValue(forKey: "prompt_order")
        order = Order(orderValue)
        hasMalformedOrder = orderValue != nil && orderValue?.arrayValue == nil
        settings = fields

        var definitions: [String: Prompt] = [:]
        var definitionIDs: [String] = []
        let hasModernRecords = records?.isEmpty == false
        if hasModernRecords {
            for (index, raw) in (records ?? []).enumerated() {
                guard let source = raw.objectValue else { continue }
                let id = Self.id(of: raw, index: index)
                guard definitions[id] == nil else { continue }
                definitions[id] = Prompt(id: id, fields: source,
                                         enabled: preset.promptEnabledOverrides[id] ?? source["enabled"]?.boolValue ?? true)
                definitionIDs.append(id)
            }
        } else {
            let legacyText = [
                "main": preset.promptItems.first(where: { $0.id == "main" })?.content
                    ?? preset.raw["main_prompt"]?.stringValue ?? preset.raw["system_prompt"]?.stringValue
                    ?? "Write the next reply as {{char}} in a conversation with {{user}}.",
                "nsfw": preset.raw["nsfw_prompt"]?.stringValue ?? "",
                "jailbreak": preset.raw["post_history_instructions"]?.stringValue ?? preset.raw["jailbreak_prompt"]?.stringValue ?? ""
            ]
            definitionIDs = Prompt.standardOrder
            for id in definitionIDs {
                definitions[id] = Prompt(id: id,
                    fields: Prompt.definition(id, name: Self.standardTitle(id), content: legacyText[id] ?? ""),
                    enabled: preset.promptEnabledOverrides[id] ?? true)
            }
        }

        let explicitOrder = order.entries
        var assigned: [Prompt] = []
        var seen: Set<String> = []
        if let explicitOrder, hasModernRecords || !explicitOrder.isEmpty {
            for row in explicitOrder {
                guard let id = row["identifier"]?.identifierValue, seen.insert(id).inserted else { continue }
                var prompt = definitions[id] ?? Prompt(id: id, fields: Prompt.markers.contains(id)
                    ? Prompt.definition(id, name: Self.standardTitle(id)) : nil, enabled: true)
                prompt.enabled = preset.promptEnabledOverrides[id] ?? row["enabled"]?.boolValue ?? prompt.enabled
                assigned.append(prompt)
            }
        } else {
            for id in definitionIDs {
                if let prompt = definitions[id] { assigned.append(prompt); seen.insert(id) }
            }
        }
        let unassigned = definitionIDs.compactMap { seen.contains($0) ? nil : definitions[$0] }
        used = assigned
        unused = unassigned
        baselineUsed = assigned
        baselineUnused = unassigned
    }

    static var blank: ImportedPreset {
        let prompts = Prompt.standardOrder.map { id in
            JSONValue.object(Prompt.definition(id, name: standardTitle(id),
                content: id == "main" ? "Write the next reply as {{char}} in a conversation with {{user}}." : ""))
        }
        let order = Prompt.standardOrder.map { id in
            JSONValue.object(["identifier": .string(id), "enabled": .bool(true)])
        }
        return ImportedPreset(name: "", apiFamily: "openai", raw: .object([
            "chat_completion_source": .string("openai"),
            "prompts": .array(prompts), "prompt_order": .array([
                .object(["character_id": .number(100001), "order": .array(order)])
            ])
        ]))
    }

    mutating func addPrompt(duplicating source: Prompt? = nil) -> Prompt {
        let id = UUID().uuidString
        var fields = source?.fields ?? Prompt.definition(id, name: String(localized: "新提示词"))
        if let source {
            fields["name"] = .string(String(localized: "\(source.name) 副本"))
            fields["id"] = nil
        }
        fields["identifier"] = .string(id)
        fields["system_prompt"] = .bool(false)
        fields["marker"] = .bool(false)
        let prompt = Prompt(id: id, fields: fields, enabled: source?.enabled ?? true)
        used.append(prompt)
        return prompt
    }

    mutating func update(_ prompt: Prompt) {
        if let index = used.firstIndex(where: { $0.id == prompt.id }) { used[index] = prompt }
        else if let index = unused.firstIndex(where: { $0.id == prompt.id }) { unused[index] = prompt }
    }

    mutating func assign(_ prompt: Prompt) {
        guard let index = unused.firstIndex(where: { $0.id == prompt.id }) else { return }
        used.append(unused.remove(at: index))
    }

    mutating func unassign(_ prompt: Prompt) {
        guard !prompt.isPinned, prompt.fields != nil, let index = used.firstIndex(where: { $0.id == prompt.id }) else { return }
        unused.append(used.remove(at: index))
    }

    mutating func remove(_ prompt: Prompt) {
        guard !prompt.isPinned else { return }
        used.removeAll { $0.id == prompt.id }
        unused.removeAll { $0.id == prompt.id }
    }

    func serialized() throws -> (raw: JSONValue, editedEnabledIDs: Set<String>, removedIDs: Set<String>) {
        var result = settings
        result["prompts"] = preset.raw["prompts"]
        result["prompt_order"] = preset.raw["prompt_order"]
        guard used != baselineUsed || unused != baselineUnused else { return (.object(result), [], []) }
        guard !hasMalformedOrder, preset.raw["prompts"] == nil || records != nil else {
            throw ContentEditingError.invalid(String(localized: "原预设的 prompts 或 prompt_order 不是数组，请先修复源 JSON。"))
        }
        if used.contains(where: { $0.fields == nil && $0.enabled }) {
            throw ContentEditingError.invalid(String(localized: "预设中启用的提示顺序引用了缺失的定义，请先补齐或关闭这些提示。"))
        }

        let prompts = used + unused
        let current = Dictionary(uniqueKeysWithValues: prompts.map { ($0.id, $0) })
        let original = Dictionary(uniqueKeysWithValues: (baselineUsed + baselineUnused).map { ($0.id, $0) })
        let removed = Set(original.keys).subtracting(current.keys)
        let editedEnabled = Set(prompts.filter { original[$0.id]?.enabled != $0.enabled }.map(\.id))
        let originalUsed = Set(baselineUsed.map(\.id))
        let newUsed = Set(used.map(\.id))
        let orderChanged = used.map(\.id) != baselineUsed.map(\.id) || !editedEnabled.isDisjoint(with: newUsed)
        var written: Set<String> = []

        func definition(_ prompt: Prompt, fields: [String: JSONValue]) -> JSONValue {
            var fields = fields
            if fields["identifier"]?.identifierValue == nil { fields["identifier"] = .string(prompt.id) }
            if editedEnabled.contains(prompt.id) || originalUsed.contains(prompt.id) != newUsed.contains(prompt.id) {
                fields["enabled"] = .bool(prompt.enabled)
            }
            return .object(fields)
        }

        var nextDefinitions: [JSONValue] = []
        for (index, value) in (records ?? []).enumerated() {
            guard value.objectValue != nil else { nextDefinitions.append(value); continue }
            let id = Self.id(of: value, index: index)
            guard let prompt = current[id], let fields = prompt.fields else { continue }
            // The runtime resolves the first definition. Keep any dormant
            // duplicate source intact unless the author removed that ID.
            nextDefinitions.append(written.insert(id).inserted ? definition(prompt, fields: fields) : value)
        }
        for prompt in prompts where !written.contains(prompt.id) {
            guard let fields = prompt.fields else { continue }
            // An unchanged referenced marker may have no definition in a
            // source-only prompt order. Preserve that compact representation.
            if records?.isEmpty == false, prompt.isMarker, original[prompt.id]?.fields == fields { continue }
            nextDefinitions.append(definition(prompt, fields: fields))
        }
        result["prompts"] = .array(nextDefinitions)
        if orderChanged || order.entries == nil && records?.isEmpty != false || !removed.isEmpty {
            result["prompt_order"] = order.replacing(used, removed: removed, changedEnabled: editedEnabled)
        }
        return (.object(result), editedEnabled, removed)
    }

    subscript(aliases aliases: [String]) -> JSONValue? {
        get { aliases.lazy.compactMap { settings[$0] }.first }
        set {
            let existing = aliases.filter { settings[$0] != nil }
            for key in existing.isEmpty ? Array(aliases.prefix(1)) : existing { settings[key] = newValue }
        }
    }

    private static func id(of value: JSONValue, index: Int) -> String {
        value["identifier"]?.identifierValue ?? value["id"]?.identifierValue ?? "prompt-\(index)"
    }

    private static func standardTitle(_ id: String) -> String {
        switch id {
        case "main": String(localized: "主提示词")
        case "nsfw": String(localized: "补充提示词")
        case "jailbreak": String(localized: "历史后提示词")
        case "worldInfoBefore": String(localized: "角色定义前的世界书")
        case "worldInfoAfter": String(localized: "角色定义后的世界书")
        case "personaDescription": String(localized: "人设卡")
        case "charDescription": String(localized: "角色描述")
        case "charPersonality": String(localized: "角色性格")
        case "scenario": String(localized: "情景")
        case "dialogueExamples": String(localized: "对话示例")
        case "chatHistory": String(localized: "聊天历史")
        default: id
        }
    }

    private struct Order {
        let groups: [JSONValue]?
        let selection: Int?
        let entries: [JSONValue]?
        let flat: Bool

        init(_ value: JSONValue?) {
            let groups = value?.arrayValue
            self.groups = groups
            flat = groups?.allSatisfy { $0["identifier"] != nil } ?? false
            if flat {
                selection = nil
                entries = groups
            } else {
                let index = groups.flatMap { ImportedPreset.promptOrderGroupIndex(in: $0) }
                selection = index
                entries = index.flatMap { groups?[$0]["order"]?.arrayValue }
            }
        }

        func replacing(_ prompts: [Prompt], removed: Set<String>, changedEnabled: Set<String>) -> JSONValue {
            let rows = entries ?? []
            let byID = Dictionary(rows.compactMap { value in value["identifier"]?.identifierValue.map { ($0, value) } },
                                  uniquingKeysWith: { first, _ in first })
            let ids = Set(prompts.map(\.id))
            var next = prompts.map { prompt -> JSONValue in
                var fields = byID[prompt.id]?.objectValue ?? ["identifier": .string(prompt.id)]
                if byID[prompt.id] == nil || changedEnabled.contains(prompt.id) {
                    fields["enabled"] = .bool(prompt.enabled)
                }
                return .object(fields)
            }
            var seen: Set<String> = []
            for row in rows {
                guard let id = row["identifier"]?.identifierValue else { next.append(row); continue }
                if !seen.insert(id).inserted, ids.contains(id) { next.append(row) }
            }
            if flat { return .array(next) }
            var groups = groups ?? []
            if let selection {
                var row = groups[selection].objectValue ?? [:]
                row["order"] = .array(next)
                groups[selection] = .object(row)
            } else {
                groups.append(.object(["character_id": .number(100001), "order": .array(next)]))
            }
            // Removing a definition also removes its references in alternate
            // groups without rewriting unrelated order or metadata.
            for index in groups.indices where index != selection && !removed.isEmpty {
                guard var group = groups[index].objectValue, let entries = group["order"]?.arrayValue else { continue }
                group["order"] = .array(entries.filter { entry in
                    guard let id = entry["identifier"]?.identifierValue else { return true }
                    return !removed.contains(id)
                })
                groups[index] = .object(group)
            }
            return .array(groups)
        }
    }
}

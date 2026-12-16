import Foundation
import CryptoKit

nonisolated struct APIProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String = ""
    var provider: APIProvider = .openAICompatible
    var endpoint: String = ""
    var model: String = ""
    var isEnabled: Bool = true
    var reasoning: APIReasoningConfiguration?
    var modelThinking: APIModelThinkingCapability?
    var compatibility: APICompatibilitySettings?
    var createdAt: Date = .now

}

nonisolated struct ImportedPreset: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var apiFamily: String
    var raw: JSONValue
    var importedAt: Date = .now
    var promptEnabledOverrides: [String: Bool] = [:]
    var importFingerprint: String?

    var generation: GenerationParameters {
        GenerationParameters(raw: raw)
    }

    var promptItems: [PresetPromptItem] {
        let prompts = raw["prompts"]?.arrayValue ?? []
        let definitions = prompts.isEmpty ? legacyPromptItems : prompts.enumerated().compactMap { index, node -> PresetPromptItem? in
            guard node.objectValue != nil else { return nil }
            let identifier = node["identifier"]?.identifierValue ?? node["id"]?.identifierValue ?? "prompt-\(index)"
            return PresetPromptItem(
                id: identifier,
                name: node["name"]?.stringValue?.nonEmpty ?? identifier,
                content: node["content"]?.stringValue ?? "",
                role: ChatMessage.Role(importedValue: node["role"]),
                enabled: node["enabled"]?.boolValue ?? true,
                marker: node["marker"]?.boolValue ?? false,
                raw: node
            )
        }
        guard let order = selectedPromptOrder, !prompts.isEmpty || !order.isEmpty else {
            var seen: Set<String> = []
            return definitions.filter { seen.insert($0.id).inserted }
        }
        // Keep the first definition for duplicate identifiers, just as the
        // previous linear lookup did, without rescanning it for every order row.
        var definitionsByID: [String: PresetPromptItem] = [:]
        definitionsByID.reserveCapacity(definitions.count)
        for item in definitions where definitionsByID[item.id] == nil {
            definitionsByID[item.id] = item
        }
        var seen: Set<String> = []
        return order.compactMap { entry in
            guard let identifier = entry["identifier"]?.identifierValue,
                  seen.insert(identifier).inserted,
                  var item = definitionsByID[identifier] ?? Self.dynamicMarker(identifier) else { return nil }
            item.enabled = entry["enabled"]?.boolValue ?? item.enabled
            return item
        }
    }

    /// List summaries need identities and order only, without projecting every
    /// prompt's text, role and raw metadata into a full display item.
    var promptItemCount: Int {
        let prompts = raw["prompts"]?.arrayValue ?? []
        guard !prompts.isEmpty else { return promptItems.count }
        let identifiers = Set(prompts.enumerated().compactMap { index, node -> String? in
            guard node.objectValue != nil else { return nil }
            return node["identifier"]?.identifierValue ?? node["id"]?.identifierValue ?? "prompt-\(index)"
        })
        guard let order = selectedPromptOrder else { return identifiers.count }
        var seen: Set<String> = []
        return order.reduce(into: 0) { count, entry in
            if let identifier = entry["identifier"]?.identifierValue,
               (identifiers.contains(identifier) || Self.dynamicMarker(identifier) != nil), seen.insert(identifier).inserted {
                count += 1
            }
        }
    }

    func isPromptEnabled(_ id: String) -> Bool {
        promptEnabledOverrides[id] ?? promptItems.first(where: { $0.id == id })?.enabled ?? false
    }

    var missingEnabledPromptCount: Int { missingEnabledPromptIdentifiers.count }

    var missingEnabledPromptIdentifiers: Set<String> {
        guard let order = selectedPromptOrder else { return [] }
        let prompts = raw["prompts"]?.arrayValue ?? []
        var definitions = Set(prompts.enumerated().compactMap { index, row -> String? in
            guard row.objectValue != nil else { return nil }
            return row["identifier"]?.identifierValue ?? row["id"]?.identifierValue ?? "prompt-\(index)"
        })
        if prompts.isEmpty { definitions.formUnion(["main", "nsfw", "jailbreak"]) }
        var seen: Set<String> = []
        return Set(order.compactMap { row -> String? in
            guard let id = row["identifier"]?.identifierValue,
                  seen.insert(id).inserted,
                  (promptEnabledOverrides[id] ?? row["enabled"]?.boolValue ?? true),
                  !definitions.contains(id), Self.dynamicMarker(id) == nil else { return nil }
            return id
        })
    }

    /// Order rows can refer to built-in dynamic content without exporting a
    /// duplicate definition. Only referenced known markers may be synthesized.
    private static func dynamicMarker(_ identifier: String) -> PresetPromptItem? {
        guard ["worldInfoBefore", "worldInfoAfter", "personaDescription", "charDescription",
               "charPersonality", "scenario", "dialogueExamples", "chatHistory"].contains(identifier) else { return nil }
        return PresetPromptItem(id: identifier, name: identifier, content: "", role: .system,
                                enabled: true, marker: true,
                                raw: .object(["identifier": .string(identifier), "marker": .bool(true),
                                              "role": .string("system"), "content": .string("")]))
    }

    mutating func setPromptEnabled(_ id: String, enabled: Bool) {
        guard promptItems.contains(where: { $0.id == id }) else { return }
        promptEnabledOverrides[id] = enabled
    }

    var selectedPromptOrder: [JSONValue]? {
        guard let orders = raw["prompt_order"]?.arrayValue else { return nil }
        // PromptManager's prompt-only export stores a flat order array.
        if orders.allSatisfy({ $0["identifier"] != nil }) { return orders }
        guard let index = Self.promptOrderGroupIndex(in: orders) else { return nil }
        return orders[index]["order"]?.arrayValue
    }

    static func promptOrderGroupIndex(in groups: [JSONValue]) -> Int? {
        let valid = groups.indices.filter { groups[$0]["order"]?.arrayValue != nil }
        return valid.first { groups[$0]["character_id"]?.identifierValue == "100001" }
            ?? valid.first { groups[$0]["character_id"]?.identifierValue == "100000" }
            ?? valid.first
    }

    private var legacyPromptItems: [PresetPromptItem] {
        let fields: [(String, String, JSONValue?)] = [
            ("main", String(localized: "主提示词"), raw["main_prompt"] ?? raw["system_prompt"] ?? raw.value(at: ["instruct", "system_prompt"])),
            ("nsfw", String(localized: "补充提示词"), raw["nsfw_prompt"]),
            ("jailbreak", String(localized: "历史后提示词"), raw["post_history_instructions"] ?? raw["jailbreak_prompt"]),
        ]
        return fields.compactMap { id, name, value in
            guard let content = value?.stringValue, !content.isEmpty else { return nil }
            return PresetPromptItem(id: id, name: name, content: content, role: .system, enabled: true, marker: false, raw: .object(["content": .string(content)]))
        }
    }
}

nonisolated struct PresetPromptItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let content: String
    let role: ChatMessage.Role
    var enabled: Bool
    let marker: Bool
    let raw: JSONValue

    var identifier: String { id }
    var injectionPosition: Int { raw["injection_position"]?.intValue ?? 0 }
    var injectionDepth: Int { max(0, raw["injection_depth"]?.intValue ?? 4) }
    var injectionOrder: Int { raw["injection_order"]?.intValue ?? 100 }
}

nonisolated struct GenerationParameters: Equatable, Sendable {
    let temperature: Double?
    let topP: Double?
    let maxTokens: Int?
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let seed: Int?
    let topK: Int?
    private(set) var stopSequences: [String]?
    let hasInvalidStopSequences: Bool
    let anthropicUseSystemPrompt: Bool?
    let geminiUseSystemPrompt: Bool?
    let reasoningEffort: String?
    let requestThoughts: Bool?

    init(raw: JSONValue) {
        temperature = raw["temperature"]?.doubleValue ?? raw["temp_openai"]?.doubleValue ?? raw["temp"]?.doubleValue
        topP = raw["top_p"]?.doubleValue ?? raw["top_p_openai"]?.doubleValue
        maxTokens = raw["max_tokens"]?.intValue ?? raw["openai_max_tokens"]?.intValue ?? raw["max_completion_tokens"]?.intValue
            ?? raw["max_new_tokens"]?.intValue ?? raw["amount_gen"]?.intValue
        frequencyPenalty = raw["frequency_penalty"]?.doubleValue ?? raw["freq_pen_openai"]?.doubleValue
        presencePenalty = raw["presence_penalty"]?.doubleValue ?? raw["pres_pen_openai"]?.doubleValue
        seed = raw["seed"]?.intValue
        topK = raw["top_k"]?.intValue ?? raw["top_k_openai"]?.intValue
        anthropicUseSystemPrompt = raw["claude_use_sysprompt"]?.boolValue ?? raw["anthropic_use_system_prompt"]?.boolValue
        geminiUseSystemPrompt = raw["use_sysprompt"]?.boolValue ?? raw["gemini_use_system_prompt"]?.boolValue
        reasoningEffort = raw["reasoning_effort"]?.stringValue
        requestThoughts = raw["show_thoughts"]?.boolValue ?? raw["request_thoughts"]?.boolValue
        switch raw["stop"] ?? raw["stop_sequences"] ?? raw["stopping_strings"] {
        case nil, .null?:
            stopSequences = nil
            hasInvalidStopSequences = false
        case let .string(text)?:
            stopSequences = [text]
            hasInvalidStopSequences = false
        case let .array(values)?:
            let strings = values.compactMap(\.stringValue)
            hasInvalidStopSequences = strings.count != values.count
            stopSequences = strings.count == values.count ? strings : nil
        default:
            stopSequences = nil
            hasInvalidStopSequences = true
        }
    }

    func mappingStopSequences(_ transform: (String) -> String) -> Self {
        var result = self
        result.stopSequences = stopSequences?.map(transform)
        return result
    }
}

nonisolated struct ImportedCharacter: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var raw: JSONValue
    var source: CharacterCardSource
    var isStarterExample: Bool?
    var importedAt: Date = .now
    var avatarData: Data?
    var worldBookEnabled: Bool = true
    var worldBookEntryOverrides: [String: Bool] = [:]
    var worldBookEntryModeOverrides: [String: WorldBookActivationMode] = [:]

    var data: JSONValue {
        raw["data"] ?? raw
    }

    var description: String {
        data["description"]?.stringValue ?? raw["description"]?.stringValue ?? ""
    }

    var personality: String {
        data["personality"]?.stringValue ?? raw["personality"]?.stringValue ?? ""
    }

    var scenario: String {
        data["scenario"]?.stringValue ?? raw["scenario"]?.stringValue ?? ""
    }

    var firstMessage: String {
        data["first_mes"]?.stringValue ?? raw["first_mes"]?.stringValue ?? ""
    }

    var alternateGreetings: [String] {
        (data["alternate_greetings"]?.arrayValue ?? raw["alternate_greetings"]?.arrayValue ?? [])
            .compactMap(\.stringValue)
    }

    /// Content-derived identities survive alternate greeting reordering. Identical
    /// entries are presented once, including duplicates of the default greeting.
    var greetings: [CharacterGreeting] {
        var seen: Set<String> = []
        var result: [CharacterGreeting] = []
        for (index, content) in ([firstMessage] + alternateGreetings).enumerated() where seen.insert(content).inserted {
            result.append(.init(content: content, number: result.count + 1, isDefault: index == 0))
        }
        return result
    }

    var exampleDialogue: String {
        data["mes_example"]?.stringValue ?? raw["mes_example"]?.stringValue ?? ""
    }

    var worldBookEntries: [WorldBookEntry] {
        guard let book = data["character_book"] ?? raw["character_book"] else { return [] }
        return WorldBookEntry.parseEntries(in: book)
    }

    var worldBookName: String {
        data.value(at: ["character_book", "name"])?.stringValue?.nonEmpty ?? "\(name)的世界书"
    }

    func isWorldBookEntryEnabled(_ id: String) -> Bool {
        worldBookEntryOverrides[id] ?? worldBookEntries.first(where: { $0.id == id })?.enabled ?? false
    }

    mutating func setWorldBookEntryEnabled(_ id: String, enabled: Bool) {
        guard let item = worldBookEntries.first(where: { $0.id == id }) else { return }
        worldBookEntryOverrides[id] = enabled == item.enabled ? nil : enabled
    }

    mutating func setWorldBookEntryMode(_ id: String, mode: WorldBookActivationMode) {
        guard let item = worldBookEntries.first(where: { $0.id == id }) else { return }
        worldBookEntryModeOverrides[id] = mode == item.activationMode ? nil : mode
    }

    var scriptTrees: [JSONValue] {
        return data.value(at: ["extensions", "tavern_helper", "scripts"])?.arrayValue
            ?? data.value(at: ["extensions", "TavernHelper_scripts"])?.arrayValue
            ?? []
    }
}

nonisolated struct CharacterGreeting: Identifiable, Equatable, Sendable {
    let id: String
    let content: String
    let number: Int
    let isDefault: Bool

    init(content: String, number: Int, isDefault: Bool) {
        self.content = content
        self.number = number
        self.isDefault = isDefault
        let digest = SHA256.hash(data: Data(content.utf8))
        id = "greeting-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Bounded plain text only: the selector never creates an HTML/JS runtime.
    var plainTextPreview: String {
        let text = MessageSnippet.plainText(content, limit: 16_384, strippingMarkdown: true)
        if text.isEmpty { return content.isEmpty ? String(localized: "空开场白") : String(localized: "HTML 或脚本内容") }
        return String(text.prefix(180)) + (text.count > 180 ? "…" : "")
    }
}

nonisolated enum MessageSnippet {
    static func plainText(_ content: String, limit: Int, strippingMarkdown: Bool = false) -> String {
        var text = String(content.prefix(limit))
        for pattern in [#"(?s)<!--.*?(?:-->|$)"#,
                        #"(?is)<(?:script|style)\b[^>]*>.*?(?:</(?:script|style)\s*>|$)"#,
                        #"<[^>]*>"#,
                        #"(?m)^```[^\n]*"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        for (entity, replacement) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"),
                                      ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        if strippingMarkdown { text = text.replacingOccurrences(of: #"[`*_#]"#, with: "", options: .regularExpression) }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CharacterCardSource: String, Codable, Equatable, Sendable {
    case json
    case pngChara
    case pngCCV3

    var title: String {
        switch self {
        case .json: "JSON"
        case .pngChara: "PNG · chara"
        case .pngCCV3: "PNG · ccv3"
        }
    }
}

nonisolated struct ImportedWorldBook: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var raw: JSONValue
    var importedAt: Date = .now

    var entryCount: Int {
        entries.count
    }

    var entries: [WorldBookEntry] { WorldBookEntry.parseEntries(in: raw) }
}

/// A shared projection for ST world-info JSON and embedded Character Book entries.
/// Unknown behavior fields remain available in `raw` for future adapters.
nonisolated enum WorldBookActivationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case constant, normal, vectorized

    var id: String { rawValue }
    var title: String {
        switch self {
        case .constant: String(localized: "常驻")
        case .normal: String(localized: "关键词")
        case .vectorized: String(localized: "向量")
        }
    }
}

nonisolated struct WorldBookEntry: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let content: String
    let keys: [String]
    let secondaryKeys: [String]
    let enabled: Bool
    let constant: Bool
    let vectorized: Bool
    let selective: Bool
    let selectiveLogic: Int
    let order: Int
    let insertionPosition: Int
    let depth: Int
    let role: ChatMessage.Role
    let caseSensitive: Bool?
    let matchWholeWords: Bool?
    let scanDepth: Int?
    let probability: Int
    let useProbability: Bool
    let raw: JSONValue

    var activationMode: WorldBookActivationMode {
        constant ? .constant : vectorized ? .vectorized : .normal
    }

    static func parseEntries(in book: JSONValue) -> [WorldBookEntry] {
        let nodes: [(String, JSONValue)]
        if let values = book["entries"]?.arrayValue {
            nodes = values.enumerated().map { (String($0.offset), $0.element) }
        } else if let values = book["entries"]?.objectValue {
            nodes = values.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { key in
                values[key].map { (key, $0) }
            }
        } else { return [] }
        var identifiers: Set<String> = []
        return nodes.compactMap { fallbackID, node in
            guard node.objectValue != nil else { return nil }
            let baseID = node["uid"]?.identifierValue ?? node["id"]?.identifierValue ?? fallbackID
            // Malformed duplicate IDs must not cause SwiftUI identity collisions.
            var id = baseID
            var suffix = 1
            while !identifiers.insert(id).inserted {
                id = "\(baseID)-\(suffix)"
                suffix += 1
            }
            let extensions = node["extensions"]
            let isCharacterBookEntry = node["keys"] != nil || node["insertion_order"] != nil || node["secondary_keys"] != nil
            let keys = JSONValue.stringArray(node["keys"] ?? node["key"])
            let name = node["name"]?.stringValue?.nonEmpty
                ?? node["comment"]?.stringValue?.nonEmpty
                ?? keys.first?.nonEmpty
                ?? String(localized: "条目 \(id)")
            let position = extensions?["position"]?.intValue
                ?? node["position"]?.intValue
                ?? (isCharacterBookEntry ? (node["position"]?.stringValue == "before_char" ? 0 : 1) : 0)
            return WorldBookEntry(
                id: id,
                name: name,
                content: node["content"]?.stringValue ?? "",
                keys: keys,
                secondaryKeys: JSONValue.stringArray(node["secondary_keys"] ?? node["keysecondary"]),
                enabled: node["enabled"]?.boolValue ?? extensions?["enabled"]?.boolValue
                    ?? !(node["disable"]?.boolValue ?? extensions?["disable"]?.boolValue ?? false),
                constant: node["constant"]?.boolValue ?? false,
                vectorized: node["vectorized"]?.boolValue ?? extensions?["vectorized"]?.boolValue ?? false,
                selective: node["selective"]?.boolValue ?? !isCharacterBookEntry,
                selectiveLogic: node["selectiveLogic"]?.intValue ?? extensions?["selectiveLogic"]?.intValue ?? 0,
                order: node["insertion_order"]?.intValue ?? node["order"]?.intValue ?? 100,
                insertionPosition: position,
                depth: max(0, node["depth"]?.intValue ?? extensions?["depth"]?.intValue ?? 4),
                role: ChatMessage.Role(importedValue: node["role"] ?? extensions?["role"]),
                caseSensitive: node["caseSensitive"]?.boolValue ?? node["case_sensitive"]?.boolValue ?? extensions?["case_sensitive"]?.boolValue,
                matchWholeWords: node["matchWholeWords"]?.boolValue ?? extensions?["match_whole_words"]?.boolValue,
                scanDepth: node["scanDepth"]?.intValue ?? extensions?["scan_depth"]?.intValue,
                probability: min(100, max(0, node["probability"]?.intValue ?? extensions?["probability"]?.intValue ?? 100)),
                useProbability: node["useProbability"]?.boolValue ?? extensions?["useProbability"]?.boolValue ?? true,
                raw: node
            )
        }
    }
}

nonisolated struct PlayerPersona: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var description: String
    var raw: JSONValue
    var avatarData: Data?

    var sourceIdentifier: String? { raw["avatar"]?.stringValue ?? raw["source_id"]?.identifierValue }
    var isDefault: Bool { raw["default"]?.boolValue ?? false }
    var position: Int { raw["position"]?.intValue ?? 0 }
    var depth: Int { max(0, raw["depth"]?.intValue ?? 2) }
    var role: ChatMessage.Role { ChatMessage.Role(importedValue: raw["role"]) }

    /// Accept ST settings (`power_user`), official persona backups, and the
    /// object returned by `/persona-get`. Image filenames are retained only;
    /// upstream backups do not include the avatar file itself.
    static func imported(from raw: JSONValue, fallbackName: String = String(localized: "玩家")) -> [PlayerPersona] {
        let source = raw["power_user"].flatMap { $0.objectValue != nil ? $0 : nil } ?? raw
        if let personas = source["personas"]?.objectValue {
            let descriptions = source["persona_descriptions"]?.objectValue ?? [:]
            let defaultID = source["default_persona"]?.identifierValue
            return personas.keys.sorted().compactMap { key in
                guard let name = personas[key]?.stringValue?.nonEmpty else { return nil }
                let descriptor = descriptions[key] ?? .object([:])
                var fields = descriptor.objectValue ?? [:]
                fields["avatar"] = .string(key)
                fields["name"] = .string(name)
                fields["default"] = .bool(key == defaultID)
                // Keep non-object legacy descriptors as well.
                if let description = descriptor.stringValue { fields["description"] = .string(description) }
                let personaRaw = JSONValue.object(fields)
                return PlayerPersona(
                    id: stableID(for: key),
                    name: name,
                    description: personaRaw["description"]?.stringValue ?? "",
                    raw: personaRaw,
                    avatarData: embeddedAvatar(in: personaRaw)
                )
            }
        }
        let personaRaw = raw["persona"].flatMap { $0.objectValue != nil ? $0 : nil }
            ?? (source["persona_description"] != nil ? source : raw)
        guard personaRaw.objectValue != nil else { return [] }
        let description = personaRaw["description"]?.stringValue ?? personaRaw["persona_description"]?.stringValue
        guard let description else { return [] }
        let name = personaRaw["name"]?.stringValue?.nonEmpty
            ?? personaRaw["username"]?.stringValue?.nonEmpty
            ?? raw["username"]?.stringValue?.nonEmpty
            ?? fallbackName
        let sourceID = personaRaw["avatar"]?.identifierValue ?? personaRaw["id"]?.identifierValue ?? "single:\(name)"
        return [PlayerPersona(
            id: personaRaw["id"]?.stringValue.flatMap(UUID.init(uuidString:)) ?? stableID(for: sourceID),
            name: name,
            description: description,
            raw: personaRaw,
            avatarData: embeddedAvatar(in: personaRaw)
        )]
    }

    private static func stableID(for source: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("tavern-pocket-persona:" + source).utf8)).prefix(16))
        // RFC 9562 version 8 allows application-defined deterministic IDs.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func embeddedAvatar(in raw: JSONValue) -> Data? {
        guard let encoded = raw["avatar_data"]?.stringValue ?? raw["avatarData"]?.stringValue ?? raw["avatar"]?.stringValue,
              !encoded.isEmpty else { return nil }
        if encoded.hasPrefix("data:image/"), let separator = encoded.firstIndex(of: ",") {
            return Data(base64Encoded: String(encoded[encoded.index(after: separator)...]))
        }
        if raw["avatar_data"] != nil || raw["avatarData"] != nil { return Data(base64Encoded: encoded) }
        return nil
    }
}

enum ScriptScope: String, Codable, CaseIterable, Sendable {
    case global
    case preset
    case character

    var title: String {
        switch self {
        case .global: String(localized: "全局")
        case .preset: String(localized: "预设")
        case .character: String(localized: "角色")
        }
    }
}

struct TavernScript: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var content: String
    var enabled: Bool
    var info: String
    var scope: ScriptScope
    var raw: JSONValue

    var isRunnable: Bool { enabled && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func flattened(from trees: [JSONValue], scope: ScriptScope) -> [TavernScript] {
        struct Node {
            let value: JSONValue
            let path: [Int]
            let enabled: Bool
        }
        var pending = trees.indices.reversed().map { Node(value: trees[$0], path: [$0], enabled: true) }
        var scripts: [TavernScript] = []
        while let node = pending.popLast() {
            guard let fields = node.value.objectValue else { continue }
            if fields["type"]?.stringValue == "folder" {
                let children = fields["scripts"]?.arrayValue ?? []
                let enabled = node.enabled && (fields["enabled"]?.boolValue ?? true)
                for offset in children.indices.reversed() {
                    pending.append(Node(value: children[offset], path: node.path + [offset], enabled: enabled))
                }
                continue
            }
            guard fields["type"]?.stringValue == "script" || fields["content"]?.stringValue != nil else { continue }
            let sourceName = fields["name"]?.stringValue?.nonEmpty
            let content = fields["content"]?.stringValue ?? ""
            let identity = fields["id"]?.identifierValue
                ?? stableID(scope: scope, path: node.path, name: sourceName ?? "未命名脚本", content: content)
            scripts.append(TavernScript(id: identity, name: sourceName ?? String(localized: "未命名脚本"),
                                        content: content, enabled: node.enabled && (fields["enabled"]?.boolValue ?? false),
                                        info: fields["info"]?.stringValue ?? "", scope: scope, raw: node.value))
        }
        return scripts
    }

    private static func stableID(scope: ScriptScope, path: [Int], name: String, content: String) -> String {
        let components = [scope.rawValue, path.map(String.init).joined(separator: "/"), name, content]
        // Length prefixes make arbitrary names/content unambiguous. The tree
        // path distinguishes identical scripts in separate folders or rows.
        let seed = components.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(seed.utf8))
        return "generated-" + digest.map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    nonisolated enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant

        init(importedValue: JSONValue?) {
            if let name = importedValue?.stringValue?.lowercased(), let role = Self(rawValue: name) {
                self = role
            } else {
                switch importedValue?.intValue {
                case 1: self = .user
                case 2: self = .assistant
                default: self = .system
                }
            }
        }
    }

    var id: UUID = UUID()
    var role: Role
    var content: String
    var reasoning: String?
    var generationState: MessageGenerationState?
    var variants: [ChatMessageVariant]?
    var selectedVariantIndex: Int?
    var createdAt: Date = .now
    var helperData: [String: JSONValue]?
    var helperExtra: [String: JSONValue]?
    var helperHidden: Bool?
    var helperName: String?
    var pinnedAt: Date?
    var generationError: String?
    var modelName: String?
    var isPinned: Bool { pinnedAt != nil }
}

nonisolated struct ConversationPreview: Codable, Equatable, Sendable {
    nonisolated enum Body: Codable, Equatable, Sendable {
        case text(String), reasoning, variables, html, message, empty
    }
    let isUser: Bool
    let body: Body
}

nonisolated struct ConversationPreviewSource: Equatable, Sendable {
    let message: ChatMessage
    let index: Int
    let depth: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.message, b = rhs.message
        return lhs.index == rhs.index && lhs.depth == rhs.depth && a.id == b.id
            && a.activeVariantID == b.activeVariantID && a.role == b.role
            && a.content == b.content && a.reasoning == b.reasoning
            && (a.helperData == nil) == (b.helperData == nil)
    }
}

nonisolated struct Conversation: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var characterID: UUID?
    var title: String = ItemNaming.defaultConversationTitle
    var usesDefaultTitle: Bool = true
    var isPinned: Bool = false
    var messages: [ChatMessage] = []
    var listPreview: ConversationPreview?
    var unreadAssistantReplyIDs: Set<UUID> = []
    var variables: [String: JSONValue] = [:]
    var selectedGreetingID: String?
    var createdAt: Date = .now
    var updatedAt: Date = .now

    var isAtOpening: Bool {
        messages.isEmpty || (messages.count == 1 && messages.first?.role == .assistant)
    }

    var previewSource: ConversationPreviewSource? {
        guard let index = messages.lastIndex(where: { $0.helperHidden != true }) else { return nil }
        return .init(message: messages[index], index: index, depth: messages.count - index - 1)
    }

    var hasUnreadAssistantReplies: Bool {
        guard !unreadAssistantReplyIDs.isEmpty else { return false }
        return messages.reversed().contains { message in
            guard message.role == .assistant else { return false }
            if let variants = message.variants, !variants.isEmpty {
                return variants.reversed().contains { $0.helperHidden != true && unreadAssistantReplyIDs.contains($0.id) }
            }
            return message.helperHidden != true && unreadAssistantReplyIDs.contains(message.id)
        }
    }

    mutating func recordUnreadAssistantReply(_ replyID: UUID) {
        unreadAssistantReplyIDs.insert(replyID)
    }

    mutating func markAssistantRepliesRead(_ replyIDs: Set<UUID>) {
        unreadAssistantReplyIDs.subtract(replyIDs)
    }
}

nonisolated struct SillyTavernSettings: Codable, Equatable, Sendable {
    var raw: JSONValue
    var importedAt: Date = .now

    var userName: String? { raw["username"]?.stringValue }
    var selectedAPI: String? { raw["main_api"]?.stringValue }
    var personas: [PlayerPersona] { PlayerPersona.imported(from: raw) }
    var playerPersonas: [PlayerPersona] { personas }
    var selectedPersonaID: UUID? {
        let selectedAvatar = raw["user_avatar"]?.stringValue
        if let selectedAvatar, let selected = personas.first(where: { $0.sourceIdentifier == selectedAvatar }) {
            return selected.id
        }
        return personas.first(where: \.isDefault)?.id
    }
    var tavernHelperGlobalScriptTrees: [JSONValue] {
        raw.value(at: ["extension_settings", "tavern_helper", "script", "scripts"])?.arrayValue
            ?? raw.value(at: ["extension_settings", "TavernHelper", "script", "scripts"])?.arrayValue
            ?? []
    }
}

nonisolated struct AppState: Codable, Equatable, Sendable {
    var userName: String = "User"
    var theme: AppTheme = .blue
    var chatAppearance: ChatAppearance?
    var importedTheme: JSONValue?
    var chatBackground: ChatBackgroundSettings?
    var chatTools: ChatToolsConfiguration?
    var speechPlayback: SpeechPlaybackConfiguration?
    var developerMode: Bool?
    var advancedDeveloperMode: Bool?
    var generationLoggingEnabled: Bool?
    var profiles: [APIProfile] = []
    var selectedProfileID: UUID?
    var presets: [ImportedPreset] = []
    var selectedPresetID: UUID?
    var characters: [ImportedCharacter] = []
    var hasInstalledStarterAvatars = false
    var characterDrafts: [ImportedCharacter] = []
    var selectedCharacterID: UUID?
    var worldBooks: [ImportedWorldBook] = []
    var selectedWorldBookIDs: Set<UUID> = []
    var conversations: [Conversation] = [Conversation()]
    var selectedConversationID: UUID?
    var importedSettings: SillyTavernSettings?
    var personas: [PlayerPersona] = []
    var selectedPersonaID: UUID?
    var regexEnabledOverrides: [String: Bool] = [:]
    var helperVariables: [String: [String: JSONValue]] = [:]
    var pendingHelperGenerationVariables: [String: HelperGenerationVariables] = [:]
    var runtimeSettings: TavernHelperConfiguration?
    var scriptEnabledOverrides: [String: Bool] = [:]
    var hiddenScriptIDs: Set<String> = []
    /// Explicit compatibility for cards whose opening UI resets the conversation.
    /// Missing in existing archives means disabled for every card.
    var greetingResetCharacterIDs: Set<UUID>?

    init() {
        selectedConversationID = conversations.first?.id
    }

    enum CodingKeys: String, CodingKey {
        case userName, theme, chatAppearance, importedTheme, chatBackground, chatTools, developerMode, profiles, selectedProfileID, presets, selectedPresetID
        case characters, hasInstalledStarterAvatars, characterDrafts, selectedCharacterID, worldBooks, selectedWorldBookIDs, pendingHelperGenerationVariables
        case conversations, selectedConversationID, importedSettings, personas, selectedPersonaID, regexEnabledOverrides, helperVariables, runtimeSettings, scriptEnabledOverrides, hiddenScriptIDs
        case greetingResetCharacterIDs, speechPlayback
        case advancedDeveloperMode, generationLoggingEnabled
    }

    private enum LegacyGenerationKeys: String, CodingKey { case helperGenerationVariables }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        scriptEnabledOverrides = try values.decodeIfPresent([String: Bool].self, forKey: .scriptEnabledOverrides) ?? [:]
        hiddenScriptIDs = try values.decodeIfPresent(Set<String>.self, forKey: .hiddenScriptIDs) ?? []
        greetingResetCharacterIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .greetingResetCharacterIDs)
        runtimeSettings = try values.decodeIfPresent(TavernHelperConfiguration.self, forKey: .runtimeSettings)
        regexEnabledOverrides = try values.decodeIfPresent([String: Bool].self, forKey: .regexEnabledOverrides) ?? [:]
        helperVariables = try values.decodeIfPresent([String: [String: JSONValue]].self, forKey: .helperVariables) ?? [:]
        let pending = try values.decodeIfPresent([String: HelperGenerationVariables].self, forKey: .pendingHelperGenerationVariables) ?? [:]
        pendingHelperGenerationVariables = Dictionary(pending.values.map { ($0.conversationID.uuidString, $0) }, uniquingKeysWith: { _, latest in latest })
        let legacy = try decoder.container(keyedBy: LegacyGenerationKeys.self)
        if !values.contains(.pendingHelperGenerationVariables),
           let value = try legacy.decodeIfPresent(HelperGenerationVariables.self, forKey: .helperGenerationVariables),
           pendingHelperGenerationVariables[value.conversationID.uuidString] == nil {
            pendingHelperGenerationVariables[value.conversationID.uuidString] = value
        }
        userName = try values.decodeIfPresent(String.self, forKey: .userName) ?? "User"
        theme = try values.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .blue
        chatAppearance = try values.decodeIfPresent(ChatAppearance.self, forKey: .chatAppearance)
        importedTheme = try values.decodeIfPresent(JSONValue.self, forKey: .importedTheme)
        chatBackground = try values.decodeIfPresent(ChatBackgroundSettings.self, forKey: .chatBackground)
        chatTools = try values.decodeIfPresent(ChatToolsConfiguration.self, forKey: .chatTools)
        speechPlayback = try values.decodeIfPresent(SpeechPlaybackConfiguration.self, forKey: .speechPlayback)
        developerMode = try values.decodeIfPresent(Bool.self, forKey: .developerMode)
        advancedDeveloperMode = try values.decodeIfPresent(Bool.self, forKey: .advancedDeveloperMode)
        generationLoggingEnabled = try values.decodeIfPresent(Bool.self, forKey: .generationLoggingEnabled)
        profiles = try values.decodeIfPresent([APIProfile].self, forKey: .profiles) ?? []
        selectedProfileID = try values.decodeIfPresent(UUID.self, forKey: .selectedProfileID)
        presets = try values.decodeIfPresent([ImportedPreset].self, forKey: .presets) ?? []
        selectedPresetID = try values.decodeIfPresent(UUID.self, forKey: .selectedPresetID)
        characters = try values.decodeIfPresent([ImportedCharacter].self, forKey: .characters) ?? []
        hasInstalledStarterAvatars = try values.decodeIfPresent(Bool.self, forKey: .hasInstalledStarterAvatars) ?? false
        characterDrafts = try values.decodeIfPresent([ImportedCharacter].self, forKey: .characterDrafts) ?? []
        selectedCharacterID = try values.decodeIfPresent(UUID.self, forKey: .selectedCharacterID)
        worldBooks = try values.decodeIfPresent([ImportedWorldBook].self, forKey: .worldBooks) ?? []
        selectedWorldBookIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .selectedWorldBookIDs) ?? []
        conversations = try values.decodeIfPresent([Conversation].self, forKey: .conversations) ?? [Conversation()]
        selectedConversationID = try values.decodeIfPresent(UUID.self, forKey: .selectedConversationID) ?? conversations.first?.id
        importedSettings = try values.decodeIfPresent(SillyTavernSettings.self, forKey: .importedSettings)
        personas = try values.decodeIfPresent([PlayerPersona].self, forKey: .personas) ?? importedSettings?.personas ?? []
        if values.contains(.selectedPersonaID) {
            // An explicit null is the user's choice to use the plain player name.
            selectedPersonaID = try values.decodeIfPresent(UUID.self, forKey: .selectedPersonaID)
        } else {
            let migratedID = importedSettings?.selectedPersonaID
            selectedPersonaID = personas.first(where: { $0.id == migratedID })?.id
        }
    }
}

extension ImportedPreset {
    nonisolated enum CodingKeys: String, CodingKey {
        case id, name, apiFamily, raw, importedAt, promptEnabledOverrides, importFingerprint
    }

    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        apiFamily = try values.decodeIfPresent(String.self, forKey: .apiFamily) ?? "generic"
        raw = try values.decode(JSONValue.self, forKey: .raw)
        importedAt = try values.decodeIfPresent(Date.self, forKey: .importedAt) ?? .now
        promptEnabledOverrides = try values.decodeIfPresent([String: Bool].self, forKey: .promptEnabledOverrides) ?? [:]
        importFingerprint = try values.decodeIfPresent(String.self, forKey: .importFingerprint)
    }
}

extension ImportedCharacter {
    nonisolated enum CodingKeys: String, CodingKey {
        case id, name, raw, source, isStarterExample, importedAt, avatarData, worldBookEnabled, worldBookEntryOverrides, worldBookEntryModeOverrides
    }

    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        raw = try values.decode(JSONValue.self, forKey: .raw)
        source = try values.decodeIfPresent(CharacterCardSource.self, forKey: .source) ?? .json
        isStarterExample = try values.decodeIfPresent(Bool.self, forKey: .isStarterExample)
        importedAt = try values.decodeIfPresent(Date.self, forKey: .importedAt) ?? .now
        avatarData = try values.decodeIfPresent(Data.self, forKey: .avatarData)
        // Retained as a decoding/encoding compatibility field. Embedded books
        // now always participate; individual source states/overrides control use.
        _ = try values.decodeIfPresent(Bool.self, forKey: .worldBookEnabled)
        worldBookEnabled = true
        worldBookEntryOverrides = try values.decodeIfPresent([String: Bool].self, forKey: .worldBookEntryOverrides) ?? [:]
        // A mode introduced by a newer app must not make the entire archive
        // unreadable. Unsupported preferences fall back to the untouched source.
        let modeNames = try values.decodeIfPresent([String: String].self, forKey: .worldBookEntryModeOverrides) ?? [:]
        worldBookEntryModeOverrides = modeNames.compactMapValues(WorldBookActivationMode.init(rawValue:))
    }
}

extension Conversation {
    nonisolated enum CodingKeys: String, CodingKey {
        case id, characterID, title, usesDefaultTitle, isPinned, messages, listPreview, unreadAssistantReplyIDs, variables, selectedGreetingID, createdAt, updatedAt
    }

    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        characterID = try values.decodeIfPresent(UUID.self, forKey: .characterID)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ItemNaming.defaultConversationTitle
        isPinned = try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        messages = try values.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        listPreview = try? values.decode(ConversationPreview.self, forKey: .listPreview)
        unreadAssistantReplyIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .unreadAssistantReplyIDs) ?? []
        usesDefaultTitle = try values.decodeIfPresent(Bool.self, forKey: .usesDefaultTitle)
            ?? (ItemNaming.isDefaultConversationTitle(title) && !messages.contains { $0.role == .user })
        variables = try values.decodeIfPresent([String: JSONValue].self, forKey: .variables) ?? [:]
        selectedGreetingID = try values.decodeIfPresent(String.self, forKey: .selectedGreetingID)
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

extension String {
    nonisolated var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

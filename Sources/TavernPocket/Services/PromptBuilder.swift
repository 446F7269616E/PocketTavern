import Foundation

struct APIChatMessage: Codable, Equatable, Sendable {
    let role: ChatMessage.Role
    let content: String
}

/// Assembles a request from imported data without changing the source format.
actor PromptBuilder {
    func messages(
        conversation: Conversation,
        character: ImportedCharacter?,
        worldBooks: [ImportedWorldBook],
        preset: ImportedPreset?,
        userName: String,
        persona: PlayerPersona? = nil,
        settings: SillyTavernSettings? = nil,
        generationType: String = "normal",
        templateVariables: JSONValue = .object([:]),
        allowsTemplates: Bool = false,
        templateWorldBooks: [ImportedWorldBook]? = nil,
        scriptPrompts: [ScriptPromptInjection] = [],
        historyTransform: (@Sendable (ChatMessage, Int) async -> String)? = nil,
        worldInfoTransform: (@Sendable (String, Int?) async -> String)? = nil,
        worldInfoObserver: (@Sendable (JSONValue) -> Void)? = nil
    ) async throws -> [APIChatMessage] {
        guard (preset?.missingEnabledPromptCount ?? 0) == 0 else {
            throw PromptTemplateError.invalid(String(localized: "预设中启用的提示顺序引用了缺失的定义，请重新导入完整预设。"))
        }
        let context = PromptContext(character: character, userName: userName, persona: persona)
        let enabledSources = promptSources(preset: preset).filter { source in
            let triggers = JSONValue.stringArray(source.raw["injection_trigger"])
            return source.enabled && (triggers.isEmpty || triggers.contains(generationType))
        }
        let includesHistory = enabledSources.contains { $0.id == "chatHistory" }
        let sources = enabledSources.filter { source in
            if source.id == "chatHistory" { return true }
            if source.id == "personaDescription", let persona {
                // Author's Note positions have no anchor in this host. A
                // relative preset marker uses the persona's configured depth.
                if [2, 3, 9].contains(persona.position) { return false }
                if persona.position == 4 { return includesHistory }
            }
            return !source.isInChat || includesHistory
        }
        let characterSourceContent: [String: String] = [
            "charDescription": character?.description ?? "",
            "charPersonality": formatted(character?.personality ?? "", using: preset?.raw["personality_format"]?.stringValue, context: context),
            "scenario": formatted(character?.scenario ?? "", using: preset?.raw["scenario_format"]?.stringValue, context: context),
            "personaDescription": persona?.description ?? "",
        ]
        func expandedSource(_ source: PromptSource, values: [String: String]) -> String {
            let original = values[source.id] ?? source.content
            let content = cardOverride(for: source, original: original, character: character, settings: settings)
            return context.expand(content, values: values.merging(["original": original]) { _, new in new })
        }
        var includesWorldBefore = sources.contains { $0.id == "worldInfoBefore" }
        var includesWorldAfter = sources.contains { $0.id == "worldInfoAfter" }
        var outletNames: Set<String> = []
        var hasDynamicOutlets = false
        // Custom preset prompts can consume a lore block explicitly even
        // when its default marker is turned off or moved out of the order.
        for source in sources {
            guard !["worldInfoBefore", "worldInfoAfter", "chatHistory", "dialogueExamples"].contains(source.id) else { continue }
            let text = expandedSource(source, values: characterSourceContent)
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            includesWorldBefore = includesWorldBefore || text.range(of: #"\{\{\s*(?:worldInfoBefore|wiBefore|loreBefore)\s*\}\}"#, options: options) != nil
            includesWorldAfter = includesWorldAfter || text.range(of: #"\{\{\s*(?:worldInfoAfter|wiAfter|loreAfter)\s*\}\}"#, options: options) != nil
            if Self.supportsOutlets(source.id) {
                outletNames.formUnion(WorldInfoOutlets.names(in: text))
                hasDynamicOutlets = hasDynamicOutlets || (allowsTemplates && text.contains("<%"))
            }
        }
        let destinations = WorldInfoDestinations(before: includesWorldBefore,
                                                after: includesWorldAfter,
                                                examples: sources.contains { $0.id == "dialogueExamples" },
                                                history: includesHistory, outletNames: outletNames,
                                                hasDynamicOutlets: hasDynamicOutlets)
        let renderer = PromptTemplateRenderer()
        let directory = PromptTemplateBookDirectory {
            Self.templateBooks(character: character, worldBooks: worldBooks,
                               availableBooks: templateWorldBooks ?? worldBooks, context: context)
        }
        func render(_ inputs: [PromptTemplateInput], isolation: isolated (any Actor)? = #isolation) async throws -> [String] {
            return try await renderer.render(inputs, variables: templateVariables, books: directory.value(for: inputs),
                                                                  primaryWorldbook: character?.worldBookName, allowsTemplates: allowsTemplates)
        }
        let historyRows = conversation.messages.enumerated().filter { _, message in
            guard message.helperHidden != true else { return false }
            // Reasoning and recovered variable-only records are metadata. Neither
            // should introduce an empty assistant turn into a model request.
            return message.role != .assistant || !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let selectedScriptPrompts = scriptPrompts.filter {
            ($0.position == .inChat && includesHistory) || ($0.shouldScan && destinations.hasDestination)
        }
        let renderedScriptPrompts = try await render(selectedScriptPrompts.map { PromptTemplateInput(text: context.expand($0.content)) })
        let scripts = zip(selectedScriptPrompts, renderedScriptPrompts)
        let lore = try await WorldInfoSelector().select(history: historyRows.map(\.element), character: character,
                                                       worldBooks: worldBooks, context: context, settings: settings,
                                                       contextSize: preset?.raw["openai_max_context"]?.intValue ?? preset?.raw["max_context"]?.intValue,
                                                       generationType: generationType, destinations: destinations,
                                                       additionalScanText: scripts.compactMap { $0.0.shouldScan ? $0.1 : nil },
                                                       templateVariables: templateVariables, allowsTemplates: allowsTemplates,
                                                       templateBooks: directory, renderer: renderer, transform: worldInfoTransform,
                                                       observer: worldInfoObserver)
        let sentHistoryRows = includesHistory ? historyRows : []
        var historyInputs: [PromptTemplateInput] = []
        historyInputs.reserveCapacity(sentHistoryRows.count)
        for row in sentHistoryRows {
            try Task.checkCancellation()
            let text = await historyTransform?(row.element, conversation.messages.count - row.offset - 1) ?? row.element.content
            historyInputs.append(PromptTemplateInput(text: context.expand(text), messageIndex: row.offset - 1))
        }
        let historyText = try await render(historyInputs)
        let history = zip(sentHistoryRows, historyText).map { APIChatMessage(role: $0.0.element.role, content: $0.1) }
        let characterNote = character?.data["extensions"]?["depth_prompt"]
        let utilityText = try await render([
            PromptTemplateInput(text: context.expand(includesHistory ? preset?.raw["new_chat_prompt"]?.stringValue ?? "" : "")),
            PromptTemplateInput(text: context.expand(destinations.examples ? preset?.raw["new_example_chat_prompt"]?.stringValue ?? "" : "")),
            PromptTemplateInput(text: context.expand(includesHistory ? characterNote?["prompt"]?.stringValue ?? "" : "")),
        ])
        let newChat = nonEmptyMessage(utilityText[0], role: .system)
        let exampleText = try await render([PromptTemplateInput(text: context.expand(destinations.examples ? character?.exampleDialogue ?? "" : ""))])
        let examples = (lore.exampleBefore + [exampleText[0]] + lore.exampleAfter).flatMap {
            DialogueExampleParser.messages(from: $0, characterName: context.characterName,
                                          cardName: character?.name, userName: context.userName, newChatPrompt: utilityText[1])
        }
        let beforeLore = formatWorldInfo(lore.before.joined(separator: "\n\n"), preset: preset)
        let afterLore = formatWorldInfo(lore.after.joined(separator: "\n\n"), preset: preset)
        let sourceContent = characterSourceContent.merging([
            "worldInfoBefore": beforeLore, "wiBefore": beforeLore, "loreBefore": beforeLore,
            "worldInfoAfter": afterLore, "wiAfter": afterLore, "loreAfter": afterLore,
        ]) { _, new in new }
        var injections = lore.injections
        injections += nonEmptyMessage(utilityText[2], role: ChatMessage.Role(importedValue: characterNote?["role"])).map {
            PromptInjection(message: $0, depth: max(0, characterNote?["depth"]?.intValue ?? 4), order: 100, isExtension: true)
        }
        if includesHistory {
            for (source, text) in scripts where source.position == .inChat {
                injections += nonEmptyMessage(text, role: source.role).map {
                    PromptInjection(message: $0, depth: source.depth, order: 100, isExtension: true)
                }
            }
        }
        var resolved: [(PromptSource, [APIChatMessage])] = []
        let sourceTexts = sources.map { expandedSource($0, values: sourceContent) }
        // Worldbook fragments have already been evaluated with their own book
        // identity. Do not execute their generated output for a second time.
        let templateIndices = sources.indices.filter {
            !["worldInfoBefore", "worldInfoAfter", "chatHistory", "dialogueExamples"].contains(sources[$0].id)
        }
        let renderedSources = try await render(templateIndices.map { PromptTemplateInput(text: sourceTexts[$0]) })
        let renderedByIndex = Dictionary(uniqueKeysWithValues: zip(templateIndices, renderedSources))
        for (index, source) in sources.enumerated() {
            let messages: [APIChatMessage]
            switch source.id {
            case "chatHistory": messages = []
            case "dialogueExamples": messages = examples
            default:
                let expanded = renderedByIndex[index] ?? sourceTexts[index]
                let content = Self.supportsOutlets(source.id) ? WorldInfoOutlets.expand(expanded, values: lore.outlets) : expanded
                messages = nonEmptyMessage(content, role: source.role)
            }
            if source.id == "personaDescription", let persona, persona.position == 4, !source.isInChat {
                injections += messages.map { PromptInjection(message: APIChatMessage(role: persona.role, content: $0.content), depth: persona.depth, order: 100, isExtension: true) }
            } else if source.isInChat && source.id != "chatHistory" {
                injections += messages.map { PromptInjection(message: $0, depth: max(0, source.raw["injection_depth"]?.intValue ?? 4), order: source.raw["injection_order"]?.intValue ?? 100) }
            } else { resolved.append((source, messages)) }
        }
        return resolved.flatMap { source, messages in
            source.id == "chatHistory" ? newChat + injected(history: history, injections: injections) : messages
        }
    }

    private static func supportsOutlets(_ identifier: String) -> Bool {
        !["charDescription", "charPersonality", "scenario", "personaDescription",
          "worldInfoBefore", "worldInfoAfter", "chatHistory", "dialogueExamples"].contains(identifier)
    }

    private static func templateBooks(character: ImportedCharacter?, worldBooks: [ImportedWorldBook],
                                      availableBooks: [ImportedWorldBook], context: PromptContext) -> JSONValue {
        func entries(_ entries: [WorldBookEntry]) -> JSONValue {
            .array(entries.map { .object(["id": .string($0.id), "uid": Int($0.id).map { .number(Double($0)) } ?? .null,
                                         "name": .string($0.name), "content": .string(context.expand($0.content))]) })
        }
        var values: [JSONValue] = []
        if let character { values.append(.object(["name": .string(character.worldBookName), "enabled": .bool(true), "entries": entries(character.worldBookEntries)])) }
        let selected = Set(worldBooks.map(\.id))
        values += availableBooks.map { .object(["name": .string($0.name), "enabled": .bool(selected.contains($0.id)), "entries": entries($0.entries)]) }
        return .array(values)
    }

    private func promptSources(preset: ImportedPreset?) -> [PromptSource] {
        let imported = preset?.promptItems ?? []
        let overrides = preset?.promptEnabledOverrides ?? [:]
        if preset?.raw["prompts"]?.arrayValue?.isEmpty == false {
            return imported.map { item in
                PromptSource(id: item.id, content: item.content, role: item.role,
                             enabled: overrides[item.id] ?? item.enabled, raw: item.raw)
            }
        }
        let raw = preset?.raw ?? .object([:])
        var content: [String: String] = [:]
        content["main"] = imported.first(where: { $0.id == "main" })?.content
            ?? raw["main_prompt"]?.stringValue ?? raw["system_prompt"]?.stringValue
            ?? "Write the next reply as {{char}} in a conversation with {{user}}."
        content["nsfw"] = raw["nsfw_prompt"]?.stringValue ?? ""
        content["jailbreak"] = raw["post_history_instructions"]?.stringValue ?? raw["jailbreak_prompt"]?.stringValue ?? ""
        let identifiers = ["main", "worldInfoBefore", "personaDescription", "charDescription", "charPersonality",
                           "scenario", "nsfw", "worldInfoAfter", "dialogueExamples", "chatHistory", "jailbreak"]
        let slots = identifiers.map { identifier in
            PromptSource(id: identifier, content: content[identifier] ?? "", role: .system,
                         enabled: overrides[identifier] ?? imported.first(where: { $0.id == identifier })?.enabled ?? true,
                         raw: .object([:]))
        }
        guard let order = preset?.selectedPromptOrder, !order.isEmpty else { return slots }
        let directory = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
        var seen: Set<String> = []
        return order.compactMap { row in
            guard let identifier = row["identifier"]?.identifierValue, let slot = directory[identifier],
                  seen.insert(identifier).inserted else { return nil }
            return PromptSource(id: identifier, content: slot.content, role: slot.role,
                                enabled: overrides[identifier] ?? row["enabled"]?.boolValue ?? slot.enabled, raw: slot.raw)
        }
    }

    private func cardOverride(for source: PromptSource, original: String, character: ImportedCharacter?, settings: SillyTavernSettings?) -> String {
        guard source.raw["forbid_overrides"]?.boolValue != true else { return original }
        let preferences = settings?.raw["power_user"]
        switch source.id {
        case "main" where preferences?["prefer_character_prompt"]?.boolValue != false:
            return character?.data["system_prompt"]?.stringValue?.nonEmpty ?? original
        case "jailbreak", "post_history_instructions":
            guard preferences?["prefer_character_jailbreak"]?.boolValue != false else { return original }
            return character?.data["post_history_instructions"]?.stringValue?.nonEmpty ?? original
        default: return original
        }
    }

    private func formatted(_ value: String, using format: String?, context: PromptContext) -> String {
        guard !value.isEmpty, let format = format?.nonEmpty else { return value }
        return context.expand(format)
    }

    private func formatWorldInfo(_ content: String, preset: ImportedPreset?) -> String {
        guard !content.isEmpty else { return "" }
        guard let format = preset?.raw["wi_format"]?.stringValue,
              !format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return content }
        return format.replacingOccurrences(of: "{0}", with: content)
    }

    private func injected(history: [APIChatMessage], injections: [PromptInjection]) -> [APIChatMessage] {
        guard !injections.isEmpty else { return history }
        let byDepth = Dictionary(grouping: injections) { max(0, $0.depth) }
        var output: [APIChatMessage] = []
        output.reserveCapacity(history.count + injections.count)
        var cursor = history.startIndex
        // Clamp the insertion point only. Distinct depths can share the
        // beginning of a short chat without sharing their order or role groups.
        for (depth, prompts) in byDepth.sorted(by: { $0.key > $1.key }) {
            let boundary = max(0, history.count - depth)
            output.append(contentsOf: history[cursor..<boundary])
            output.append(contentsOf: orderedInjections(prompts))
            cursor = boundary
        }
        output.append(contentsOf: history[cursor...])
        return output
    }

    private func orderedInjections(_ prompts: [PromptInjection]) -> [APIChatMessage] {
        let byOrder = Dictionary(grouping: prompts, by: \.order)
        var messages: [APIChatMessage] = []
        for (_, entries) in byOrder.sorted(by: { $0.key < $1.key }) {
            let byRole = Dictionary(grouping: entries, by: \.message.role)
            for role in [ChatMessage.Role.assistant, .user, .system] {
                guard let group = byRole[role] else { continue }
                let ordered = group.filter { !$0.isExtension } + group.filter(\.isExtension)
                let content = ordered.map(\.message.content).filter {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if !content.isEmpty {
                    messages.append(APIChatMessage(role: role, content: content.joined(separator: "\n")))
                }
            }
        }
        return messages
    }

    private func nonEmptyMessage(_ content: String, role: ChatMessage.Role) -> [APIChatMessage] {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? [] : [APIChatMessage(role: role, content: content)]
    }
}

nonisolated private struct PromptSource {
    let id: String
    let content: String
    let role: ChatMessage.Role
    let enabled: Bool
    let raw: JSONValue

    var isInChat: Bool { raw["injection_position"]?.intValue == 1 }
}

nonisolated struct PromptInjection {
    let message: APIChatMessage
    let depth: Int
    let order: Int
    var isExtension = false
}

nonisolated struct PromptContext {
    let characterName: String
    let userName: String
    let values: [String: String]

    init(character: ImportedCharacter?, userName: String, persona: PlayerPersona?) {
        characterName = character?.promptName ?? "Assistant"
        self.userName = persona?.name.nonEmpty ?? userName.nonEmpty ?? "User"
        values = [
            "description": character?.description ?? "", "personality": character?.personality ?? "",
            "scenario": character?.scenario ?? "", "persona": persona?.description ?? "",
            "mesexamples": character?.exampleDialogue ?? "", "chardescription": character?.description ?? "",
            "charpersonality": character?.personality ?? "", "personadescription": persona?.description ?? "",
            "charprompt": character?.data["system_prompt"]?.stringValue ?? "",
            "charjailbreak": character?.data["post_history_instructions"]?.stringValue ?? "",
            "charinstruction": character?.data["post_history_instructions"]?.stringValue ?? "",
            "chardepthprompt": character?.data["extensions"]?["depth_prompt"]?["prompt"]?.stringValue ?? "",
            "charcreatornotes": character?.data["creator_notes"]?.stringValue ?? "",
            "charversion": character?.data["character_version"]?.stringValue ?? "",
            "mesexamplesraw": character?.exampleDialogue ?? "",
        ]
    }

    func expand(_ text: String, values additionalValues: [String: String] = [:]) -> String {
        MacroExpander.expand(text, character: characterName, user: userName, values: values.merging(additionalValues) { _, new in new })
    }
}

nonisolated enum MacroExpander {
    static func expand(_ text: String, character: ImportedCharacter?, userName: String, persona: PlayerPersona? = nil) -> String {
        PromptContext(character: character, userName: userName, persona: persona).expand(text)
    }

    /// Data macros are expanded; unsupported executable macros remain literal.
    static func expand(_ text: String, character: String, user: String, values: [String: String] = [:]) -> String {
        var substitutions = values.reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        substitutions["char"] = character
        substitutions["user"] = user
        var result = text
        for _ in 0..<4 {
            var output = ""
            var cursor = result.startIndex
            while let opening = result.range(of: "{{", range: cursor..<result.endIndex) {
                output += result[cursor..<opening.lowerBound]
                guard let closing = result.range(of: "}}", range: opening.upperBound..<result.endIndex) else {
                    cursor = opening.lowerBound
                    break
                }
                let token = result[opening.upperBound..<closing.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let scalars = Array(token.unicodeScalars)
                let valid = scalars.first.map { (65...90).contains($0.value) || (97...122).contains($0.value) } == true
                    && scalars.dropFirst().allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value)
                        || (48...57).contains($0.value) || $0.value == 95 }
                if valid, let replacement = substitutions[token.lowercased()] {
                    output += replacement
                    cursor = closing.upperBound
                } else {
                    output += "{"
                    cursor = result.index(after: opening.lowerBound)
                }
            }
            output += result[cursor...]
            if output == result { break }
            result = output
        }
        return result
    }
}

/// Plain/data-macro prompts never parse the unselected library. A request that
/// evaluates author templates builds its explicit read directory once.
nonisolated final class PromptTemplateBookDirectory {
    private let build: () -> JSONValue
    private var cached: JSONValue?
    init(build: @escaping () -> JSONValue) { self.build = build }
    func value(for inputs: [PromptTemplateInput]) -> JSONValue {
        guard inputs.contains(where: { $0.text.contains("<%") }) else { return .array([]) }
        if let cached { return cached }
        let value = build(); cached = value
        return value
    }
}

nonisolated private enum DialogueExampleParser {
    static func messages(from text: String, characterName: String, cardName: String?, userName: String,
                         newChatPrompt: String = "") -> [APIChatMessage] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let assistantPrefixes = [characterName, cardName ?? characterName].map { $0 + ":" }
        var messages: [APIChatMessage] = []
        var role: ChatMessage.Role?
        var lines: [String] = []
        var hasBlockContent = false
        func flush() {
            let content = lines.joined(separator: "\n")
            lines = []
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if !hasBlockContent {
                if !newChatPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    messages.append(APIChatMessage(role: .system, content: newChatPrompt))
                }
                hasBlockContent = true
            }
            messages.append(APIChatMessage(role: role ?? .system, content: content))
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "<START>" {
                flush(); role = nil; hasBlockContent = false; continue
            }
            if line.hasPrefix("\(userName):") {
                flush(); role = .user; lines.append(String(line.dropFirst(userName.count + 1)))
            } else if let prefix = assistantPrefixes.first(where: line.hasPrefix) {
                flush(); role = .assistant; lines.append(String(line.dropFirst(prefix.count)))
            } else { lines.append(line) }
        }
        flush()
        return messages
    }
}

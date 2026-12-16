import Foundation

/// One bridge's derived JSON fragments. Every key contains source values rather
/// than timestamps or collection counts; scopes and live generation stay owned
/// by the bridge/session. Retained native collections share their COW storage.
@MainActor final class HelperSnapshotProjectionCache {
    struct PresetProjection {
        let value: JSONValue
        let hostValue: JSONValue
    }

    struct ScriptProjection {
        let metadata: [JSONValue]
        let trees: JSONValue
    }

    private struct GreetingInputs: Equatable {
        let character: ImportedCharacter?
        let selectedGreetingID: String?
        let userName: String
        let persona: PlayerPersona?
        let regexes: [JSONValue]
        let regexMacros: [String: String]
    }

    private struct MessagesInputs: Equatable {
        let messages: [ChatMessage]
        let userName: String
        let assistantName: String
        let greeting: GreetingInputs?
    }

    private struct MessageInput: Equatable {
        let message: ChatMessage
        let index: Int
        let name: String
        let greeting: GreetingInputs?
    }

    private struct MessageEntry {
        let input: MessageInput
        let value: JSONValue
    }

    private struct ScriptInput: Equatable {
        let script: TavernScript
        let buttons: [JSONValue]
        let data: JSONValue
    }

    private struct ScriptEntry {
        let input: ScriptInput
        let metadata: JSONValue
        let tree: JSONValue
    }

    private struct RegexSource: Equatable {
        let id: UUID?
        let name: String?
        let rows: [JSONValue]
    }

    private struct RegexPluginSource: Equatable {
        let id: UUID
        let rules: [PluginRegexRule]
    }

    private struct RegexInputs: Equatable {
        let global: [JSONValue]
        let character: RegexSource
        let preset: RegexSource
        let plugins: [RegexPluginSource]
        let overrides: [String: Bool]
    }

    private var messagesInputs: MessagesInputs?
    private var messageEntries: [MessageEntry] = []
    private var messageValues: [JSONValue] = []
    private var scriptInputs: [ScriptInput]?
    private var scriptEntries: [String: ScriptEntry] = [:]
    private var scriptValues = ScriptProjection(metadata: [], trees: .object([:]))
    private var presetPrepared = false
    private var presetInput: ImportedPreset?
    private var presetValues = PresetProjection(value: .object([:]), hostValue: .object([:]))
    private var previousPlugins: [InstalledPlugin]?
    private var regexPluginSources: [RegexPluginSource] = []
    private var regexInputs: RegexInputs?
    private var regexValues: [JSONValue] = []

    func messages(chat: Conversation, character: ImportedCharacter?, store: AppStore,
                  regexes: [JSONValue]) -> [JSONValue] {
        let operation = store.generationSource(for: chat.id)
        let userName = operation?.userName ?? store.userName(for: chat.id)
        let persona: PlayerPersona?
        if let operation { persona = operation.persona }
        else { persona = store.persona(for: chat.id) }
        let assistantName = character?.name ?? String(localized: "系统")
        let greeting: GreetingInputs?
        if let first = chat.messages.first, first.role == .assistant, first.variants == nil {
            let macros = ["char": character?.promptName ?? "", "user": userName,
                          "description": character?.description ?? "", "personality": character?.personality ?? "",
                          "scenario": character?.scenario ?? "", "persona": persona?.description ?? "",
                          "lastmessageid": String(chat.messages.count - 1)]
            greeting = GreetingInputs(character: character, selectedGreetingID: chat.selectedGreetingID,
                                      userName: userName, persona: persona,
                                      regexes: regexes, regexMacros: macros)
        } else { greeting = nil }
        let next = MessagesInputs(messages: chat.messages, userName: userName,
                                  assistantName: assistantName, greeting: greeting)
        guard next != messagesInputs else { return messageValues }
        messagesInputs = next
        var entries: [MessageEntry] = []
        var values: [JSONValue] = []
        entries.reserveCapacity(chat.messages.count)
        values.reserveCapacity(chat.messages.count)
        for (index, message) in chat.messages.enumerated() {
            let name = message.role == .user ? userName : assistantName
            let input = MessageInput(message: message, index: index, name: name,
                                     greeting: index == 0 ? greeting : nil)
            let entry: MessageEntry
            if messageEntries.indices.contains(index), messageEntries[index].input == input {
                entry = messageEntries[index]
            } else {
                let projected = store.helperMessage(chat: chat, index: index).helperValue(index: index, name: name)
                entry = MessageEntry(input: input, value: projected)
            }
            entries.append(entry)
            values.append(entry.value)
        }
        messageEntries = entries
        messageValues = values
        return values
    }

    func scripts(_ scripts: [TavernScript], scopes: [String: JSONValue],
                 buttons: (TavernScript) -> [JSONValue]) -> ScriptProjection {
        let next = scripts.map { script in
            ScriptInput(script: script, buttons: buttons(script),
                        data: scopes["script:\(script.id)"] ?? .object([:]))
        }
        guard next != scriptInputs else { return scriptValues }
        scriptInputs = next
        var retained: [String: ScriptEntry] = [:]
        var metadata: [JSONValue] = []
        var trees: [String: [JSONValue]] = ["global": [], "preset": [], "character": []]
        metadata.reserveCapacity(scripts.count)
        for input in next {
            let script = input.script
            let entry: ScriptEntry
            if let previous = scriptEntries[script.id], previous.input == input {
                entry = previous
            } else {
                var button = script.raw["button"]?.objectValue ?? [:]
                button["buttons"] = .array(input.buttons)
                let row: JSONValue = .object(["id": .string(script.id), "name": .string(script.name),
                    "info": .string(script.info), "enabled": .bool(script.enabled), "button": .object(button)])
                var raw = script.raw.objectValue ?? [:]
                raw["type"] = .string("script"); raw["id"] = .string(script.id)
                raw["name"] = .string(script.name); raw["content"] = .string(script.content)
                raw["enabled"] = .bool(script.enabled); raw["info"] = .string(script.info)
                raw["data"] = input.data
                raw["button"] = .object(["enabled": .bool(script.raw["button"]?["enabled"]?.boolValue ?? false),
                                          "buttons": .array(input.buttons)])
                entry = ScriptEntry(input: input, metadata: row, tree: .object(raw))
            }
            retained[script.id] = entry
            metadata.append(entry.metadata)
            trees[script.scope.rawValue, default: []].append(entry.tree)
        }
        scriptEntries = retained
        scriptValues = ScriptProjection(metadata: metadata, trees: .object(trees.mapValues(JSONValue.array)))
        return scriptValues
    }

    func preset(_ preset: ImportedPreset?) -> PresetProjection {
        guard !presetPrepared || presetInput != preset else { return presetValues }
        presetPrepared = true
        presetInput = preset
        presetValues = PresetProjection(value: preset.map(HelperPresetAdapter.value) ?? .object([:]),
                                        hostValue: preset.map(HelperPresetAdapter.hostValue) ?? .object([:]))
        return presetValues
    }

    func regexes(store: AppStore, character: ImportedCharacter?, preset: ImportedPreset?) -> [JSONValue] {
        let plugins = store.pluginManager.plugins
        if previousPlugins != plugins {
            previousPlugins = plugins
            regexPluginSources = plugins.compactMap { plugin in
                guard plugin.enabled, plugin.canEnable else { return nil }
                return RegexPluginSource(id: plugin.id, rules: plugin.regexRules)
            }
        }
        let next = RegexInputs(
            global: store.state.importedSettings?.raw.value(at: ["extension_settings", "regex"])?.arrayValue ?? [],
            character: RegexSource(id: character?.id, name: character?.name,
                                   rows: character?.data.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? []),
            preset: RegexSource(id: preset?.id, name: preset?.name,
                                rows: preset?.raw.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? []),
            plugins: regexPluginSources, overrides: store.state.regexEnabledOverrides)
        guard next != regexInputs else { return regexValues }
        regexInputs = next
        regexValues = store.pluginManager.resolvedRegexRules(
            additionalScripts: store.embeddedRegexScripts(character: character, preset: preset),
            enabledOverrides: store.state.regexEnabledOverrides).map(\.raw)
        return regexValues
    }
}

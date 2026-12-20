import Foundation
import CryptoKit

struct ManagedTavernScript: Identifiable, Equatable, Sendable {
    let id: String
    var script: TavernScript
    let legacyRuntimeID: String
    let sourceName: String
    let isCurrentSource: Bool
    let isSourceEnabled: Bool
    let pluginID: UUID?
    let isRemoved: Bool

    var isEnabled: Bool { isSourceEnabled && !isRemoved && script.enabled }

    var canRun: Bool {
        isCurrentSource && isSourceEnabled && !isRemoved && script.isRunnable
    }

    var status: String {
        if isRemoved { return String(localized: "已移除") }
        if !isCurrentSource { return String(localized: "切换到此来源后运行") }
        if !isSourceEnabled { return String(localized: "来源插件已停用") }
        if script.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "脚本内容为空") }
        return script.enabled ? String(localized: "已启用") : String(localized: "已停用")
    }
}

extension AppStore {
    func allowsLoadedPluginScript(_ script: TavernScript) -> Bool {
        guard script.id.hasPrefix("plugin:") else { return true }
        guard !state.hiddenScriptIDs.contains(script.id) else { return false }
        return pluginManager.allowsLoadedPluginScript(script, enabledOverride: state.scriptEnabledOverrides[script.id])
    }

    func setPluginEnabled(_ enabled: Bool, plugin: InstalledPlugin, authorizingExecution: Bool = false) {
        guard !isRecovering else { return }
        guard pluginManager.setEnabled(enabled, for: plugin, authorizingExecution: authorizingExecution) else { return }
        if enabled, let conversationID = selectedConversation?.id {
            dispatchPluginEvent("CHAT_CHANGED", conversationID: conversationID)
        }
    }

    /// The first assistant message exposes the card's alternative greetings as
    /// swipe pages even before a script has written an explicit variants array.
    /// It remains a projection until mutation, so simply reading cannot alter an archive.
    func helperMessage(chat: Conversation, index: Int) -> ChatMessage {
        var message = chat.messages[index]
        guard index == 0, message.role == .assistant, message.variants == nil,
              let character = state.characters.first(where: { $0.id == chat.characterID }),
              let selectedID = selectedGreetingID(conversation: chat, character: character) else { return message }
        // HTML authored swipe indexes refer to the unmodified source order,
        // including duplicate greetings. The native picker may deduplicate.
        let greetings = ([character.firstMessage] + character.alternateGreetings).enumerated().map {
            CharacterGreeting(content: $0.element, number: $0.offset, isDefault: $0.offset == 0)
        }
        guard let selected = greetings.firstIndex(where: { $0.id == selectedID }) else { return message }
        let current = message.helperVariantValues[0]
        let pages = greetings.enumerated().map { offset, greeting -> ChatMessageVariant in
            if offset == selected { return current }
            let seed = message.id.uuidString + ":" + String(offset) + ":" + greeting.id
            let hex = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
            let uuid = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20).prefix(12))"
            return .init(id: UUID(uuidString: uuid) ?? message.id, content: makeGreetingMessage(greeting, character: character, conversationID: chat.id)?.content ?? "",
                         reasoning: nil, generationState: nil, createdAt: message.createdAt,
                         helperData: nil, helperExtra: nil, helperHidden: message.helperHidden)
        }
        message.variants = pages
        message.selectedVariantIndex = selected
        return message
    }

    /// Compare actual content, rather than a saved selection that a script may
    /// have made stale by editing the opening message.
    func helperGreetingID(conversation chat: Conversation) -> String? {
        guard let first = chat.messages.first, first.role == .assistant,
              let character = state.characters.first(where: { $0.id == chat.characterID }) else { return nil }
        return character.greetings.first {
            (makeGreetingMessage($0, character: character, conversationID: chat.id)?.content ?? "") == first.content
        }?.id
    }

    func synchronizeHelperGreeting(_ chat: inout Conversation) {
        chat.selectedGreetingID = helperGreetingID(conversation: chat)
    }

    /// Explicit Helper/Slash deletion shares the native transactional mutation path.
    func deleteHelperChatMessages(at indices: Set<Int>, conversationID: UUID) throws {
        guard !isRecovering, !isGenerating(conversationID: conversationID),
              let chat = state.conversations.first(where: { $0.id == conversationID }) else {
            throw HelperBridgeError.unavailable(String(localized: "当前不能删除聊天消息。"))
        }
        let valid = indices.filter { chat.messages.indices.contains($0) }
        guard !valid.isEmpty else { return }
        var updated = chat
        updated.messages = chat.messages.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        if valid.contains(0) { synchronizeHelperGreeting(&updated) }
        mutateConversation(id: chat.id) {
            $0.messages = updated.messages
            $0.selectedGreetingID = updated.selectedGreetingID
        }
        do { try persistContentEdits() }
        catch {
            if let index = state.conversations.firstIndex(where: { $0.id == chat.id }) { state.conversations[index] = chat }
            throw error
        }
        invalidateMessagePresentation()
        dispatchPluginEvent("MESSAGE_DELETED", conversationID: chat.id, messageIndices: valid.sorted())
    }

    /// Selects existing native reply or greeting pages.
    func runNativeHelperSlash(_ command: String, conversationID: UUID) throws -> String? {
        let tokens = command.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let verb = tokens.first?.lowercased(), ["/swipe", "/greeting", "/del", "/cut"].contains(verb) else { return nil }
        if verb == "/del" || verb == "/cut" {
            return try runHelperDeleteSlash(verb: verb, tokens: tokens, conversationID: conversationID)
        }
        guard !isGenerating(conversationID: conversationID),
              let chat = state.conversations.first(where: { $0.id == conversationID }), !chat.messages.isEmpty else {
            throw HelperSlashPipeline.error(String(localized: "当前不能切换消息页。"))
        }
        let index = verb == "/greeting" ? 0 : chat.messages.count - 1
        var message = helperMessage(chat: chat, index: index)
        guard message.role == .assistant else { throw HelperSlashPipeline.error(String(localized: "此消息没有助手回复页。")) }
        let selected: Int
        if verb == "/greeting", let explicit = tokens.dropFirst().first.flatMap(Int.init) { selected = explicit }
        else { selected = message.variantIndex + (tokens.contains("direction=left") ? -1 : 1) }
        guard selected >= 0, selected < message.variantCount else { throw HelperSlashPipeline.error(String(localized: "没有对应的消息页。")) }
        message.selectVariant(at: selected)
        var updated = chat
        updated.messages[index] = message
        if index == 0 { synchronizeHelperGreeting(&updated) }
        let previousGreetingID = index == 0 && greetingResetsFollowingMessages(characterID: chat.characterID)
            ? helperGreetingID(conversation: chat) : nil
        let removed = clearFollowingMessagesForGreetingChange(&updated, didChangeGreeting:
            index == 0 && message.variantIndex != helperMessage(chat: chat, index: 0).variantIndex
                && previousGreetingID != nil && updated.selectedGreetingID != nil
                && previousGreetingID != updated.selectedGreetingID)
        mutateConversation(id: chat.id) {
            $0.messages = updated.messages
            $0.selectedGreetingID = updated.selectedGreetingID
        }
        do { try persistContentEdits() }
        catch {
            if let index = state.conversations.firstIndex(where: { $0.id == chat.id }) { state.conversations[index] = chat }
            throw error
        }
        invalidateMessagePresentation()
        if !removed.isEmpty { dispatchPluginEvent("MESSAGE_DELETED", conversationID: chat.id, messageIndices: removed) }
        dispatchPluginEvent("MESSAGE_SWIPED", conversationID: chat.id, messageIndices: [index])
        if index == 0 { dispatchPluginEvent("CHARACTER_FIRST_MESSAGE_SELECTED", conversationID: chat.id, messageIndices: [0]) }
        return ""
    }

    /// Resolves a deletion request to native message indices before mutation.
    private func runHelperDeleteSlash(verb: String, tokens: [String], conversationID: UUID) throws -> String {
        guard tokens.count == 2 else { throw HelperSlashPipeline.error(verb == "/del" ? String(localized: "用法：/del 条数") : String(localized: "用法：/cut 消息序号或起始-结束")) }
        guard let chat = state.conversations.first(where: { $0.id == conversationID }) else { throw HelperSlashPipeline.error(String(localized: "原会话已不存在。")) }
        let argument = tokens[1].replacingOccurrences(of: "{{lastMessageId}}", with: String(chat.messages.count - 1), options: .caseInsensitive)
        let indices: Set<Int>
        if verb == "/del" {
            guard let count = Int(argument), count >= 0 else { throw HelperSlashPipeline.error(String(localized: "删除条数必须为非负整数。")) }
            indices = Set(max(0, chat.messages.count - min(count, chat.messages.count))..<chat.messages.count)
        } else {
            guard let range = HelperSlashPipeline.messageRange(argument) else {
                throw HelperSlashPipeline.error(String(localized: "消息范围应为整数或起始-结束。"))
            }
            let requestedBegin = range.begin, requestedEnd = range.end
            let begin = requestedBegin < 0 ? chat.messages.count + requestedBegin : requestedBegin
            let end = requestedEnd < 0 ? chat.messages.count + requestedEnd : requestedEnd
            let lower = max(0, begin), upper = min(chat.messages.count - 1, end)
            indices = lower <= upper ? Set(lower...upper) : []
        }
        try deleteHelperChatMessages(at: indices, conversationID: conversationID)
        return ""
    }

    func composerScriptActions(conversationID: UUID) -> [ComposerScriptAction] {
        guard state.selectedConversationID == conversationID else { return [] }
        let scripts = availableRuntimeScripts(context: .init(conversationID: conversationID))
        let controls = HelperScriptControls.shared(store: self)
        let ordered = scripts.filter { $0.id.hasPrefix("character:") } + scripts.filter { !$0.id.hasPrefix("character:") }
        return ordered.flatMap { script in
            controls.composerButtonNames(for: script, conversationID: conversationID).map {
                ComposerScriptAction(scriptID: script.id, scriptName: script.name, name: $0)
            }
        }
    }

    func activeCharacterScripts(conversationID: UUID, characterID: UUID) -> [TavernScript] {
        guard state.selectedConversationID == conversationID,
              state.conversations.contains(where: { $0.id == conversationID && $0.characterID == characterID }) else { return [] }
        return runtimeScriptProjection(conversationID: conversationID).characterRunnable
    }

    func activePresetScripts(presetID: UUID) -> [TavernScript] {
        guard let preset = state.presets.first(where: { $0.id == presetID }) else { return [] }
        return runtimeScriptProjectionCache.preset(preset, overrides: state.scriptEnabledOverrides,
                                                   hidden: state.hiddenScriptIDs)
    }

    /// Shared by the background hosts and their native launch controls. This
    /// preserves source validation and never prepares a foreground document.
    func availableRuntimeScripts(context: HelperRuntimeContext,
                                 excludingPresentedSource: Bool = false) -> [TavernScript] {
        guard !isRecovering, runtimeConfiguration.enabled, runtimeConfiguration.runScripts else { return [] }
        let scripts: [TavernScript]
        if let presetID = context.presetID {
            scripts = activePresetScripts(presetID: presetID)
        } else {
            guard state.conversations.contains(where: { $0.id == context.conversationID }) else { return [] }
            scripts = runtimeScriptProjection(conversationID: context.conversationID).runnable
        }
        guard excludingPresentedSource, manualScriptConversationID == context.conversationID,
              let manualScriptID else { return scripts }
        return runtimeScriptProjectionCache.excludingSource(of: manualScriptID, from: scripts,
                                                            presetOnly: context.presetID != nil)
    }

    func hasAvailableRuntimeScripts(context: HelperRuntimeContext,
                                    excludingPresentedSource: Bool = false) -> Bool {
        !availableRuntimeScripts(context: context, excludingPresentedSource: excludingPresentedSource).isEmpty
    }

    /// Automatic chat tools describe this card's own window, rather than any
    /// enabled background library, preset, global script or installed plugin.
    /// Source features are cached with the parsed tree; native buttons and real
    /// window reports supplement those features without executing an unopened UI.
    func hasCharacterFloatingWindowScripts(conversationID: UUID) -> Bool {
        guard !isRecovering, runtimeConfiguration.enabled, runtimeConfiguration.runScripts,
              let characterID = state.conversations.first(where: { $0.id == conversationID })?.characterID else { return false }
        let scripts = activeCharacterScripts(conversationID: conversationID, characterID: characterID)
        guard !scripts.isEmpty else { return false }
        return scriptWindowPriorities(in: scripts, runtimeID: conversationID).values.contains { $0 < 3 }
    }

    /// Shared by the automatic card tool and explicit launch sorting. Only
    /// source changes classify JavaScript; scroll/body updates read cached bits.
    func scriptWindowPriorities(in scripts: [TavernScript], runtimeID: UUID) -> [String: Int] {
        guard runtimeConfiguration.enabled, runtimeConfiguration.runScripts else { return [:] }
        _ = currentRuntimeScriptProjection()
        let controls = HelperScriptControls.shared(store: self)
        let discovered = controls.knownFloatingScripts(runtimeID: runtimeID)
        let windows = controls.knownWindowScripts(runtimeID: runtimeID)
        return Dictionary(uniqueKeysWithValues: scripts.map { script in
            let priority: Int
            if windows.contains(script.id) { priority = 0 }
            else if (script.raw["button"]?["enabled"]?.boolValue != false
                        || controls.hasButtonOverride(scriptID: script.id, conversationID: runtimeID))
                        && controls.buttons(for: script, conversationID: runtimeID).contains(where: ScriptFloatingWindowAction.isOpenButton) {
                priority = 1
            } else {
                let kind = runtimeScriptProjectionCache.windowContentKind(for: script)
                priority = discovered.contains(script.id) ? min(kind.rawValue, ScriptWindowContentKind.frontend.rawValue) : kind.rawValue
            }
            return (script.id, priority)
        })
    }

    func currentRuntimeScriptProjection() -> RuntimeScriptProjectionCache.Projection {
        guard AppEdition.allowsAuthorCode else { return .init() }
        if let id = state.selectedConversationID { return runtimeScriptProjection(conversationID: id) }
        return runtimeScriptProjectionCache.all(globalTrees: state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
            preset: selectedPreset, character: selectedCharacter, plugins: pluginManager.plugins,
            overrides: state.scriptEnabledOverrides, hidden: state.hiddenScriptIDs)
    }

    func runtimeScriptProjection(conversationID: UUID) -> RuntimeScriptProjectionCache.Projection {
        guard AppEdition.allowsAuthorCode else { return .init() }
        let chat = state.conversations.first { $0.id == conversationID }
        let character = state.characters.first { $0.id == chat?.characterID }
        let operation = generationSource(for: conversationID)
        let activePreset: ImportedPreset?
        if let operation { activePreset = operation.preset }
        else { activePreset = preset(for: conversationID) }
        return runtimeScriptProjectionCache.all(globalTrees: state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
            preset: activePreset, character: character, plugins: pluginManager.plugins,
            overrides: state.scriptEnabledOverrides, hidden: state.hiddenScriptIDs)
    }

    func floatingWindowScripts(in scripts: [TavernScript], runtimeID: UUID) -> [TavernScript] {
        let priorities = scriptWindowPriorities(in: scripts, runtimeID: runtimeID)
        return scripts.filter { (priorities[$0.id] ?? 3) < 3 }
    }

    /// The catalogue includes inactive sources so script settings remain manageable
    /// when the current character or preset changes. Original JSON is untouched.
    var managedScripts: [ManagedTavernScript] {
        guard AppEdition.allowsAuthorCode else { return [] }
        var entries: [ManagedTavernScript] = []
        func append(_ scripts: [TavernScript], prefix: String, source: String,
                    current: Bool = true, sourceEnabled: Bool = true, pluginID: UUID? = nil) {
            for var script in scripts {
                let legacyRuntimeID = script.id
                let key = prefix + legacyRuntimeID
                script.id = key
                script.enabled = state.scriptEnabledOverrides[key] ?? script.enabled
                entries.append(.init(id: key, script: script, legacyRuntimeID: legacyRuntimeID, sourceName: source,
                                     isCurrentSource: current, isSourceEnabled: sourceEnabled,
                                     pluginID: pluginID, isRemoved: state.hiddenScriptIDs.contains(key)))
            }
        }
        if let settings = state.importedSettings {
            append(TavernScript.flattened(from: settings.tavernHelperGlobalScriptTrees, scope: .global),
                   prefix: "settings:", source: String(localized: "全局设置"))
        }
        for preset in state.presets {
            append(TavernScript.flattened(
                from: preset.raw.value(at: ["extensions", "tavern_helper", "scripts"])?.arrayValue ?? [], scope: .preset),
                   prefix: "preset:\(preset.id.uuidString):", source: String(localized: "预设 · \(preset.name)"),
                   current: preset.id == selectedPresetID)
        }
        for character in state.characters {
            append(TavernScript.flattened(from: character.scriptTrees, scope: .character),
                   prefix: "character:\(character.id.uuidString):", source: String(localized: "角色 · \(character.name)"),
                   current: character.id == selectedCharacterID)
        }
        for plugin in pluginManager.plugins {
            let scripts = plugin.scripts.map { original in
                var script = original
                script.id = "plugin:\(plugin.id.uuidString):\(original.id)"
                return script
            }
            append(scripts, prefix: "", source: String(localized: "插件 · \(plugin.name)"),
                   sourceEnabled: plugin.enabled && plugin.canEnable, pluginID: plugin.id)
        }
        var seen: Set<String> = []
        return entries.filter { seen.insert($0.id).inserted }
    }

    /// Called by activeScripts after collecting scripts from the selected sources.
    /// Runtime and management use the same source-qualified identity. Archives
    /// from the older unqualified runtime are copied by migrateScriptVariableScopes.
    func applyScriptOverrides(_ scripts: [TavernScript], sourcePrefix: String? = nil) -> [TavernScript] {
        var seen: Set<String> = []
        return scripts.compactMap { original in
            let key = sourcePrefix.map { $0 + original.id } ?? managementID(for: original)
            guard !state.hiddenScriptIDs.contains(key), seen.insert(key).inserted else { return nil }
            var script = original
            script.id = key
            script.enabled = state.scriptEnabledOverrides[key] ?? script.enabled
            return script
        }
    }

    /// Preserve variables created before scripts were qualified by their source.
    /// An old ambiguous ID is copied to each source once; old keys stay intact.
    @discardableResult
    func migrateScriptVariableScopes() -> Bool {
        var changed = false
        let entries = managedScripts
        let sourceCounts = Dictionary(grouping: entries, by: \.legacyRuntimeID).mapValues(\.count)
        let importedPresetSources = Set(state.presets.compactMap { preset in
            preset.importFingerprint.map { _ in "preset:\(preset.id.uuidString)" }
        })
        for entry in entries where entry.id != entry.legacyRuntimeID {
            if entry.script.scope == .preset {
                guard sourceCounts[entry.legacyRuntimeID] == 1,
                      !importedPresetSources.contains(ScriptWindowSession.sourceIdentifier(for: entry.id)) else { continue }
            }
            let key = "script:\(entry.id)"
            if state.helperVariables[key] == nil,
               let archived = state.helperVariables["script:\(entry.legacyRuntimeID)"] {
                state.helperVariables[key] = archived
                changed = true
            }
        }
        if changed { persist() }
        return changed
    }

    func setScriptEnabled(_ enabled: Bool, entryID: String, authorizedPlugin: InstalledPlugin? = nil) {
        guard !isRecovering, let entry = managedScripts.first(where: { $0.id == entryID }), !entry.isRemoved else { return }
        if enabled, let pluginID = entry.pluginID,
           let plugin = pluginManager.plugins.first(where: { $0.id == pluginID }), !plugin.enabled {
            guard pluginManager.setEnabled(true, for: authorizedPlugin ?? plugin, authorizingExecution: authorizedPlugin != nil) else { return }
        }
        state.scriptEnabledOverrides[entryID] = enabled
        persist()
    }

    func removeScript(entryID: String) {
        guard managedScripts.contains(where: { $0.id == entryID }) else { return }
        state.hiddenScriptIDs.insert(entryID)
        persist()
    }

    func restoreScript(entryID: String) {
        state.hiddenScriptIDs.remove(entryID)
        persist()
    }

    func setManualScriptPresentation(scriptID: String?, conversationID: UUID) {
        if let scriptID {
            manualScriptConversationID = conversationID
            manualScriptID = scriptID
        } else if manualScriptConversationID == conversationID {
            manualScriptID = nil
            manualScriptConversationID = nil
        }
    }

    private func managementID(for script: TavernScript) -> String {
        if script.id.hasPrefix("plugin:") { return script.id }
        switch script.scope {
        case .global: return "settings:\(script.id)"
        case .preset: return "preset:\(selectedPresetID?.uuidString ?? "unselected"):\(script.id)"
        case .character: return "character:\(selectedCharacterID?.uuidString ?? "unselected"):\(script.id)"
        }
    }
}

/// A source hint only, not permission or proof about arbitrary remote code.
/// DOM reads and unqualified imports alone never advertise a window.
nonisolated enum ScriptWindowContentKind: Int, Equatable, Sendable {
    case window = 1
    case frontend = 2
    case background = 3

    static func classify(content: String, name: String, info: String) -> Self {
        func matches(_ pattern: String, in value: String) -> Bool {
            value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        // Preserve the native Popup/dialog/window signals used by existing
        // launchers, including CSS and object-style floating placement.
        if matches(#"\b(?:callGenericPopup|callPopup)\s*\(|\bPopup\s*\.\s*show\s*(?:\.|\()|\bnew\s+(?:\w+\.)?Popup\s*\(|\.\s*showModal\s*\(|createElement\s*\(\s*['\"]dialog['\"]|\bposition\s*[:=]\s*['\"]?(?:fixed|absolute)\b"#, in: content) {
            return .window
        }
        // Creation/mounting is evidence of a front end. A querySelector,
        // getElementById or a read of innerHTML is not enough by itself.
        if matches(#"<(?:iframe|dialog|div|section|main|form|button|textarea|input|select)\b|\b(?:innerHTML|outerHTML)\s*(?:\+=|=(?!=))|\b(?:insertAdjacentHTML|replaceChildren)\s*\(|\.\s*(?:appendTo|prependTo)\s*\(|createElement\s*\(\s*['\"](?:iframe|div|section|main|form|button|textarea|input|select)['\"]|\b(?:createApp|createSSRApp|createRoot|hydrateRoot)\s*\(|\b(?:ReactDOM|Vue)\s*\.\s*(?:render|hydrate|createApp|createRoot)\s*\(|(?:\$|jQuery)\s*\([^;\n]{0,128}\)\s*\.\s*load\s*\(\s*['\"](?:https?:)?//|\.\s*load\s*\(\s*['\"](?:https?:)?//[^'\"]*\.html?(?:[?#][^'\"]*)?['\"]"#, in: content) {
            return .frontend
        }
        // Remote entry modules often contain no DOM at all in the imported
        // stub. Require UI intent in its authored metadata or URL path rather
        // than treating every data/schema/library import as a window.
        let remoteEntry = #"\bimport\s*(?:\(\s*)?['\"](?:https?:)?//|\b(?:import|export)\s+[^;\n]{1,256}\bfrom\s*['\"](?:https?:)?//"#
        guard matches(remoteEntry, in: content) else { return .background }
        let uiIntent = #"悬浮窗|浮窗|浮动(?:窗口|面板)|(?:状态|角色|控制|设置|配置)(?:栏|面板|窗口)|前端|界面|\b(?:front[-_ ]?end|user[-_ ]?interface|ui|hud|dialog|floating[-_ ]?(?:window|panel)|(?:status|control|settings)[-_ ]?(?:bar|panel|window))\b"#
        let uiPath = #"(?:https?:)?//[^'\"\s`]*?/(?:front[-_]?end|ui|interface|panels?|windows?|hud|status[-_]?(?:bar|panel)|control[-_]?panel|悬浮窗|浮窗|状态栏|前端|界面)(?:/|[_.-])"#
        return matches(uiIntent, in: name + "\n" + info) || matches(uiPath, in: content) ? .frontend : .background
    }
}

/// Runtime projection and the complete management catalogue remain
/// independent. Retained COW inputs make unrelated AppState writes cheap, while
/// exact trees, source IDs, plugin scripts and overrides determine invalidation.
@MainActor final class RuntimeScriptProjectionCache {
    struct Projection {
        var all: [TavernScript] = []
        var runnable: [TavernScript] = []
        var characterRunnable: [TavernScript] = []
        var windowContentKinds: [String: ScriptWindowContentKind] = [:]
    }

    private struct Candidate {
        let script: TavernScript
        let hasContent: Bool
        let windowContentKind: ScriptWindowContentKind

        init(_ script: TavernScript) {
            self.script = script
            hasContent = !script.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            windowContentKind = ScriptWindowContentKind.classify(content: script.content, name: script.name, info: script.info)
        }
    }

    private struct TreeCache {
        var trees: [JSONValue]?
        var candidates: [Candidate] = []

        mutating func resolve(_ next: [JSONValue], scope: ScriptScope) -> [Candidate] {
            if trees != next {
                trees = next
                candidates = TavernScript.flattened(from: next, scope: scope).map(Candidate.init)
            }
            return candidates
        }
    }

    private struct Source: Equatable {
        let id: UUID?
        let trees: [JSONValue]
    }

    private struct PluginSource: Equatable {
        let id: UUID
        let scripts: [TavernScript]
    }

    private struct Inputs: Equatable {
        let globalTrees: [JSONValue]
        let preset: Source
        let character: Source
        let plugins: [PluginSource]
        let overrides: [String: Bool]
        let hidden: Set<String>
    }

    private struct PresetInputs: Equatable {
        let source: Source
        let overrides: [String: Bool]
        let hidden: Set<String>
    }

    private struct Exclusion {
        let source: String
        let scripts: [TavernScript]
        let result: [TavernScript]
    }

    private var globalTree = TreeCache()
    private var presetTree = TreeCache()
    private var characterTree = TreeCache()
    private var previousPlugins: [InstalledPlugin]?
    private var pluginSources: [PluginSource] = []
    private var pluginCandidates: [Candidate] = []
    private var inputs: Inputs?
    private var projection = Projection()
    private var presetInputs: PresetInputs?
    private var presetProjection: [TavernScript] = []
    private var presetWindowContentKinds: [String: ScriptWindowContentKind] = [:]
    private var exclusions: [Bool: Exclusion] = [:]

    func all(globalTrees: [JSONValue], preset: ImportedPreset?, character: ImportedCharacter?,
             plugins: [InstalledPlugin], overrides: [String: Bool], hidden: Set<String>) -> Projection {
        updatePlugins(plugins)
        let next = Inputs(globalTrees: globalTrees,
                          preset: Source(id: preset?.id, trees: presetTrees(preset)),
                          character: Source(id: character?.id, trees: character?.scriptTrees ?? []),
                          plugins: pluginSources, overrides: overrides, hidden: hidden)
        guard inputs != next else { return projection }
        inputs = next
        let candidates = globalTree.resolve(next.globalTrees, scope: .global)
            + presetTree.resolve(next.preset.trees, scope: .preset)
            + characterTree.resolve(next.character.trees, scope: .character)
            + pluginCandidates
        projection = project(candidates, presetID: next.preset.id, characterID: next.character.id,
                             overrides: overrides, hidden: hidden)
        return projection
    }

    func preset(_ preset: ImportedPreset, overrides: [String: Bool], hidden: Set<String>) -> [TavernScript] {
        let next = PresetInputs(source: Source(id: preset.id, trees: presetTrees(preset)),
                                overrides: overrides, hidden: hidden)
        guard presetInputs != next else { return presetProjection }
        presetInputs = next
        // The standalone preset path retains its existing explicit prefix,
        // including for source identifiers that happen to begin with plugin:.
        let projected = project(presetTree.resolve(next.source.trees, scope: .preset),
                                presetID: preset.id, characterID: nil,
                                explicitPrefix: "preset:\(preset.id.uuidString):",
                                overrides: overrides, hidden: hidden)
        presetProjection = projected.runnable
        presetWindowContentKinds = projected.windowContentKinds
        return presetProjection
    }

    func windowContentKind(for script: TavernScript) -> ScriptWindowContentKind {
        projection.windowContentKinds[script.id] ?? presetWindowContentKinds[script.id] ?? .background
    }

    func excludingSource(of scriptID: String, from scripts: [TavernScript], presetOnly: Bool) -> [TavernScript] {
        let source = sourceIdentifier(for: scriptID)
        if let cached = exclusions[presetOnly], cached.source == source, cached.scripts == scripts {
            return cached.result
        }
        let result = scripts.filter { sourceIdentifier(for: $0.id) != source }
        exclusions[presetOnly] = Exclusion(source: source, scripts: scripts, result: result)
        return result
    }

    private func presetTrees(_ preset: ImportedPreset?) -> [JSONValue] {
        preset?.raw.value(at: ["extensions", "tavern_helper", "scripts"])?.arrayValue ?? []
    }

    private func updatePlugins(_ plugins: [InstalledPlugin]) {
        guard previousPlugins != plugins else { return }
        previousPlugins = plugins
        let next = plugins.compactMap { plugin -> PluginSource? in
            guard plugin.enabled, plugin.canEnable else { return nil }
            return PluginSource(id: plugin.id, scripts: plugin.scripts)
        }
        guard next != pluginSources else { return }
        pluginSources = next
        pluginCandidates = next.flatMap { plugin in
            plugin.scripts.map { original in
                var script = original
                script.id = "plugin:\(plugin.id.uuidString):\(original.id)"
                return Candidate(script)
            }
        }
    }

    private func project(_ candidates: [Candidate], presetID: UUID?, characterID: UUID?,
                         explicitPrefix: String? = nil,
                         overrides: [String: Bool], hidden: Set<String>) -> Projection {
        var result = Projection()
        var seen: Set<String> = []
        result.all.reserveCapacity(candidates.count)
        result.runnable.reserveCapacity(candidates.count)
        for candidate in candidates {
            var script = candidate.script
            let key: String
            if let explicitPrefix { key = explicitPrefix + script.id }
            else if script.id.hasPrefix("plugin:") { key = script.id }
            else {
                switch script.scope {
                case .global: key = "settings:\(script.id)"
                case .preset: key = "preset:\(presetID?.uuidString ?? "unselected"):\(script.id)"
                case .character: key = "character:\(characterID?.uuidString ?? "unselected"):\(script.id)"
                }
            }
            guard !hidden.contains(key), seen.insert(key).inserted else { continue }
            script.id = key
            script.enabled = overrides[key] ?? script.enabled
            result.all.append(script)
            guard script.enabled, candidate.hasContent else { continue }
            result.runnable.append(script)
            result.windowContentKinds[key] = candidate.windowContentKind
            if let characterID, script.scope == .character,
               key.hasPrefix("character:\(characterID.uuidString):") {
                result.characterRunnable.append(script)
            }
        }
        return result
    }

    private func sourceIdentifier(for scriptID: String) -> String {
        let parts = scriptID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count >= 2, ["character", "preset", "plugin"].contains(String(parts[0])) {
            return parts.prefix(2).joined(separator: ":")
        }
        if scriptID.hasPrefix("settings:") { return "settings" }
        return scriptID
    }
}

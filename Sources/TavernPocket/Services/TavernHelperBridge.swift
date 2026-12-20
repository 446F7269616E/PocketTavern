import Foundation
import Observation

struct HelperRuntimeContext: Equatable {
    let conversationID: UUID
    var messageID: UUID?
    var messageVariantID: UUID?
    var scriptID: String?
    var presetID: UUID? = nil
}

enum HelperBridgeError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? { if case let .unavailable(message) = self { return message }; return nil }
}

@MainActor final class TavernHelperBridge {
    enum PresetBinding {
        case current
        case document(UUID?)
    }

    weak var store: AppStore?
    let context: HelperRuntimeContext
    private let runtimeDocumentID: String?
    private let presetBinding: PresetBinding
    private let projectionCache = HelperSnapshotProjectionCache()
    private let runtimeScriptProjectionCache = RuntimeScriptProjectionCache()
    private var liveOutputText = HelperStreamTextProjection()
    private var liveThoughtText = HelperStreamTextProjection()
    init(store: AppStore, context: HelperRuntimeContext, runtimeDocumentID: String? = nil,
         presetBinding: PresetBinding = .current) {
        self.store = store
        self.context = context
        self.runtimeDocumentID = runtimeDocumentID
        self.presetBinding = presetBinding
    }

    private func runtimeLog(in store: AppStore) -> ChatGenerationLog? {
        guard context.presetID == nil, let runtimeDocumentID else { return nil }
        return store.chatGenerationLogs.runtimeLog(in: context.conversationID, documentID: runtimeDocumentID)
    }

    func scopedPresetID(in store: AppStore) -> UUID? {
        let currentID: UUID?
        if let presetID = context.presetID { currentID = presetID }
        else if let operation = store.generationSource(for: context.conversationID) { currentID = operation.presetID }
        else { currentID = store.preset(for: context.conversationID)?.id }
        if case .document(let boundID) = presetBinding, boundID != currentID { return nil }
        return currentID
    }

    private func scopedPreset(in store: AppStore) -> ImportedPreset? {
        guard let id = scopedPresetID(in: store) else { return nil }
        return store.state.presets.first(where: { $0.id == id })
    }

    private func scopedUserName(in store: AppStore) -> String {
        if context.presetID != nil { return store.state.userName }
        return store.generationSource(for: context.conversationID)?.userName ?? store.userName(for: context.conversationID)
    }

    private func scopedPersona(in store: AppStore) -> PlayerPersona? {
        if context.presetID != nil { return nil }
        if let operation = store.generationSource(for: context.conversationID) { return operation.persona }
        return store.persona(for: context.conversationID)
    }

    private func scopedWorldBooks(in store: AppStore) -> [ImportedWorldBook] {
        if context.presetID != nil { return [] }
        return store.generationSource(for: context.conversationID)?.worldBooks ?? store.worldBooks(for: context.conversationID)
    }

    private func scopedMacros(character: ImportedCharacter?, lastMessageID: Int, store: AppStore) -> [String: String] {
        ["char": character?.promptName ?? "", "user": scopedUserName(in: store),
         "description": character?.description ?? "", "personality": character?.personality ?? "",
         "scenario": character?.scenario ?? "", "persona": scopedPersona(in: store)?.description ?? "",
         "lastmessageid": String(lastMessageID)]
    }

    private func conversationScripts(store: AppStore, chat: Conversation) -> [TavernScript] {
        runtimeScriptProjectionCache.all(
            globalTrees: store.state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
            preset: scopedPreset(in: store),
            character: store.state.characters.first(where: { $0.id == chat.characterID }),
            plugins: store.pluginManager.plugins, overrides: store.state.scriptEnabledOverrides,
            hidden: store.state.hiddenScriptIDs).all
    }

    func snapshot() -> JSONValue {
        guard let store else { return .object([:]) }
        let session = HelperSnapshotSession.shared(store: store, conversationID: context.conversationID, presetID: context.presetID)
        session.refresh()
        return session.value
    }

    /// Received output is projected separately from the persisted archive until finalization.
    fileprivate var liveGeneration: ActiveChatGeneration? {
        guard context.presetID == nil, let operation = store?.generation(for: context.conversationID),
              operation.conversationID == context.conversationID else { return nil }
        return operation
    }

    fileprivate func applyingLiveGeneration(to snapshot: JSONValue, received: APIStreamUpdate? = nil) -> JSONValue {
        guard let store, let operation = liveGeneration else {
            releaseStreamText()
            return snapshot
        }
        guard let chat = store.state.conversations.first(where: { $0.id == context.conversationID }),
              var fields = snapshot.objectValue, var messages = fields["messages"]?.arrayValue else { return snapshot }
        let received = received ?? operation.receivedText.snapshot()
        guard let (index, live) = generationMessage(chat: chat, operation: operation, store: store, received: received) else { return snapshot }
        let name = store.state.characters.first(where: { $0.id == chat.characterID })?.name ?? String(localized: "系统")
        let projected = live.helperValue(index: index, name: name)
        if messages.indices.contains(index) { messages[index] = projected }
        else { messages.append(projected) }
        fields["messages"] = .array(messages)
        var scopes = fields["scopes"]?.objectValue ?? [:]
        scopes["message:\(index)"] = projected["data"] ?? .object([:])
        fields["scopes"] = .object(scopes)
        var macros = fields["regexMacros"]?.objectValue ?? [:]
        macros["lastmessageid"] = .string(String(messages.count - 1))
        fields["regexMacros"] = .object(macros)
        fields["streamGeneration"] = .object([
            "id": .string(operation.id.uuidString), "message_id": .number(Double(index)),
            "variant_uuid": .string(live.activeVariantID.uuidString),
            "outputRevision": .number(Double(received.output.revision)),
            "thoughtRevision": .number(Double(received.thought.revision))
        ])
        return .object(fields)
    }

    fileprivate func releaseStreamText() {
        liveOutputText = HelperStreamTextProjection()
        liveThoughtText = HelperStreamTextProjection()
    }

    // The base already contains the provisional page. A text revision cannot
    // change archived variants, variable scopes, or author metadata.
    fileprivate func updatingSwipeText(in previous: JSONValue, operation: ActiveChatGeneration,
                                       received: APIStreamUpdate) -> JSONValue? {
        guard let rowID = operation.replacingMessageID, var fields = previous.objectValue,
              var stream = fields["streamGeneration"]?.objectValue,
              stream["id"]?.stringValue == operation.id.uuidString,
              let index = stream["message_id"]?.intValue, var messages = fields["messages"]?.arrayValue,
              messages.indices.contains(index), var row = messages[index].objectValue,
              row["uuid"]?.stringValue == rowID.uuidString, row["variant_uuid"] == stream["id"],
              let page = row["swipe_id"]?.intValue, page > 0,
              var swipes = row["swipes"]?.arrayValue, var info = row["swipes_info"]?.arrayValue,
              page == swipes.count - 1, info.count == swipes.count else { return nil }
        if stream["outputRevision"] != .number(Double(received.output.revision)) {
            swipes[page] = .string(liveOutputText.text(for: received.output))
            row["message"] = swipes[page]
            row["swipes"] = .array(swipes)
            stream["outputRevision"] = .number(Double(received.output.revision))
        }
        if stream["thoughtRevision"] != .number(Double(received.thought.revision)) {
            let thought = liveThoughtText.text(for: received.thought)
            info[page] = .object(thought.isEmpty ? [:] : ["reasoning": .string(thought)])
            row["extra"] = info[page]
            row["swipes_info"] = .array(info)
            stream["thoughtRevision"] = .number(Double(received.thought.revision))
        }
        messages[index] = .object(row)
        fields["messages"] = .array(messages)
        fields["streamGeneration"] = .object(stream)
        return .object(fields)
    }

    private func generationMessage(chat: Conversation, operation: ActiveChatGeneration, store: AppStore,
                                   received: APIStreamUpdate? = nil) -> (Int, ChatMessage)? {
        let received = received ?? operation.receivedText.snapshot()
        var live = ChatMessage(id: operation.id, role: .assistant, content: liveOutputText.text(for: received.output))
        live.reasoning = liveThoughtText.text(for: received.thought).nonEmpty
        if let journal = store.pendingGenerationVariables(conversationID: chat.id),
           journal.operationID == operation.id, journal.conversationID == chat.id,
           journal.messageID == (operation.replacingMessageID ?? operation.id), journal.variantID == operation.id {
            live.helperData = journal.data
        }
        if let replacingID = operation.replacingMessageID {
            guard let index = chat.messages.lastIndex(where: { $0.id == replacingID }) else { return nil }
            var message = store.helperMessage(chat: chat, index: index)
            message.appendVariant(live)
            return (index, message)
        }
        return (chat.messages.count, live)
    }

    /// The snapshot contains only this conversation's character/message scopes.
    /// Script and preset scopes are deliberately selected, never copied wholesale.
    fileprivate func buildSnapshot() -> JSONValue {
        guard let store else { return .object([:]) }
        if let presetID = context.presetID { return buildPresetSnapshot(store: store, presetID: presetID) }
        guard let chat = store.state.conversations.first(where: { $0.id == context.conversationID }) else { return .object([:]) }
        let character = store.state.characters.first { $0.id == chat.characterID }
        let preset = scopedPreset(in: store)
        let regexes = projectionCache.regexes(store: store, character: character, preset: preset)
        let messages = projectionCache.messages(chat: chat, character: character, store: store, regexes: regexes)
        var scopes = sharedVariableScopes(store: store)
        scopes["chat"] = .object(chat.variables)
        scopes["character"] = store.state.helperVariables["character:\(chat.characterID?.uuidString ?? "none")"].map(JSONValue.object)
            ?? importedHelperVariables(from: character?.data, legacyCharacter: true) ?? .object([:])
        scopes["preset"] = store.state.helperVariables["preset:\(preset?.id.uuidString ?? "none")"].map(JSONValue.object)
            ?? importedHelperVariables(from: preset?.raw) ?? .object([:])
        for (index, message) in messages.enumerated() { scopes["message:\(index)"] = message["data"] ?? .object([:]) }
        let scripts = conversationScripts(store: store, chat: chat)
        for script in scripts {
            scopes["script:\(script.id)"] = store.state.helperVariables["script:\(script.id)"].map(JSONValue.object) ?? script.raw["data"] ?? .object([:])
        }
        let controls = HelperScriptControls.shared(store: store)
        let scriptProjection = projectionCache.scripts(scripts, scopes: scopes) { script in
            controls.buttons(for: script, conversationID: chat.id)
        }
        let presetProjection = projectionCache.preset(preset)
        var seenWorldbooks: Set<String> = []
        let worldbookNames = (store.state.worldBooks.map(\.name) + store.state.characters.filter(\.hasHelperWorldbook).map(\.worldBookName)).filter { seenWorldbooks.insert($0).inserted }
        return .object([
            "chatID": .string(chat.id.uuidString), "messages": .array(messages), "scopes": .object(scopes),
            "presetID": preset.map { .string($0.id.uuidString) } ?? .null,
            "messageID": context.messageID.flatMap { id in chat.messages.firstIndex { $0.id == id } }.map { .number(Double($0)) } ?? .null,
            "scriptID": context.scriptID.map(JSONValue.string) ?? .null,
            "scripts": .array(scriptProjection.metadata),
            "character": character?.data ?? .null,
            "characterID": character.map { .string($0.id.uuidString + ".png") } ?? .null,
            "characterName": character.map { .string($0.name) } ?? .null,
            "characters": .array(store.state.characters.map { value in
                .object(["name": .string(value.name), "avatar": .string(value.id.uuidString + ".png"),
                         "worldbooks": .object(["primary": value.hasHelperWorldbook ? .string(value.worldBookName) : .null, "additional": .array([])])])
            }),
            "chatWorldbookName": .null,
            "isGenerating": .bool(store.isGenerating(conversationID: chat.id)),
            "scriptTrees": scriptProjection.trees,
            "userName": .string(scopedUserName(in: store)),
            "presetName": preset.map { .string($0.name) } ?? .null,
            "presetNames": .array(store.state.presets.map { .string($0.name) }),
            "preset": presetProjection.value,
            "chatCompletionSettings": presetProjection.hostValue,
            "worldbookNames": .array(worldbookNames.map(JSONValue.string)),
            "globalWorldbookNames": .array(scopedWorldBooks(in: store).map { .string($0.name) }),
            "regexes": .array(regexes),
            "regexMacros": .object(scopedMacros(character: character, lastMessageID: chat.messages.count - 1, store: store).mapValues(JSONValue.string)),
            "theme": store.chatAppearanceValue,
            "extensionSettings": helperExtensionSettings(store: store),
            "lorebookSettings": helperLorebookSettings(store: store),
            "event": store.helperEvents.last(where: { $0["conversationID"]?.stringValue == chat.id.uuidString }) ?? .null,
            "events": .array(store.helperEvents.filter { $0["conversationID"]?.stringValue == chat.id.uuidString })
        ])
    }

    func call(_ method: String, arguments: [JSONValue]) async throws -> JSONValue {
        guard let store, !store.isRecovering, store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else {
            throw HelperBridgeError.unavailable(String(localized: "脚本功能已关闭、数据恢复中，或原会话已不存在。"))
        }
        if let presetID = context.presetID {
            return try await callPreset(method, arguments: arguments, store: store, presetID: presetID)
        }
        guard let chat = store.state.conversations.first(where: { $0.id == context.conversationID }) else {
            throw HelperBridgeError.unavailable(String(localized: "原会话已不存在。"))
        }
        // An old message frame must not mutate a different message after deletion/reindexing.
        if let id = context.messageID, !chat.messages.contains(where: { $0.id == id }) {
            throw HelperBridgeError.unavailable(String(localized: "原消息已删除，渲染环境已失效。"))
        }
        if let variantID = context.messageVariantID,
           chat.messages.first(where: { $0.id == context.messageID })?.activeVariantID != variantID {
            throw HelperBridgeError.unavailable(String(localized: "原回复版本已切换，渲染环境已失效。"))
        }
        let first = arguments.first ?? .null
        if let result = try await callRuntimeEvent(method, arguments: arguments, store: store) { return result }
        if let result = try callPresetContent(method, arguments: arguments, store: store) { return result }
        switch method {
        case "saveHostChat":
            try saveHostMessageChanges(first, chat: chat, store: store)
            return snapshot()
        case "saveHostChatVariables":
            guard let rows = first.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "消息变量更新必须为数组。")) }
            var targets: [MessageTarget] = []
            var seen: Set<String> = []
            for row in rows {
                guard let uuid = row["uuid"]?.stringValue,
                      seen.insert(uuid).inserted else {
                    throw HelperBridgeError.unavailable(String(localized: "变量所属消息已变化或重复。"))
                }
                var target = try messageTarget(.object(["message_uuid": .string(uuid),
                                                       "message_variant_uuid": row["variant_uuid"] ?? .null]), chat: chat, store: store)
                var message = target.message
                guard let activeID = row["variant_uuid"]?.stringValue,
                      message.activeVariantID.uuidString == activeID,
                      let variables = row["variables"]?.arrayValue,
                      variables.allSatisfy({ $0.objectValue != nil }),
                      let baseline = row["baseline"]?.arrayValue,
                      let variantIDs = row["variant_uuids"]?.arrayValue else {
                    throw HelperBridgeError.unavailable(String(localized: "消息或回复版本已变化，不能保存旧脚本中的变量。"))
                }
                var pages = message.helperVariantValues
                guard variables.count == pages.count,
                      variantIDs == pages.map({ .string($0.id.uuidString) }),
                      baseline.count == pages.count else {
                    throw HelperBridgeError.unavailable(String(localized: "消息版本或变量已经更新，请重新读取后再保存。"))
                }
                for page in pages.indices {
                    pages[page].helperData = try mergeVariableTable(variables[page], baseline: baseline[page],
                                                                   current: .object(pages[page].helperData ?? [:]))
                }
                message.helperData = pages[message.variantIndex].helperData
                message.variants = pages
                target.message = message
                targets.append(target)
            }
            guard !targets.isEmpty else { return snapshot() }
            let changes = try applyingMessageTargets(targets, to: chat, store: store)
            try saveHelperConversation(store: store, conversationID: chat.id,
                                       generationVariables: changes.journal, changesGenerationVariables: changes.changesJournal) {
                $0.messages = changes.chat.messages
            }
            return snapshot()
        case "composer":
            guard store.chatComposer.activeConversationID == chat.id, store.state.selectedConversationID == chat.id else {
                throw HelperBridgeError.unavailable(String(localized: "原生聊天输入框已切换或关闭。"))
            }
            switch first["action"]?.stringValue {
            case "generate":
                guard first["type"]?.stringValue == "normal", first["options"]?.objectValue?.isEmpty != false else {
                    throw HelperBridgeError.unavailable(String(localized: "getContext().generate 当前仅支持 normal 与空选项；其他生成模式尚未适配。"))
                }
                guard !store.isGenerating(conversationID: chat.id) else { throw HelperBridgeError.unavailable(String(localized: "生成过程中不能再次发送。")) }
                let submission = store.chatComposer.captureSubmission(conversationID: chat.id)
                let text = submission?.text ?? store.chatComposer.draft
                guard store.validateGenerationConnection(conversationID: chat.id) else { throw HelperBridgeError.unavailable(String(localized: "请先连接聊天 API。")) }
                store.chatComposer.setFocused(false)
                await store.generateReply(to: text, conversationID: chat.id,
                                          appendingUserMessage: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                          onAccepted: {
                    if let submission { store.chatComposer.acceptSubmission(submission) }
                })
                return .null
            case "stop":
                let wasGenerating = store.isGenerating(conversationID: chat.id)
                store.stopGeneration(conversationID: chat.id)
                return .bool(wasGenerating)
            case "draft":
                guard let text = first["text"]?.stringValue else { throw HelperBridgeError.unavailable(String(localized: "输入内容必须是文字。")) }
                store.chatComposer.setDraft(text)
            case "focus": store.chatComposer.setFocused(first["focused"]?.boolValue ?? true)
            case "send":
                guard !store.isGenerating(conversationID: chat.id) else { throw HelperBridgeError.unavailable(String(localized: "生成过程中不能再次发送。")) }
                if let text = first["text"]?.stringValue { store.chatComposer.setDraft(text) }
                return .bool(store.chatComposer.send())
            default: throw HelperBridgeError.unavailable(String(localized: "未知的聊天输入操作。"))
            }
            return .null
        case "variables":
            let option = arguments.count > 1 ? arguments[1] : .object(["type": .string("chat")])
            let type = option["type"]?.stringValue ?? "chat"
            if type == "message" {
                var target = try messageTarget(option, chat: chat, store: store)
                target.message.helperData = try mergeVariableTable(first, baseline: option["variable_baseline"],
                                                                  current: .object(target.message.helperData ?? [:]))
                target.message.captureActiveVariant()
                let changes = try applyingMessageTargets([target], to: chat, store: store)
                try saveHelperConversation(store: store, conversationID: chat.id,
                                           generationVariables: changes.journal, changesGenerationVariables: changes.changesJournal) {
                    $0.messages = changes.chat.messages
                }
            } else if type == "chat" {
                let values = try mergeVariableTable(first, baseline: option["variable_baseline"], current: .object(chat.variables))
                try saveHelperConversation(store: store, conversationID: chat.id) { $0.variables = values }
            } else {
                let key: String
                switch type {
                case "global": key = "global"
                case "character":
                    guard let id = chat.characterID else { throw HelperBridgeError.unavailable(String(localized: "没有当前角色。")) }
                    key = "character:\(id.uuidString)"
                case "preset":
                    guard let presetID = scopedPresetID(in: store),
                          option["preset_uuid"] == nil || option["preset_uuid"]?.stringValue == presetID.uuidString else {
                        throw HelperBridgeError.unavailable(String(localized: "变量所属预设已切换或未选择，请重新读取。"))
                    }
                    key = "preset:\(presetID.uuidString)"
                case "script":
                    guard let id = option["script_id"]?.stringValue ?? context.scriptID else { throw HelperBridgeError.unavailable(String(localized: "没有当前脚本。")) }
                    guard conversationScripts(store: store, chat: chat).contains(where: { $0.id == id }) else { throw HelperBridgeError.unavailable(String(localized: "脚本已移除或不属于当前运行环境。")) }
                    key = "script:\(id)"
                case "extension":
                    guard let id = option["extension_id"]?.stringValue else { throw HelperBridgeError.unavailable(String(localized: "缺少 extension_id。")) }
                    key = "extension:\(id)"
                default: throw HelperBridgeError.unavailable(String(localized: "未支持的变量作用域：\(type)"))
                }
                let values = try mergeVariableTable(first, baseline: option["variable_baseline"],
                                                    current: variableScopeValue(key: key, store: store, chat: chat))
                try saveHelperVariables(values, key: key, store: store)
            }
            return snapshot()
        case "setChatMessages":
            guard let rows = first.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "消息必须为数组。")) }
            guard !rows.isEmpty else { return snapshot() }
            let edits = try groupedMessageEdits(rows, chat: chat, store: store)
            var targets: [MessageTarget] = []
            var changedIndices: [Int] = []
            var swipedIndices: [Int] = []
            for edit in edits {
                var target = edit.target
                let index = target.index
                var fields = edit.fields
                let baseline = fields.removeValue(forKey: "variable_baseline")
                let swipeBaseline = fields.removeValue(forKey: "swipes_data_baseline")
                let ordinary = fields["message"] != nil || fields["data"] != nil
                if let data = fields["data"] {
                    fields["data"] = .object(try mergeVariableTable(data, baseline: baseline,
                                                                   current: .object(target.message.helperData ?? [:])))
                } else if !ordinary, let data = fields["swipes_data"], let swipeBaseline {
                    fields["swipes_data"] = try mergeSwipeVariables(data, baseline: swipeBaseline,
                        current: .array(target.message.helperVariantValues.map { .object($0.helperData ?? [:]) }))
                }
                let original = target.message
                if let baseline = fields["received_message_baseline"], baseline.stringValue != original.content {
                    throw HelperBridgeError.unavailable(String(localized: "消息或回复版本已变化，不能保存旧脚本中的变量。"))
                }
                let previous = target.message.variantIndex
                try target.message.applyHelperPatch(.object(fields))
                if store.isGenerating(conversationID: chat.id),
                   !changesOnlyMessageVariables(from: original, to: target.message),
                   !(edits.count == 1 && allowsReceivedReplyEdit(edit, chat: chat, store: store)) {
                    throw HelperBridgeError.unavailable(String(localized: "生成过程中只能更新变量，不能改写聊天正文或回复版本。"))
                }
                targets.append(target)
                changedIndices.append(index)
                if previous != target.message.variantIndex { swipedIndices.append(index) }
            }
            let changes = try applyingMessageTargets(targets, to: chat, store: store)
            var updated = changes.chat
            if changedIndices.contains(0) { store.synchronizeHelperGreeting(&updated) }
            let previousGreetingID = swipedIndices.contains(0) && store.greetingResetsFollowingMessages(characterID: chat.characterID)
                ? store.helperGreetingID(conversation: chat) : nil
            let removed = store.clearFollowingMessagesForGreetingChange(&updated, didChangeGreeting:
                swipedIndices.contains(0) && previousGreetingID != nil && updated.selectedGreetingID != nil
                    && previousGreetingID != updated.selectedGreetingID)
            try saveHelperConversation(store: store, conversationID: chat.id,
                                       generationVariables: changes.journal, changesGenerationVariables: changes.changesJournal) { conversation in
                conversation.messages = updated.messages
                conversation.selectedGreetingID = updated.selectedGreetingID
            }
            store.invalidateMessagePresentation()
            if !removed.isEmpty { store.dispatchPluginEvent("MESSAGE_DELETED", conversationID: chat.id, messageIndices: removed) }
            let remainingChanges = changedIndices.filter { updated.messages.indices.contains($0) }
            let remainingSwipes = swipedIndices.filter { updated.messages.indices.contains($0) }
            let refresh = arguments.dropFirst().first?["refresh"]?.stringValue
            if refresh != "none" {
                store.dispatchPluginEvent("MESSAGE_UPDATED", conversationID: chat.id, messageIndices: remainingChanges)
            }
            if !remainingSwipes.isEmpty { store.dispatchPluginEvent("MESSAGE_SWIPED", conversationID: chat.id, messageIndices: remainingSwipes) }
            if swipedIndices.contains(0), updated.selectedGreetingID != nil {
                store.dispatchPluginEvent("CHARACTER_FIRST_MESSAGE_SELECTED", conversationID: chat.id, messageIndices: [0])
            }
            if refresh == "all" { store.dispatchPluginEvent("CHAT_CHANGED", conversationID: chat.id, messageIndices: []) }
            return snapshot()
        case "rotateChatMessages":
            guard arguments.count >= 3, !store.isGenerating(conversationID: chat.id) else { throw HelperBridgeError.unavailable(String(localized: "当前不能调整消息顺序。")) }
            if arguments.count > 4, arguments[4]["message_uuids"]?.arrayValue != chat.messages.map({ .string($0.id.uuidString) }) {
                throw HelperBridgeError.unavailable(String(localized: "聊天顺序已经变化，请重新读取后调整。"))
            }
            let messages = try HelperMessageStructure.rotating(chat.messages, boundaries: Array(arguments.prefix(3)))
            try saveHelperConversation(store: store, conversationID: chat.id) { $0.messages = messages }
            store.invalidateMessagePresentation()
            store.dispatchPluginEvent("CHAT_CHANGED", conversationID: chat.id, messageIndices: [])
            return snapshot()
        case "createChatMessages":
            guard !store.isGenerating(conversationID: chat.id) else { throw HelperBridgeError.unavailable(String(localized: "生成过程中不能插入聊天消息。")) }
            let rows = try HelperMessageStructure.creating(first)
            let settings = arguments.count > 1 ? arguments[1] : .null
            let identity = arguments.count > 2 ? arguments[2] : .null
            let index = try HelperMessageStructure.inserting(settings: settings, identity: identity, into: chat.messages)
            guard !rows.isEmpty else { return snapshot() }
            try saveHelperConversation(store: store, conversationID: chat.id) { $0.messages.insert(contentsOf: rows, at: index) }
            store.dispatchPluginEvent(rows.last?.role == .user ? "MESSAGE_SENT" : "MESSAGE_RECEIVED", conversationID: chat.id, messageIndices: Array(index..<(index + rows.count)))
            return snapshot()
        case "deleteChatMessages":
            let identity = arguments.count > 2 ? arguments[2] : .null
            let indices = try HelperMessageStructure.deleting(first, identity: identity, from: chat.messages) { index in
                store.helperMessage(chat: chat, index: index).activeVariantID
            }
            try store.deleteHelperChatMessages(at: indices, conversationID: chat.id)
            return snapshot()
        case "triggerSlash":
            guard let command = first.stringValue, command.hasPrefix("/") else { throw HelperBridgeError.unavailable(String(localized: "需要 Slash 命令。")) }
            return .string(try await store.executeHelperSlash(command, context: context))
        case "substitudeMacros":
            let character = store.state.characters.first { $0.id == chat.characterID }
            return .string(MacroExpander.expand(first.stringValue ?? "", character: character, userName: scopedUserName(in: store), persona: scopedPersona(in: store)))
        case "loadWorldInfo":
            guard let name = first.stringValue, !name.isEmpty else { return .null }
            guard let source = try? worldbookSource(name, store: store, chat: chat) else { return .null }
            var value = source.raw.objectValue ?? [:]
            let sourceKeys = source.raw["entries"]?.objectValue?.keys.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }.filter { source.raw["entries"]?[$0]?.objectValue != nil }
            var entries: [String: JSONValue] = [:]
            for (index, item) in source.entries.enumerated() {
                let key = sourceKeys.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? item.0.id
                entries[key] = item.0.nativeWorldInfoValue(fallbackID: index, enabled: item.1, mode: item.2)
            }
            if source.raw["entries"]?.arrayValue != nil { value["originalData"] = source.raw }
            value["entries"] = .object(entries)
            return .object(value)
        case "getWorldbook", "getLorebookEntries":
            // Enablement controls prompt injection, never permission to read a
            // locally imported source. Disabled and unbound books remain readable.
            let entries = try worldbook(first.stringValue ?? "", store: store, chat: chat)
            return .array(entries.enumerated().map { index, item in
                method == "getWorldbook"
                    ? item.0.helperValue(fallbackID: index, enabled: item.1, mode: item.2)
                    : item.0.legacyHelperValue(fallbackID: index, enabled: item.1, mode: item.2)
            })
        case "setTheme":
            try store.applyChatAppearance(first)
            return snapshot()
        case "getCharacter":
            let target = first.stringValue ?? "current"
            guard let character = store.state.characters.first(where: { target == "current" ? $0.id == chat.characterID : $0.name == target || $0.id.uuidString + ".png" == target }) else {
                throw HelperBridgeError.unavailable(String(localized: "找不到角色卡：\(target)"))
            }
            return .object(["avatar": .string(character.id.uuidString + ".png"), "version": character.data["character_version"] ?? .string(""),
                            "creator": character.data["creator"] ?? .string(""), "creator_notes": character.data["creator_notes"] ?? .string(""),
                            "worldbook": character.hasHelperWorldbook ? .string(character.worldBookName) : .null,
                            "description": character.data["description"] ?? .string(""), "first_messages": .array(([character.firstMessage] + character.alternateGreetings).map(JSONValue.string)),
                            "extensions": character.data["extensions"] ?? .object([:])])
        case "generate", "generateRaw":
            let operation = store.generationSource(for: chat.id)
            guard let profile = operation?.profile ?? store.profile(for: chat.id) else {
                throw HelperBridgeError.unavailable(String(localized: "请先配置 API。"))
            }
            let target = context.messageID.flatMap { id -> ChatLogMessageTarget? in
                let row = chat.messages.first { $0.id == id }
                let role = row?.role ?? (operation?.id == id ? .assistant : nil)
                guard let role else { return nil }
                return .init(messageID: id, variantID: context.messageVariantID ?? row?.activeVariantID, role: role)
            }
            let apiKey = store.apiKey(for: profile)
            let log = store.beginChatGenerationLog(conversationID: chat.id,
                origin: method == "generateRaw" ? .helperRaw : .helper, model: profile.model,
                credential: apiKey, targets: target.map { [$0] } ?? [])
            if let source = context.scriptID { log?.record(.script, name: method, content: source) }
            do {
                let generationRequest = try HelperGenerationRequest(method: method, value: first)
                if let input = generationRequest.userInput { log?.record(.input, content: input) }
                let runtimePreset = scopedPreset(in: store)
                let preset: ImportedPreset?
                if let name = generationRequest.presetName, name != "in_use" {
                    let candidates = store.state.presets.filter { $0.name == name }
                    guard candidates.count == 1 else {
                        throw HelperBridgeError.unavailable(String(localized: "请求的预设不存在或名称不唯一。"))
                    }
                    preset = candidates[0]
                } else { preset = runtimePreset }
                let persona = scopedPersona(in: store)
                let userName = scopedUserName(in: store)
                let worldBooks = scopedWorldBooks(in: store)
                let settings = store.state.importedSettings
                if let failure = store.capturedGenerationConnectionFailure(profile: profile, apiKey: apiKey, conversationID: chat.id) {
                    throw HelperBridgeError.unavailable(failure)
                }
                let character = store.state.characters.first { $0.id == chat.characterID }
                let generationParameters = preset?.generation.mappingStopSequences {
                    MacroExpander.expand($0, character: character, userName: userName, persona: persona)
                }
                // A one-request preset supplies prompts and model parameters only.
                // It never activates that preset's regex or script environment.
                let rules = store.pluginManager.resolvedRegexRules(additionalScripts: store.embeddedRegexScripts(character: character, preset: runtimePreset), enabledOverrides: store.state.regexEnabledOverrides)
                var messages: [APIChatMessage]
                if let ordered = generationRequest.orderedPrompts {
                    messages = ordered
                } else {
                    let injections = try await HelperRuntimeEventHub.shared.collectPromptInjections(
                        store: store, conversationID: chat.id, additional: generationRequest.injections, log: log)
                    log?.recordInjections(injections)
                    guard let current = store.state.conversations.first(where: { $0.id == chat.id }) else {
                        throw HelperBridgeError.unavailable(String(localized: "原会话已不存在。"))
                    }
                    var source = current
                    if let limit = generationRequest.historyLimit { source.messages = Array(source.messages.suffix(limit)) }
                    let lastMessageID = source.messages.count - (generationRequest.userInput == nil ? 1 : 0)
                    let macros = scopedMacros(character: character, lastMessageID: lastMessageID, store: store)
                    if let input = generationRequest.userInput {
                        let text = PluginRegexRuntime.transform(input, rules: rules, placement: 1, isPrompt: false,
                                                                macros: macros, log: log, phase: "source")
                        source.messages.append(ChatMessage(role: .user, content: text))
                    }
                    let promptRegex = GenerationRegexProcessor(rules: rules.map(\.raw), macros: macros, log: log)
                    messages = try await PromptBuilder().messages(conversation: source, character: character, worldBooks: worldBooks, preset: preset, userName: userName, persona: persona, settings: settings,
                        templateVariables: PromptTemplateVariables.snapshot(store: store, conversation: source, preset: preset),
                        allowsTemplates: store.runtimeConfiguration.enabled && store.runtimeConfiguration.runScripts,
                        templateWorldBooks: store.state.worldBooks, scriptPrompts: injections,
                        historyTransform: { message, depth in
                            guard message.role != .system else { return message.content }
                            return await promptRegex.promptText(message.content, placement: message.role == .assistant ? 2 : 1, depth: depth, messageID: message.id)
                        }, worldInfoTransform: { content, depth in
                            await promptRegex.worldInfoText(content, depth: depth)
                        }, worldInfoObserver: ChatGenerationLog.worldInfoObserver(for: log))
                }
                try Task.checkCancellation()
                guard store.state.conversations.contains(where: { $0.id == chat.id }) else { throw HelperBridgeError.unavailable(String(localized: "原会话已不存在。")) }
                if let messageID = context.messageID {
                    guard let current = store.state.conversations.first(where: { $0.id == chat.id })?.messages.first(where: { $0.id == messageID }),
                          context.messageVariantID == nil || current.activeVariantID == context.messageVariantID else {
                        throw HelperBridgeError.unavailable(String(localized: "原消息或回复版本已变化。"))
                    }
                }
                // Raw callers own the complete order. Normal generation already
                // included input in history, world-info matching and depth planning.
                if generationRequest.orderedPrompts != nil, let input = generationRequest.userInput {
                    messages.append(.init(role: .user, content: input))
                }
                if let failure = store.capturedGenerationConnectionFailure(profile: profile, apiKey: apiKey, conversationID: chat.id) {
                    throw HelperBridgeError.unavailable(failure)
                }
                log?.recordPrompts(messages)
                if generationRequest.streams {
                    var projection = HelperGenerationStreamProjection()
                    let text = try await store.performScriptGeneration(profile: profile, apiKey: apiKey, messages: messages,
                                                                      generation: generationParameters, streaming: true, conversationID: chat.id, log: log) { update in
                        try Task.checkCancellation()
                        let hub = HelperRuntimeEventHub.shared
                        for delivery in projection.deliveries(update, generationID: generationRequest.id,
                                                              hasReceivers: hub.hasReceivers(store: store, conversationID: chat.id)) {
                            try await HelperRuntimeEventHub.shared.emit(store: store, conversationID: chat.id,
                                                                        event: delivery.0, arguments: delivery.1, log: log)
                        }
                    }
                    store.chatGenerationLogs.finish(log, state: .completed)
                    return .string(text)
                }
                let result = try await store.performScriptGeneration(profile: profile, apiKey: apiKey, messages: messages,
                                                                    generation: generationParameters, streaming: false, conversationID: chat.id, log: log) { _ in }
                store.chatGenerationLogs.finish(log, state: .completed)
                return .string(result)
            } catch {
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                if !cancelled { log?.record(.error, content: GenerationFailure.message(for: error)) }
                store.chatGenerationLogs.finish(log, state: cancelled ? .stopped : .failed)
                throw error
            }
        case "log":
            let message = first.stringValue ?? first.prettyPrintedString()
            runtimeLog(in: store)?.record(.script, name: context.scriptID ?? "console", content: message)
            store.appendHelperLog(message)
            return .null
        case "eventEmit":
            guard let name = first.stringValue, !name.isEmpty else { throw HelperBridgeError.unavailable(String(localized: "事件名称不能为空。")) }
            try await HelperRuntimeEventHub.shared.emit(store: store, conversationID: chat.id, event: name,
                                                        arguments: Array(arguments.dropFirst()), log: runtimeLog(in: store))
            return .null
        case "scriptButtons":
            guard let id = context.scriptID, let buttons = first.arrayValue,
                  buttons.allSatisfy({ $0["name"]?.stringValue != nil && $0["visible"]?.boolValue != nil }) else {
                throw HelperBridgeError.unavailable(String(localized: "脚本按钮需要 name 和 visible。"))
            }
            let actions = arguments.dropFirst().first?.arrayValue?.compactMap(\.stringValue) ?? []
            HelperScriptControls.shared(store: store).replaceButtons(buttons, scriptID: id, conversationID: chat.id,
                                                                     documentID: runtimeDocumentID, composerActions: actions)
            return .null
        case "floatingWindows":
            let scripts = conversationScripts(store: store, chat: chat).filter(\.isRunnable)
            return try reportFloatingWindows(first, store: store, scripts: scripts)
        default: throw HelperBridgeError.unavailable(String(localized: "当前原生宿主未实现酒馆助手接口：\(method)"))
        }
    }

    private struct MessageTarget {
        let index: Int
        var message: ChatMessage
        let operation: ActiveChatGeneration?
    }

    private struct MessageEdits {
        let target: MessageTarget
        var fields: [String: JSONValue]
    }

    private func groupedMessageEdits(_ rows: [JSONValue], chat: Conversation, store: AppStore) throws -> [MessageEdits] {
        var edits: [Int: MessageEdits] = [:]
        for row in rows {
            guard let fields = row.objectValue else { throw HelperBridgeError.unavailable(String(localized: "消息必须为数组。")) }
            let target = try messageTarget(row, chat: chat, store: store)
            if var existing = edits[target.index] {
                guard existing.target.message.activeVariantID == target.message.activeVariantID else {
                    throw HelperBridgeError.unavailable(String(localized: "消息或回复版本已变化，不能保存旧脚本中的变量。"))
                }
                for (key, value) in fields { existing.fields[key] = value }
                edits[target.index] = existing
            } else { edits[target.index] = MessageEdits(target: target, fields: fields) }
        }
        return edits.keys.sorted().compactMap { edits[$0] }
    }

    private func changesOnlyMessageVariables(from original: ChatMessage, to changed: ChatMessage) -> Bool {
        var before = original.helperValue(index: 0, name: "").objectValue ?? [:]
        var after = changed.helperValue(index: 0, name: "").objectValue ?? [:]
        for key in ["data", "swipes_data"] { before[key] = nil; after[key] = nil }
        return before == after
    }

    private func allowsReceivedReplyEdit(_ edit: MessageEdits, chat: Conversation, store: AppStore) -> Bool {
        let message = edit.target.message
        guard let operation = store.finishingGenerations[chat.id], edit.target.operation == nil,
              let runtimeDocumentID, let scriptID = context.scriptID, context.messageID == nil,
              message.role == .assistant, message.generationState == .completed,
              message.id == (operation.replacingMessageID ?? operation.id), message.activeVariantID == operation.id,
              edit.fields["message_uuid"]?.stringValue == message.id.uuidString,
              edit.fields["message_variant_uuid"]?.stringValue == operation.id.uuidString,
              edit.fields["received_message_baseline"] != nil,
              edit.fields["message"]?.stringValue != nil,
              edit.fields.keys.allSatisfy({ ["message_id", "message_uuid", "message_variant_uuid",
                                             "received_message_baseline", "message"].contains($0) }) else { return false }
        return store.conversationScriptRuntime.ownsScript(scriptID, documentID: runtimeDocumentID,
                                                         conversationID: chat.id, operationID: operation.id)
    }

    private func messageTarget(_ option: JSONValue, chat: Conversation, store: AppStore) throws -> MessageTarget {
        let operation = liveGeneration
        let projected = operation.flatMap { generationMessage(chat: chat, operation: $0, store: store) }
        let index: Int
        if let uuid = option["message_uuid"]?.stringValue {
            if let projected, projected.1.id.uuidString == uuid { index = projected.0 }
            else if let found = chat.messages.firstIndex(where: { $0.id.uuidString == uuid }) { index = found }
            else { throw HelperBridgeError.unavailable(String(localized: "变量所属消息已删除。")) }
        } else {
            let value = option["message_id"] ?? .number(-1)
            guard let requested = value.intValue ?? (value.stringValue == "latest" ? -1 : Int(value.stringValue ?? "")) else {
                throw HelperBridgeError.unavailable(String(localized: "无效的消息序号。"))
            }
            let count = chat.messages.count + (operation?.replacingMessageID == nil && projected != nil ? 1 : 0)
            index = requested < 0 ? count + requested : requested
            guard index >= 0, index < count else { throw HelperBridgeError.unavailable(String(localized: "消息序号越界。")) }
        }
        let target: MessageTarget
        if let projected, projected.0 == index,
           option["message_variant_uuid"] == nil || option["message_variant_uuid"]?.stringValue == projected.1.activeVariantID.uuidString {
            target = .init(index: index, message: projected.1, operation: operation)
        } else {
            guard chat.messages.indices.contains(index) else {
                throw HelperBridgeError.unavailable(String(localized: "变量所属回复版本已切换。"))
            }
            target = .init(index: index, message: store.helperMessage(chat: chat, index: index), operation: nil)
        }
        if let variant = option["message_variant_uuid"], variant.stringValue != target.message.activeVariantID.uuidString {
            throw HelperBridgeError.unavailable(String(localized: "变量所属回复版本已切换。"))
        }
        return target
    }

    /// Prepare the archive and live-generation journal together. A regenerating
    /// message's historical pages stay archived, while its new page uses op.id.
    private func applyingMessageTargets(_ targets: [MessageTarget], to chat: Conversation, store: AppStore) throws
        -> (chat: Conversation, journal: HelperGenerationVariables?, changesJournal: Bool) {
        var updated = chat
        var journal = store.pendingGenerationVariables(conversationID: chat.id)
        var changesJournal = false
        for target in targets {
            guard let operation = target.operation else {
                updated.messages[target.index] = target.message
                continue
            }
            guard store.generation(for: chat.id)?.id == operation.id, target.message.activeVariantID == operation.id else {
                throw HelperBridgeError.unavailable(String(localized: "变量所属回复版本已切换。"))
            }
            if operation.replacingMessageID != nil {
                var archived = store.helperMessage(chat: chat, index: target.index)
                var oldPages = archived.helperVariantValues
                let pages = target.message.helperVariantValues
                guard pages.count == oldPages.count + 1,
                      Array(pages.dropLast()).map(\.id) == oldPages.map(\.id) else {
                    throw HelperBridgeError.unavailable(String(localized: "消息或回复版本已变化，不能保存旧脚本中的变量。"))
                }
                for page in oldPages.indices { oldPages[page].helperData = pages[page].helperData }
                archived.helperData = oldPages[archived.variantIndex].helperData
                archived.variants = oldPages
                updated.messages[target.index] = archived
            }
            journal = .init(operationID: operation.id, conversationID: chat.id,
                            messageID: operation.replacingMessageID ?? operation.id, variantID: operation.id,
                            data: target.message.helperData ?? [:])
            changesJournal = true
        }
        return (updated, journal, changesJournal)
    }

    /// Variable arrays are values, never tables of identifiable preset rows.
    /// Distinct object edits merge; two edits of the same scalar/array conflict.
    private func mergeVariableValue(baseline: JSONValue?, proposed: JSONValue?, current: JSONValue?) throws -> JSONValue? {
        if proposed == baseline { return current }
        if current == baseline || current == proposed { return proposed }
        guard let before = baseline?.objectValue, let after = proposed?.objectValue, let actual = current?.objectValue else {
            throw HelperBridgeError.unavailable(String(localized: "变量已被其他操作修改，请重新读取后再保存。"))
        }
        var merged = actual
        for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
            merged[key] = try mergeVariableValue(baseline: before[key], proposed: after[key], current: actual[key])
        }
        return .object(merged)
    }

    private func mergeVariableTable(_ proposed: JSONValue, baseline: JSONValue?, current: JSONValue) throws -> [String: JSONValue] {
        guard let value = proposed.objectValue else { throw HelperBridgeError.unavailable(String(localized: "变量必须为对象。")) }
        guard let baseline else { return value } // Existing native extension callers perform explicit replacement.
        guard baseline.objectValue != nil else { throw HelperBridgeError.unavailable(String(localized: "变量基线必须为对象。")) }
        return try mergeVariableValue(baseline: baseline, proposed: proposed, current: current)?.objectValue ?? [:]
    }

    private func mergeSwipeVariables(_ proposed: JSONValue, baseline: JSONValue, current: JSONValue) throws -> JSONValue {
        guard let values = proposed.arrayValue, let before = baseline.arrayValue, let actual = current.arrayValue,
              (values + before + actual).allSatisfy({ $0.objectValue != nil }) else {
            throw HelperBridgeError.unavailable(String(localized: "消息或回复版本已变化，不能保存旧脚本中的变量。"))
        }
        guard values.count == before.count, values.count == actual.count else {
            guard current == baseline else { throw HelperBridgeError.unavailable(String(localized: "消息版本或变量已经更新，请重新读取后再保存。")) }
            return proposed
        }
        return .array(try values.indices.map {
            .object(try mergeVariableTable(values[$0], baseline: before[$0], current: actual[$0]))
        })
    }

    private func variableScopeValue(key: String, store: AppStore, chat: Conversation? = nil) -> JSONValue {
        if let saved = store.state.helperVariables[key] { return .object(saved) }
        if key == "global" { return sharedVariableScopes(store: store)["global"] ?? .object([:]) }
        if let chat, key == "character:\(chat.characterID?.uuidString ?? "none")" {
            return importedHelperVariables(from: store.state.characters.first { $0.id == chat.characterID }?.data, legacyCharacter: true) ?? .object([:])
        }
        if key.hasPrefix("preset:"), let preset = store.state.presets.first(where: { key == "preset:\($0.id.uuidString)" }) {
            return importedHelperVariables(from: preset.raw) ?? .object([:])
        }
        if key.hasPrefix("script:") {
            let scripts = context.presetID.map { store.activePresetScripts(presetID: $0) }
                ?? chat.map { conversationScripts(store: store, chat: $0) } ?? []
            return .object(scripts.first { key == "script:\($0.id)" }?.raw["data"]?.objectValue ?? [:])
        }
        return .object([:])
    }

    /// Public ST chat/mes/variables edits share the same canonical message and
    /// response identities as Helper. Only explicitly edited fields are merged.
    private func saveHostMessageChanges(_ payload: JSONValue, chat: Conversation, store: AppStore) throws {
        guard let rows = payload.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "聊天更新必须为数组。")) }
        let allowed: Set<String> = ["name", "role", "message", "is_hidden", "data", "extra", "swipe_id", "swipes", "swipes_data", "swipes_info"]
        var targets: [MessageTarget] = []
        var changed: [Int] = [], swiped: [Int] = [], seen: Set<String> = []
        for row in rows {
            guard let uuid = row["uuid"]?.stringValue, seen.insert(uuid).inserted,
                  let fields = row["fields"]?.objectValue, !fields.isEmpty, Set(fields.keys).isSubset(of: allowed),
                  let baseline = row["baseline"]?.objectValue, Set(baseline.keys) == Set(fields.keys) else {
                throw HelperBridgeError.unavailable(String(localized: "消息已删除、重复，或包含不支持的聊天字段。"))
            }
            var target = try messageTarget(.object(["message_uuid": .string(uuid),
                                                   "message_variant_uuid": row["variant_uuid"] ?? .null]), chat: chat, store: store)
            let index = target.index
            let original = target.message
            var message = original
            guard row["variant_uuid"]?.stringValue == message.activeVariantID.uuidString,
                  row["variant_uuids"]?.arrayValue == message.helperVariantValues.map({ .string($0.id.uuidString) }) else {
                throw HelperBridgeError.unavailable(String(localized: "原回复版本已变化，请重新读取消息后再保存。"))
            }
            let characterName = store.state.characters.first(where: { $0.id == chat.characterID })?.name ?? String(localized: "系统")
            let current = message.helperValue(index: index, name: message.role == .user ? scopedUserName(in: store) : characterName)
            var patch: [String: JSONValue] = [:]
            for (key, proposed) in fields {
                if key == "data" {
                    patch[key] = .object(try mergeVariableTable(proposed, baseline: baseline[key],
                                                               current: current[key] ?? .object([:])))
                } else if key == "swipes_data" {
                    patch[key] = try mergeSwipeVariables(proposed, baseline: baseline[key] ?? .null,
                                                        current: current[key] ?? .array([]))
                } else {
                    patch[key] = try HelperPresetAdapter.merging(baseline: baseline[key] ?? .null, proposed: proposed,
                                                                 current: current[key] ?? .null, path: String(localized: "消息.\(key)"))
                }
            }
            let oldIndex = message.variantIndex
            // ST saves both page arrays and the selected message. Apply arrays
            // first, then explicit active-page values without losing either.
            let pages = patch.filter { ["swipe_id", "swipes", "swipes_data", "swipes_info"].contains($0.key) }
            if !pages.isEmpty { try message.applyHelperPatch(.object(pages)) }
            let ordinary = patch.filter { !pages.keys.contains($0.key) }
            if !ordinary.isEmpty { try message.applyHelperPatch(.object(ordinary)) }
            guard !store.isGenerating(conversationID: chat.id)
                    || changesOnlyMessageVariables(from: original, to: message) else {
                throw HelperBridgeError.unavailable(String(localized: "生成过程中只能保存变量，不能修改聊天正文或回复版本。"))
            }
            target.message = message
            targets.append(target)
            changed.append(index)
            if message.variantIndex != oldIndex { swiped.append(index) }
        }
        guard !changed.isEmpty else { return }
        let changes = try applyingMessageTargets(targets, to: chat, store: store)
        var updated = changes.chat
        if changed.contains(0) { store.synchronizeHelperGreeting(&updated) }
        let previousGreeting = swiped.contains(0) && store.greetingResetsFollowingMessages(characterID: chat.characterID)
            ? store.helperGreetingID(conversation: chat) : nil
        let removed = store.clearFollowingMessagesForGreetingChange(&updated, didChangeGreeting:
            swiped.contains(0) && previousGreeting != nil && updated.selectedGreetingID != nil && previousGreeting != updated.selectedGreetingID)
        try saveHelperConversation(store: store, conversationID: chat.id,
                                   generationVariables: changes.journal, changesGenerationVariables: changes.changesJournal) {
            $0.messages = updated.messages; $0.selectedGreetingID = updated.selectedGreetingID
        }
        store.invalidateMessagePresentation()
        if !removed.isEmpty { store.dispatchPluginEvent("MESSAGE_DELETED", conversationID: chat.id, messageIndices: removed) }
        store.dispatchPluginEvent("MESSAGE_UPDATED", conversationID: chat.id, messageIndices: changed.filter { updated.messages.indices.contains($0) })
        if !swiped.isEmpty { store.dispatchPluginEvent("MESSAGE_SWIPED", conversationID: chat.id, messageIndices: swiped.filter { updated.messages.indices.contains($0) }) }
    }

    /// A preset page is a separate runtime surface, never a view onto whichever
    /// conversation happened to be selected before opening the preset library.
    private func buildPresetSnapshot(store: AppStore, presetID: UUID) -> JSONValue {
        guard let preset = store.state.presets.first(where: { $0.id == presetID }) else { return .object([:]) }
        let scripts = store.activePresetScripts(presetID: presetID)
        let controls = HelperScriptControls.shared(store: store)
        var scopes = sharedVariableScopes(store: store)
        scopes["preset"] = store.state.helperVariables["preset:\(presetID.uuidString)"].map(JSONValue.object)
            ?? importedHelperVariables(from: preset.raw) ?? .object([:])
        for script in scripts {
            scopes["script:\(script.id)"] = store.state.helperVariables["script:\(script.id)"].map(JSONValue.object) ?? script.raw["data"] ?? .object([:])
        }
        let scriptProjection = projectionCache.scripts(scripts, scopes: scopes) { script in
            controls.buttons(for: script, conversationID: context.conversationID)
        }
        let presetProjection = projectionCache.preset(preset)
        let regexes = projectionCache.regexes(store: store, character: nil, preset: preset)
        let events = store.helperEvents.filter { $0["conversationID"]?.stringValue == context.conversationID.uuidString }
        return .object([
            "runtimeSurface": .string("preset"), "chatID": .string(context.conversationID.uuidString),
            "presetID": .string(presetID.uuidString), "messages": .array([]), "scopes": .object(scopes),
            "messageID": .null, "scriptID": context.scriptID.map(JSONValue.string) ?? .null,
            "scripts": .array(scriptProjection.metadata), "scriptTrees": scriptProjection.trees,
            "character": .null, "characterID": .null, "characterName": .null, "characters": .array([]),
            "chatWorldbookName": .null, "worldbookNames": .array([]), "globalWorldbookNames": .array([]),
            "isGenerating": .bool(false), "userName": .string(scopedUserName(in: store)),
            "presetName": .string(preset.name), "presetNames": .array(store.state.presets.map { .string($0.name) }),
            "preset": presetProjection.value,
            "chatCompletionSettings": presetProjection.hostValue,
            "regexes": .array(regexes),
            "regexMacros": .object(scopedMacros(character: nil, lastMessageID: -1, store: store).mapValues(JSONValue.string)),
            "theme": store.chatAppearanceValue, "event": events.last ?? .null, "events": .array(events),
            "extensionSettings": helperExtensionSettings(store: store),
            "lorebookSettings": helperLorebookSettings(store: store)
        ])
    }

    /// Keep this whitelist explicit. Chat mutations and generation cannot fall
    /// through to the ordinary bridge and acquire the selected chat implicitly.
    private func callPreset(_ method: String, arguments: [JSONValue], store: AppStore, presetID: UUID) async throws -> JSONValue {
        guard let preset = store.state.presets.first(where: { $0.id == presetID }) else {
            throw HelperBridgeError.unavailable(String(localized: "原预设已切换或删除，脚本环境已失效。"))
        }
        let first = arguments.first ?? .null
        let scripts = store.activePresetScripts(presetID: presetID)
        if let result = try await callRuntimeEvent(method, arguments: arguments, store: store) { return result }
        if let result = try callPresetContent(method, arguments: arguments, store: store) { return result }
        switch method {
        case "variables":
            let option = arguments.count > 1 ? arguments[1] : .null
            let type = option["type"]?.stringValue ?? "chat"
            let key: String
            switch type {
            case "global": key = "global"
            case "preset":
                guard option["preset_uuid"] == nil || option["preset_uuid"]?.stringValue == presetID.uuidString else {
                    throw HelperBridgeError.unavailable(String(localized: "变量所属预设与当前运行环境不符。"))
                }
                key = "preset:\(presetID.uuidString)"
            case "script":
                guard let id = option["script_id"]?.stringValue ?? context.scriptID,
                      scripts.contains(where: { $0.id == id }) else {
                    throw HelperBridgeError.unavailable(String(localized: "脚本已移除或不属于当前预设。"))
                }
                key = "script:\(id)"
            case "extension":
                guard let id = option["extension_id"]?.stringValue?.nonEmpty else {
                    throw HelperBridgeError.unavailable(String(localized: "缺少 extension_id。"))
                }
                key = "extension:\(id)"
            default: throw HelperBridgeError.unavailable(String(localized: "预设页面没有 \(type) 变量作用域。"))
            }
            let values = try mergeVariableTable(first, baseline: option["variable_baseline"],
                                               current: variableScopeValue(key: key, store: store))
            try saveHelperVariables(values, key: key, store: store)
            return snapshot()
        case "scriptButtons":
            guard let id = context.scriptID, scripts.contains(where: { $0.id == id }),
                  let buttons = first.arrayValue,
                  buttons.allSatisfy({ $0["name"]?.stringValue != nil && $0["visible"]?.boolValue != nil }) else {
                throw HelperBridgeError.unavailable(String(localized: "当前预设脚本按钮需要 name 和 visible。"))
            }
            HelperScriptControls.shared(store: store).replaceButtons(buttons, scriptID: id, conversationID: context.conversationID,
                                                                     documentID: runtimeDocumentID)
            return .null
        case "floatingWindows": return try reportFloatingWindows(first, store: store, scripts: scripts)
        case "eventEmit", "emitEvent":
            guard let name = first.stringValue?.nonEmpty else { throw HelperBridgeError.unavailable(String(localized: "事件名称不能为空。")) }
            try await HelperRuntimeEventHub.shared.emit(store: store, conversationID: context.conversationID, event: name, arguments: Array(arguments.dropFirst()))
            return .null
        case "log":
            let message = first.stringValue ?? first.prettyPrintedString()
            store.appendHelperLog(message)
            return .null
        case "setTheme":
            try store.applyChatAppearance(first)
            return snapshot()
        case "getPresetNames": return .array(store.state.presets.map { .string($0.name) })
        case "getLoadedPresetName": return .string(preset.name)
        case "getScriptTrees":
            let scope = first["type"]?.stringValue ?? first.stringValue ?? "preset"
            guard ["global", "preset", "character"].contains(scope) else {
                throw HelperBridgeError.unavailable(String(localized: "未知的脚本树作用域。"))
            }
            return snapshot()["scriptTrees"]?[scope] ?? .array([])
        case "getTavernRegexes": return snapshot()["regexes"] ?? .array([])
        case "substitudeMacros":
            return .string(MacroExpander.expand(first.stringValue ?? "", character: nil, userName: scopedUserName(in: store), persona: scopedPersona(in: store)))
        default:
            throw HelperBridgeError.unavailable(String(localized: "预设页面没有聊天、消息或输入框能力，当前不能调用：\(method)"))
        }
    }

    /// Live globals belong to a document, never to persisted imported data.
    /// Both chat and independent preset runtimes use their captured session ID.
    private func callRuntimeEvent(_ method: String, arguments: [JSONValue], store: AppStore) async throws -> JSONValue? {
        let first = arguments.first ?? .null
        let hub = HelperRuntimeEventHub.shared
        switch method {
        case "eventDispatch":
            guard let event = first["event"]?.stringValue?.nonEmpty,
                  !event.hasPrefix("__tp-global-"), event != Self.promptInjectionCollection,
                  let documentID = first["documentID"]?.stringValue,
                  let values = first["arguments"]?.arrayValue else {
                throw HelperBridgeError.unavailable(String(localized: "事件需要名称、当前文档和参数数组。"))
            }
            return .array(try await hub.emit(store: store, conversationID: context.conversationID,
                                            event: event, arguments: values, excluding: documentID))
        case "globalPublish":
            try await hub.publishGlobal(store: store, conversationID: context.conversationID, descriptor: first)
            return .null
        case "globalLookup":
            guard let name = first.stringValue?.nonEmpty else { throw HelperBridgeError.unavailable(String(localized: "共享全局名称不能为空。")) }
            return hub.globalDescriptor(store: store, conversationID: context.conversationID, name: name)
        case "globalInvoke":
            return try await hub.invokeGlobal(store: store, conversationID: context.conversationID, payload: first)
        case "globalUnpublish":
            try await hub.removeGlobal(store: store, conversationID: context.conversationID, payload: first)
            return .null
        case "saveHostExtensionSettings":
            guard let rows = first.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "扩展设置更新必须为数组。")) }
            var settings = helperExtensionSettings(store: store).objectValue ?? [:]
            var changedKeys: Set<String> = []
            for row in rows {
                guard let key = row["key"]?.stringValue?.nonEmpty, key != "variables", changedKeys.insert(key).inserted,
                      let value = row["value"],
                      row["remove"] == nil || row["remove"]?.boolValue != nil,
                      row["baselineExists"] == nil || row["baselineExists"]?.boolValue == (settings[key] != nil),
                      (settings[key] ?? .null) == (row["baseline"] ?? .null) else {
                    throw HelperBridgeError.unavailable(String(localized: "扩展设置已变化或当前字段不支持保存，请重新读取。"))
                }
                settings[key] = row["remove"]?.boolValue == true ? nil : value
            }
            guard !rows.isEmpty else { return snapshot() }
            let affectedKeys = ["host:extensionSettings"] + changedKeys.map { "extension:\($0)" }
            let previous = Dictionary(uniqueKeysWithValues: affectedKeys.map { ($0, store.state.helperVariables[$0]) })
            store.state.helperVariables["host:extensionSettings"] = settings
            for row in rows {
                if let key = row["key"]?.stringValue {
                    store.state.helperVariables["extension:\(key)"] = row["remove"]?.boolValue == true ? nil : row["value"]?.objectValue
                }
            }
            do { try store.persistContentEdits() }
            catch {
                for key in affectedKeys { store.state.helperVariables[key] = previous[key] ?? nil }
                let message = String(localized: "保存扩展设置失败：\(error.localizedDescription)")
                store.statusMessage = message
                throw HelperBridgeError.unavailable(message)
            }
            return snapshot()
        case "setLorebookSettings":
            guard let patch = first.objectValue else { throw HelperBridgeError.unavailable(String(localized: "世界书设置必须为对象。")) }
            guard !patch.isEmpty else { return snapshot() }
            var raw = store.state.importedSettings?.raw.objectValue ?? [:]
            var selected = store.state.selectedWorldBookIDs
            let booleans: Set<String> = ["include_names", "recursive", "case_sensitive", "match_whole_words", "use_group_scoring", "overflow_alert"]
            let numbers: Set<String> = ["scan_depth", "context_percentage", "budget_cap", "min_activations", "max_depth", "max_recursion_steps"]
            for (field, value) in patch {
                if field == "selected_global_lorebooks" {
                    guard let values = value.arrayValue, values.allSatisfy({ $0.stringValue != nil }) else {
                        throw HelperBridgeError.unavailable(String(localized: "全局世界书必须为名称数组。"))
                    }
                    let names = Set(values.compactMap(\.stringValue))
                    let books = store.state.worldBooks.filter { names.contains($0.name) }
                    guard names.isSubset(of: Set(books.map(\.name))) else { throw HelperBridgeError.unavailable(String(localized: "要选择的全局世界书不存在。")) }
                    selected = Set(books.map(\.id))
                    continue
                }
                guard let rawField = Self.lorebookSettingFields[field] else { throw HelperBridgeError.unavailable(String(localized: "尚未支持的世界书设置：\(field)")) }
                if booleans.contains(field) {
                    guard value.boolValue != nil else { throw HelperBridgeError.unavailable(String(localized: "\(field) 必须为布尔值。")) }
                    raw[rawField] = value
                } else if numbers.contains(field) {
                    guard let number = value.intValue, number >= 0, field != "context_percentage" || number <= 100 else {
                        throw HelperBridgeError.unavailable(String(localized: "\(field) 必须为非负整数，百分比必须在 0...100 之间。"))
                    }
                    raw[rawField] = value
                } else if field == "insertion_strategy", let name = value.stringValue,
                          let strategy = ["evenly": 0, "character_first": 1, "global_first": 2][name] {
                    raw[rawField] = .number(Double(strategy))
                } else { throw HelperBridgeError.unavailable(String(localized: "世界书插入策略无效。")) }
            }
            // Persist upstream configuration faithfully. Only the native
            // generator's implemented algorithms consume their mapped fields.
            let previousSettings = store.state.importedSettings
            let previousSelection = store.state.selectedWorldBookIDs
            guard (previousSettings?.raw ?? .object([:])) != .object(raw) || previousSelection != selected else { return snapshot() }
            store.state.importedSettings = SillyTavernSettings(raw: .object(raw))
            store.state.selectedWorldBookIDs = selected
            do { try store.persistContentEdits() }
            catch {
                store.state.importedSettings = previousSettings
                store.state.selectedWorldBookIDs = previousSelection
                let message = String(localized: "保存脚本修改失败：\(error.localizedDescription)")
                store.statusMessage = message
                throw HelperBridgeError.unavailable(message)
            }
            return snapshot()
        default: return nil
        }
    }

    static let promptInjectionCollection = "__tp-collect-prompt-injections"

    /// Variable writes are acknowledged only after the atomic archive write.
    /// No suspension occurs in this transaction, so rollback owns only the
    /// affected conversation or scope and cannot overwrite another request.
    private func saveHelperConversation(store: AppStore, conversationID: UUID,
                                        generationVariables: HelperGenerationVariables? = nil, changesGenerationVariables: Bool = false,
                                        change: (inout Conversation) -> Void) throws {
        guard let index = store.state.conversations.firstIndex(where: { $0.id == conversationID }) else {
            throw HelperBridgeError.unavailable(String(localized: "原聊天已不存在。"))
        }
        let previous = store.state.conversations[index]
        let previousJournal = store.pendingGenerationVariables(conversationID: conversationID)
        store.mutateConversation(id: conversationID, change)
        if changesGenerationVariables {
            if let generationVariables { store.setPendingGenerationVariables(generationVariables) }
            else { store.clearPendingGenerationVariables(conversationID: conversationID) }
        }
        do { try store.persistContentEdits() }
        catch {
            store.state.conversations[index] = previous
            if changesGenerationVariables {
                if let previousJournal { store.setPendingGenerationVariables(previousJournal) }
                else { store.clearPendingGenerationVariables(conversationID: conversationID) }
            }
            let message = String(localized: "保存脚本修改失败：\(error.localizedDescription)")
            store.statusMessage = message
            throw HelperBridgeError.unavailable(message)
        }
        if let log = runtimeLog(in: store) {
            let name = context.scriptID ?? "Tavern Helper"
            log.recordConversationChanges(.script, name: name, from: previous, to: store.state.conversations[index])
            if changesGenerationVariables, previousJournal?.data != generationVariables?.data {
                log.record(.script, name: name, content: JSONValue.object([
                    "message_id": generationVariables.map { .string($0.messageID.uuidString) } ?? .null,
                    "variant_id": generationVariables.map { .string($0.variantID.uuidString) } ?? .null,
                    "variables": .object(["before": previousJournal.map { .object($0.data) } ?? .null,
                                          "after": generationVariables.map { .object($0.data) } ?? .null])
                ]).prettyPrintedString())
            }
        }
    }

    private func saveHelperVariables(_ values: [String: JSONValue], key: String, store: AppStore) throws {
        let previous = store.state.helperVariables[key]
        store.state.helperVariables[key] = values
        do { try store.persistContentEdits() }
        catch {
            store.state.helperVariables[key] = previous
            let message = String(localized: "保存脚本变量失败：\(error.localizedDescription)")
            store.statusMessage = message
            throw HelperBridgeError.unavailable(message)
        }
        if previous != values, let log = runtimeLog(in: store) {
            log.record(.script, name: context.scriptID ?? "Tavern Helper", content: JSONValue.object([
                "scope": .string(key), "before": previous.map(JSONValue.object) ?? .null, "after": .object(values)
            ]).prettyPrintedString())
        }
    }

    /// Local overrides, including an explicitly emptied table, win over imported data.
    private func importedHelperVariables(from source: JSONValue?, legacyCharacter: Bool = false) -> JSONValue? {
        HelperImportedVariables.read(from: source, legacyCharacter: legacyCharacter).map(JSONValue.object)
    }

    private func sharedVariableScopes(store: AppStore) -> [String: JSONValue] {
        var scopes = store.state.helperVariables.filter { $0.key == "global" || $0.key.hasPrefix("extension:") }.mapValues(JSONValue.object)
        if scopes["global"] == nil {
            let imported = store.state.importedSettings?.raw.value(at: ["extension_settings", "variables", "global"])
            scopes["global"] = .object(imported?.objectValue ?? [:])
        }
        return scopes
    }

    private func helperExtensionSettings(store: AppStore) -> JSONValue {
        var values = store.state.helperVariables["host:extensionSettings"] ?? [:]
        for (key, value) in store.state.helperVariables where key.hasPrefix("extension:") {
            values[String(key.dropFirst("extension:".count))] = .object(value)
        }
        return .object(values)
    }

    private static let lorebookSettingFields = [
        "scan_depth": "world_info_depth", "context_percentage": "world_info_budget", "budget_cap": "world_info_budget_cap",
        "min_activations": "world_info_min_activations", "max_depth": "world_info_min_activations_depth_max",
        "max_recursion_steps": "world_info_max_recursion_steps", "insertion_strategy": "world_info_character_strategy",
        "include_names": "world_info_include_names", "recursive": "world_info_recursive", "case_sensitive": "world_info_case_sensitive",
        "match_whole_words": "world_info_match_whole_words", "use_group_scoring": "world_info_use_group_scoring", "overflow_alert": "world_info_overflow_alert"
    ]

    private func helperLorebookSettings(store: AppStore) -> JSONValue {
        let raw = store.state.importedSettings?.raw ?? .object([:])
        var result = Self.lorebookSettingFields.compactMapValues { raw[$0] }
        let globalBooks = context.presetID == nil ? store.globalWorldBooks(for: context.conversationID) : []
        result["selected_global_lorebooks"] = .array(globalBooks.map { .string($0.name) })
        result["scan_depth"] = raw["world_info_depth"] ?? .number(2)
        result["case_sensitive"] = raw["world_info_case_sensitive"] ?? .bool(false)
        result["match_whole_words"] = raw["world_info_match_whole_words"] ?? .bool(false)
        if let strategy = raw["world_info_character_strategy"]?.intValue {
            result["insertion_strategy"] = [0: "evenly", 1: "character_first", 2: "global_first"][strategy].map(JSONValue.string)
        }
        return .object(result)
    }

    private func reportFloatingWindows(_ value: JSONValue, store: AppStore, scripts: [TavernScript]) throws -> JSONValue {
        guard let rows = value["scriptIDs"]?.arrayValue, rows.allSatisfy({ $0.stringValue != nil }),
              value["windowScriptIDs"] == nil || value["windowScriptIDs"]?.arrayValue?.allSatisfy({ $0.stringValue != nil }) == true,
              let reporterID = value["reporterID"]?.stringValue?.nonEmpty else {
            throw HelperBridgeError.unavailable(String(localized: "浮窗报告需要 scriptIDs 数组与当前文档 reporterID。"))
        }
        HelperScriptControls.shared(store: store).reportFloatingScripts(Set(rows.compactMap(\.stringValue)),
            runtimeID: context.conversationID, allowedScriptIDs: Set(scripts.map(\.id)), reporterID: reporterID,
            windowScriptIDs: Set(value["windowScriptIDs"]?.arrayValue?.compactMap(\.stringValue) ?? []))
        return .null
    }

    private func messageIndex(_ value: JSONValue, chat: Conversation) throws -> Int {
        let requested = value.intValue ?? (value.stringValue == "latest" ? -1 : Int(value.stringValue ?? ""))
        guard let requested else { throw HelperBridgeError.unavailable(String(localized: "无效的消息序号。")) }
        let index = requested < 0 ? chat.messages.count + requested : requested
        guard chat.messages.indices.contains(index) else { throw HelperBridgeError.unavailable(String(localized: "消息序号越界。")) }
        return index
    }

    private func worldbook(_ name: String, store: AppStore, chat: Conversation) throws -> [(WorldBookEntry, Bool, WorldBookActivationMode)] {
        try worldbookSource(name, store: store, chat: chat).entries
    }

    private func worldbookSource(_ name: String, store: AppStore, chat: Conversation) throws -> (raw: JSONValue, entries: [(WorldBookEntry, Bool, WorldBookActivationMode)]) {
        func source(_ character: ImportedCharacter) -> (raw: JSONValue, entries: [(WorldBookEntry, Bool, WorldBookActivationMode)]) {
            (character.data["character_book"] ?? character.raw["character_book"] ?? .object([:]),
             character.worldBookEntries.map { ($0, character.worldBookEntryOverrides[$0.id] ?? $0.enabled, character.worldBookEntryModeOverrides[$0.id] ?? $0.activationMode) })
        }
        let current = store.state.characters.first { $0.id == chat.characterID }
        let character = current.flatMap { $0.worldBookName == name && $0.hasHelperWorldbook ? $0 : nil }
        if let character { return source(character) }
        if let book = store.state.worldBooks.first(where: { $0.name == name }) {
            return (book.raw, book.entries.map { ($0, $0.enabled, $0.activationMode) })
        }
        if let character = store.state.characters.first(where: { $0.hasHelperWorldbook && $0.worldBookName == name }) {
            return source(character)
        }
        throw HelperBridgeError.unavailable(String(localized: "找不到世界书：\(name)"))
    }
}

/// One derived snapshot per live conversation or preset runtime, shared by its
/// script frames. Archive/settings mutations rebuild the base once; the operation
/// session only projects received text at a bounded cadence. View height/layout
/// changes never re-encode the chat. Weak entries do not retain closed conversations.
@MainActor final class HelperSnapshotSession {
    /// Stream deliveries contain one absolute message, based on the last full
    /// snapshot. They may be coalesced without depending on intervening tokens.
    enum Delivery {
        case full(String)
        case stream(String)

        var json: String {
            switch self { case .full(let json), .stream(let json): json }
        }
        var isStream: Bool { if case .stream = self { return true }; return false }
    }
    private struct Key: Hashable { let storeID: ObjectIdentifier; let conversationID: UUID; let presetID: UUID? }
    private final class WeakEntry {
        weak var value: HelperSnapshotSession?
        init(_ value: HelperSnapshotSession) { self.value = value }
    }
    private static var sessions: [Key: WeakEntry] = [:]

    static func shared(store: AppStore, conversationID: UUID, presetID: UUID? = nil) -> HelperSnapshotSession {
        let key = Key(storeID: ObjectIdentifier(store), conversationID: conversationID, presetID: presetID)
        if let session = sessions[key]?.value { return session }
        sessions = sessions.filter { $0.value.value != nil }
        let session = HelperSnapshotSession(store: store, conversationID: conversationID, presetID: presetID)
        sessions[key] = WeakEntry(session)
        return session
    }

    /// Lifecycle events refresh live documents synchronously after the archive
    /// transaction, independently of a covered or inactive SwiftUI host.
    static func refreshExisting(store: AppStore, conversationID: UUID) {
        let key = Key(storeID: ObjectIdentifier(store), conversationID: conversationID, presetID: nil)
        guard let session = sessions[key]?.value else { return }
        session.invalidation.invalidate()
        if !session.listeners.isEmpty { session.refresh() }
    }

    private let bridge: TavernHelperBridge
    private let invalidation = HelperSnapshotInvalidation()
    private var generation = 0
    private let snapshotID = UUID().uuidString
    private var revision = 0
    private var baseRevision = 0
    private var basePayload: JSONValue = .object([:])
    private var payload: JSONValue = .object([:])
    private var projectedOperationID: UUID?
    private var projectedReceived: APIStreamUpdate?
    private weak var streamSession: GenerationStreamSession?
    private var streamSubscription: UUID?
    private var streamUpdateTask: Task<Void, Never>?
    private var listeners: [UUID: (Delivery) -> Void] = [:]
    private(set) var value: JSONValue = .object([:])
    private var serializedRevision = -1
    private var serializedJSON = "{}"

    /// Explicit reads and new documents still receive the complete current
    /// snapshot. Token deliveries do not encode all historical/static fields.
    var json: String {
        if serializedRevision != revision {
            serializedJSON = value.helperCompactJSON
            serializedRevision = revision
        }
        return serializedJSON
    }

    private init(store: AppStore, conversationID: UUID, presetID: UUID?) {
        bridge = TavernHelperBridge(store: store, context: .init(conversationID: conversationID, presetID: presetID))
    }

    func subscribe(_ listener: @escaping (Delivery) -> Void) -> UUID {
        let wasIdle = listeners.isEmpty
        let token = UUID()
        listeners[token] = listener
        if wasIdle { refresh(force: true) }
        return token
    }

    func unsubscribe(_ token: UUID) {
        guard listeners.removeValue(forKey: token) != nil, listeners.isEmpty else { return }
        // A cached native host may outlive its document. Its session must not
        // keep reading history or consuming stream batches without a browser.
        generation &+= 1
        bindStream(nil)
        projectedReceived = nil
        bridge.releaseStreamText()
        invalidation.invalidate()
    }

    func refresh(force: Bool = false) {
        if force { invalidation.invalidate() }
        // Several message/overlay hosts share this session. Re-mounting them
        // must not rebuild all messages, script trees and preset projections
        // when their observed inputs have not changed. Still project the latest
        // received stream buffer for synchronous reads between 80ms deliveries.
        guard invalidation.consume() else { publish(); return }
        generation += 1
        let observedGeneration = generation
        let invalidation = invalidation
        let (next, liveSession) = withObservationTracking {
            (bridge.buildSnapshot(), bridge.liveGeneration?.streamSession)
        } onChange: { [weak self] in
            // Observation fires before the scheduled main-actor refresh. Mark
            // dirty synchronously so an explicit read immediately after a write
            // cannot reuse the previous metadata/variable/preset snapshot.
            invalidation.invalidate()
            Task { @MainActor [weak self] in
                guard let self, self.generation == observedGeneration, !self.listeners.isEmpty else { return }
                self.refresh()
            }
        }
        bindStream(listeners.isEmpty ? nil : liveSession)
        basePayload = next
        publish(baseChanged: true)
    }

    private func bindStream(_ session: GenerationStreamSession?) {
        guard streamSession !== session else { return }
        streamUpdateTask?.cancel()
        streamUpdateTask = nil
        if let streamSubscription { streamSession?.removeObserver(streamSubscription) }
        streamSession = session
        streamSubscription = session?.observe { [weak self] _ in self?.queueStreamingUpdate() }
    }

    private func queueStreamingUpdate() {
        guard !listeners.isEmpty, streamUpdateTask == nil, let sessionID = streamSession?.id else { return }
        streamUpdateTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) }
            catch { return }
            guard !Task.isCancelled, let self, !self.listeners.isEmpty, self.streamSession?.id == sessionID else { return }
            self.streamUpdateTask = nil
            // A variable/archive write may have invalidated the base since
            // the stream callback. Never label that update as a text-only delta.
            self.refresh()
        }
    }

    private func publish(baseChanged: Bool = false) {
        let operation = bridge.liveGeneration
        let received = operation?.receivedText.snapshot()
        guard baseChanged || revision == 0 || projectedOperationID != operation?.id || projectedReceived != received else { return }
        projectedOperationID = operation?.id
        projectedReceived = received
        let next: JSONValue
        if !baseChanged, let operation, let received,
           let updated = bridge.updatingSwipeText(in: payload, operation: operation, received: received) {
            next = updated
        } else {
            next = bridge.applyingLiveGeneration(to: basePayload, received: received)
        }
        if baseChanged || revision == 0 {
            guard next != payload || revision == 0 else { return }
        } else {
            // Only raw stream revisions can change between base invalidations.
            // Avoid recursively comparing an unchanged historical transcript.
            guard next["streamGeneration"] != payload["streamGeneration"] else { return }
        }
        let previous = payload
        payload = next
        revision += 1
        let patch = baseChanged ? nil : streamPatch(from: previous, to: next)
        if patch == nil { baseRevision = revision }
        var fields = next.objectValue ?? [:]
        fields["runtimeSnapshotID"] = .string(snapshotID)
        fields["runtimeRevision"] = .number(Double(revision))
        fields["runtimeBaseRevision"] = .number(Double(baseRevision))
        value = .object(fields)
        // Explicit native reads need the full value, but no serialized delivery
        // is needed until a live subscriber or json reader actually asks for it.
        guard !listeners.isEmpty else { return }
        let delivery: Delivery
        if var streamPatch = patch {
            streamPatch["runtimeSnapshotID"] = .string(snapshotID)
            streamPatch["runtimeRevision"] = .number(Double(revision))
            streamPatch["runtimeBaseRevision"] = .number(Double(baseRevision))
            delivery = .stream(JSONValue.object(streamPatch).helperCompactJSON)
        } else { delivery = .full(json) }
        for listener in Array(listeners.values) { listener(delivery) }
    }

    private func streamPatch(from previous: JSONValue, to next: JSONValue) -> [String: JSONValue]? {
        guard let stream = next["streamGeneration"],
              stream["id"] == previous["streamGeneration"]?["id"],
              let index = stream["message_id"]?.intValue,
              let messages = next["messages"]?.arrayValue,
              let oldMessages = previous["messages"]?.arrayValue,
              messages.count == oldMessages.count, messages.indices.contains(index),
              messages[index]["uuid"] == oldMessages[index]["uuid"],
              messages[index]["variant_uuid"] == oldMessages[index]["variant_uuid"] else { return nil }
        var patch: [String: JSONValue] = [
            "chatID": next["chatID"] ?? .null,
            "messageIndex": .number(Double(index)), "messageCount": .number(Double(messages.count)),
            "message": messages[index], "streamGeneration": stream,
            "messageScope": next["scopes"]?["message:\(index)"] ?? .object([:]),
            "lastMessageID": next["regexMacros"]?["lastmessageid"] ?? .string(String(messages.count - 1))
        ]
        let row = messages[index]
        if let page = row["swipe_id"]?.intValue, page > 0, row["swipe_id"] == oldMessages[index]["swipe_id"] {
            patch["activeSwipeOnly"] = .bool(true)
            patch["message"] = .object([
                "uuid": row["uuid"] ?? .null, "variant_uuid": row["variant_uuid"] ?? .null,
                "swipe_id": .number(Double(page)), "message": row["message"] ?? .string(""),
                "extra": row["extra"] ?? .object([:])
            ])
        }
        return patch
    }
}

/// Observation's invalidation callback is Sendable and may run outside the
/// owner's executor. Its only cross-executor operation is this tiny dirty bit;
/// all model reads, snapshot construction and publication stay on MainActor.
nonisolated private final class HelperSnapshotInvalidation: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = true

    func invalidate() { lock.withLock { dirty = true } }

    func consume() -> Bool {
        lock.withLock {
            let result = dirty
            dirty = false
            return result
        }
    }
}

/// Custom iframe events are broadcast only to live runtimes of the same store
/// and conversation. Callers may await listener completion, as in Tavern Helper.
@MainActor final class HelperRuntimeEventHub {
    static let shared = HelperRuntimeEventHub()
    private struct Entry {
        weak var store: AppStore?
        let conversationID: UUID
        let documentID: String
        let sequence: Int
        let deliver: (String, [JSONValue]) async throws -> [JSONValue]?
    }
    private struct GlobalKey: Hashable { let storeID: ObjectIdentifier; let conversationID: UUID; let name: String }
    private struct GlobalEntry { let owner: UUID; let descriptor: JSONValue }
    private var entries: [UUID: Entry] = [:]
    private var nextSequence = 0
    private var globals: [GlobalKey: GlobalEntry] = [:]

    func register(store: AppStore, conversationID: UUID, documentID: String, deliver: @escaping (String, [JSONValue]) async throws -> [JSONValue]?) -> UUID {
        let token = UUID()
        nextSequence &+= 1
        entries[token] = Entry(store: store, conversationID: conversationID, documentID: documentID, sequence: nextSequence, deliver: deliver)
        return token
    }
    func unregister(_ token: UUID) {
        guard let previous = entries.removeValue(forKey: token) else { return }
        let removed = globals.filter { $0.value.owner == token }
        for key in removed.keys { globals[key] = nil }
        guard let store = previous.store, !removed.isEmpty else { return }
        Task { @MainActor [weak self, weak store] in
            guard let self, let store else { return }
            for key in removed.keys {
                // A newly loaded document may already have republished this
                // name; the receiving side checks the previous owner identity.
                _ = try? await self.emit(store: store, conversationID: previous.conversationID,
                                        event: "__tp-global-removed", arguments: [.string(key.name), .string(previous.documentID), removed[key]?.descriptor["publicationID"] ?? .null])
            }
        }
    }

    func hasReceivers(store: AppStore, conversationID: UUID) -> Bool {
        entries.values.contains { $0.store === store && $0.conversationID == conversationID }
    }

    func collectPromptInjections(store: AppStore, conversationID: UUID,
                                 additional: [ScriptPromptInjection] = [], log: ChatGenerationLog? = nil) async throws -> [ScriptPromptInjection] {
        guard store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else { return [] }
        let receivers = entries.filter { $0.value.store === store && $0.value.conversationID == conversationID }
            .sorted { $0.value.sequence < $1.value.sequence }
        var positions: [String: Int] = [:]
        var injections: [ScriptPromptInjection] = []
        for (token, receiver) in receivers {
            try Task.checkCancellation()
            let capture = store.chatGenerationLogs.startRuntime(log: log, conversationID: conversationID, documentID: receiver.documentID)
            defer { store.chatGenerationLogs.endRuntime(capture, conversationID: conversationID, documentID: receiver.documentID) }
            guard entries[token] != nil,
                  let values = try await receiver.deliver(TavernHelperBridge.promptInjectionCollection, []),
                  entries[token] != nil else { continue }
            if !values.isEmpty {
                log?.record(.script, name: receiver.documentID, content: JSONValue.array(values).prettyPrintedString())
            }
            for injection in try ScriptPromptInjection.read(.array(values), hasIDs: true) {
                if let index = positions[injection.id] {
                    injections[index] = injection
                } else {
                    positions[injection.id] = injections.count
                    injections.append(injection)
                }
            }
            try ScriptPromptInjection.checkLimits(injections)
        }
        try Task.checkCancellation()
        injections.append(contentsOf: additional)
        try ScriptPromptInjection.checkLimits(injections)
        return injections
    }

    @discardableResult
    func emit(store: AppStore, conversationID: UUID, event: String, arguments: [JSONValue],
              excluding documentID: String? = nil, log: ChatGenerationLog? = nil) async throws -> [JSONValue] {
        let receivers = entries.values.filter { $0.store === store && $0.conversationID == conversationID && $0.documentID != documentID }
            .sorted { $0.sequence < $1.sequence }
        var values = arguments
        for receiver in receivers {
            let token = store.chatGenerationLogs.startRuntime(log: log, conversationID: conversationID, documentID: receiver.documentID)
            defer { store.chatGenerationLogs.endRuntime(token, conversationID: conversationID, documentID: receiver.documentID) }
            do {
                if let updated = try await receiver.deliver(event, values) {
                    if let log, log.isRecording, updated != values {
                        log.record(.script, name: "\(event) · \(receiver.documentID)", content: JSONValue.object([
                            "before": .array(values), "after": .array(updated)
                        ]).prettyPrintedString())
                    }
                    values = updated
                }
            } catch {
                log?.record(.script, name: "\(event) · \(receiver.documentID)", content: ScriptErrorSummary.message(error))
                throw error
            }
        }
        return values
    }

    /// An explicit native action waits for its actual source document, then is
    /// delivered once. A replacement document cannot inherit an uncertain run.
    func performScriptButton(store: AppStore, conversationID: UUID, scriptID: String, name: String,
                             requestID: UUID, presetID: UUID? = nil) async throws -> ScriptActionExecutionResult {
        try Task.checkCancellation()
        let initialScript = try buttonScript(store: store, conversationID: conversationID, scriptID: scriptID,
                                             name: name, presetID: presetID)
        let recoveryRevision = store.recoveryRevision
        let statusRequest: JSONValue = .object(["scriptID": .string(scriptID), "name": .string(name)])
        let clock = ContinuousClock()
        var lastCheckpoint = clock.now
        var elapsed: Duration = .zero
        var wasAwaitingAccess = HelperExternalResourceConsent.shared.hasPendingAccessRequest(store: store)
        var target: (token: UUID, receiver: Entry)?
        // A native button may be the first request to mount its source. Poll
        // only this read-only ownership receipt; never retry an author action.
        while target == nil {
            try Task.checkCancellation()
            let current = try buttonScript(store: store, conversationID: conversationID, scriptID: scriptID,
                                           name: name, presetID: presetID)
            guard store.recoveryRevision == recoveryRevision, current.content == initialScript.content else {
                throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
            }
            let candidates = entries.filter { $0.value.store === store && $0.value.conversationID == conversationID }
                .sorted { $0.value.sequence < $1.value.sequence }
            for (token, receiver) in candidates {
                try Task.checkCancellation()
                guard entries[token]?.documentID == receiver.documentID else { continue }
                let status: JSONValue?
                do { status = try await receiver.deliver("__tp-script-button-status", [statusRequest])?.first }
                catch is CancellationError { throw CancellationError() }
                catch { continue } // A document can still be replacing about:blank.
                guard entries[token]?.documentID == receiver.documentID,
                      status?["documentID"]?.stringValue == receiver.documentID,
                      status?["ownsScript"]?.boolValue == true else { continue }
                target = (token, receiver)
                break
            }
            if target != nil { break }
            let checkpoint = clock.now
            let awaitingAccess = HelperExternalResourceConsent.shared.hasPendingAccessRequest(store: store)
            // The existing resource confirmation belongs to the user. Keep
            // validating cancellation/source identity while they decide, but
            // do not destroy the explicit runtime when its load budget expires.
            if !wasAwaitingAccess && !awaitingAccess {
                elapsed += lastCheckpoint.duration(to: checkpoint)
            }
            lastCheckpoint = checkpoint
            wasAwaitingAccess = awaitingAccess
            guard elapsed < .seconds(15) else { return ScriptActionExecutionResult(requestID: requestID) }
            try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        let current = try buttonScript(store: store, conversationID: conversationID, scriptID: scriptID,
                                       name: name, presetID: presetID)
        guard store.recoveryRevision == recoveryRevision, current.content == initialScript.content,
              let target, entries[target.token]?.documentID == target.receiver.documentID else {
            throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
        }
        let token = target.token, receiver = target.receiver
        let request: JSONValue = .object(["requestID": .string(requestID.uuidString), "scriptID": .string(scriptID), "name": .string(name)])
        var result = ScriptActionExecutionResult(requestID: requestID)
        // Exactly one live source owns this action. A failed/closed receipt is
        // reported, never replayed into its replacement or another document.
        do {
            guard let reply = try await receiver.deliver("__tp-script-button-action", [request])?.first else {
                throw HelperBridgeError.unavailable(String(localized: "脚本按钮回执无效，请重新打开运行界面。"))
            }
            try Task.checkCancellation()
            guard entries[token]?.documentID == receiver.documentID else {
                result.failures.append(String(localized: "脚本按钮回执无效，请重新打开运行界面。"))
                return result
            }
            result = try ScriptActionExecutionResult(receipt: reply, requestID: requestID, documentID: receiver.documentID)
        } catch is CancellationError { throw CancellationError() }
        catch { result.failures.append(error.localizedDescription) }
        return result
    }

    private func buttonScript(store: AppStore, conversationID: UUID, scriptID: String, name: String,
                              presetID: UUID?) throws -> TavernScript {
        guard !store.isRecovering, store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else {
            throw HelperBridgeError.unavailable(String(localized: "脚本功能已关闭、数据恢复中，或原会话已不存在。"))
        }
        let scripts: [TavernScript]
        if let presetID {
            guard conversationID == presetID, store.state.presets.contains(where: { $0.id == presetID }) else {
                throw HelperBridgeError.unavailable(String(localized: "原预设已切换或删除，脚本环境已失效。"))
            }
            scripts = store.activePresetScripts(presetID: presetID)
        } else {
            guard let chat = store.state.conversations.first(where: { $0.id == conversationID }) else {
                throw HelperBridgeError.unavailable(String(localized: "原会话已不存在。"))
            }
            let preset: ImportedPreset?
            if let operation = store.generationSource(for: chat.id) { preset = operation.preset }
            else { preset = store.preset(for: chat.id) }
            scripts = RuntimeScriptProjectionCache().all(
                globalTrees: store.state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
                preset: preset,
                character: store.state.characters.first(where: { $0.id == chat.characterID }),
                plugins: store.pluginManager.plugins, overrides: store.state.scriptEnabledOverrides,
                hidden: store.state.hiddenScriptIDs).all
        }
        guard let script = scripts.first(where: { $0.id == scriptID && $0.isRunnable }), !name.isEmpty else {
            throw HelperBridgeError.unavailable(String(localized: "脚本已移除或不属于当前运行环境。"))
        }
        return script
    }

    func publishGlobal(store: AppStore, conversationID: UUID, descriptor: JSONValue) async throws {
        guard let name = descriptor["name"]?.stringValue?.nonEmpty,
              let documentID = descriptor["documentID"]?.stringValue?.nonEmpty,
              descriptor["publicationID"]?.stringValue?.nonEmpty != nil,
              descriptor["methods"]?.arrayValue != nil,
              let owner = entries.first(where: { $0.value.store === store && $0.value.conversationID == conversationID && $0.value.documentID == documentID })?.key else {
            throw HelperBridgeError.unavailable(String(localized: "共享全局的文档已关闭或导出描述无效。"))
        }
        let key = GlobalKey(storeID: ObjectIdentifier(store), conversationID: conversationID, name: name)
        globals[key] = GlobalEntry(owner: owner, descriptor: descriptor)
        try await emit(store: store, conversationID: conversationID, event: "__tp-global-published", arguments: [descriptor], excluding: documentID)
    }

    func globalDescriptor(store: AppStore, conversationID: UUID, name: String) -> JSONValue {
        let key = GlobalKey(storeID: ObjectIdentifier(store), conversationID: conversationID, name: name)
        guard let exported = globals[key], entries[exported.owner]?.store === store else { return .null }
        return exported.descriptor
    }

    func invokeGlobal(store: AppStore, conversationID: UUID, payload: JSONValue) async throws -> JSONValue {
        guard let name = payload["name"]?.stringValue?.nonEmpty,
              let path = payload["path"]?.arrayValue, path.allSatisfy({ $0.stringValue != nil }),
              payload["arguments"]?.arrayValue != nil else {
            throw HelperBridgeError.unavailable(String(localized: "共享方法需要名称、路径和参数数组。"))
        }
        let key = GlobalKey(storeID: ObjectIdentifier(store), conversationID: conversationID, name: name)
        guard let exported = globals[key], let owner = entries[exported.owner], owner.store === store,
              payload["documentID"] == exported.descriptor["documentID"],
              payload["publicationID"] == exported.descriptor["publicationID"],
              exported.descriptor["methods"]?.arrayValue?.contains(.array(path)) == true else {
            throw HelperBridgeError.unavailable(String(localized: "共享方法的原运行环境已关闭，或方法未导出。"))
        }
        guard let result = try await owner.deliver("__tp-global-invoke", [payload])?.first,
              entries[exported.owner] != nil,
              globals[key]?.descriptor["publicationID"] == exported.descriptor["publicationID"] else {
            throw HelperBridgeError.unavailable(String(localized: "共享方法执行期间原文档已关闭。"))
        }
        return result
    }

    func removeGlobal(store: AppStore, conversationID: UUID, payload: JSONValue) async throws {
        guard let name = payload["name"]?.stringValue, let documentID = payload["documentID"]?.stringValue else { return }
        let key = GlobalKey(storeID: ObjectIdentifier(store), conversationID: conversationID, name: name)
        guard let exported = globals[key], exported.descriptor["documentID"]?.stringValue == documentID,
              payload["publicationID"] == exported.descriptor["publicationID"] else { return }
        globals[key] = nil
        try await emit(store: store, conversationID: conversationID, event: "__tp-global-removed", arguments: [.string(name), .string(documentID), exported.descriptor["publicationID"] ?? .null], excluding: documentID)
    }
}

/// Runtime button changes belong to the running script, separate from imported
/// script JSON. SwiftUI observes this small model rather than polling WebKit.
@MainActor @Observable final class HelperScriptControls {
    private static var stores: [ObjectIdentifier: HelperScriptControls] = [:]
    private weak var store: AppStore?
    private struct ButtonReport: Equatable {
        let documentID: String?
        let buttons: [JSONValue]
        let composerActions: Set<String>
    }
    private var overrides: [UUID: [String: ButtonReport]] = [:]
    private struct FloatingScriptReport: Equatable {
        var current: Set<String>
        var discovered: Set<String>
        var windows: Set<String>
    }
    private var floatingReports: [UUID: [String: FloatingScriptReport]] = [:]

    static func shared(store: AppStore) -> HelperScriptControls {
        stores = stores.filter { $0.value.store != nil }
        let key = ObjectIdentifier(store)
        if let controls = stores[key] { return controls }
        let controls = HelperScriptControls(store: store)
        stores[key] = controls
        return controls
    }
    private init(store: AppStore) { self.store = store }
    func buttons(for script: TavernScript, conversationID: UUID) -> [JSONValue] {
        overrides[conversationID]?[script.id]?.buttons ?? script.raw["button"]?["buttons"]?.arrayValue ?? []
    }
    func composerButtonNames(for script: TavernScript, conversationID: UUID) -> [String] {
        let report = overrides[conversationID]?[script.id]
        guard report != nil || script.raw["button"]?["enabled"]?.boolValue != false else { return [] }
        var seen: Set<String> = []
        return buttons(for: script, conversationID: conversationID).compactMap { button in
            guard let name = button["name"]?.stringValue, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  button["visible"]?.boolValue == true || report?.composerActions.contains(name) == true,
                  seen.insert(name).inserted else { return nil }
            return name
        }
    }
    func replaceButtons(_ buttons: [JSONValue], scriptID: String, conversationID: UUID,
                        documentID: String? = nil, composerActions: [String] = []) {
        let report = ButtonReport(documentID: documentID, buttons: buttons, composerActions: Set(composerActions))
        guard overrides[conversationID]?[scriptID] != report else { return }
        overrides[conversationID, default: [:]][scriptID] = report
    }
    func removeButtons(conversationID: UUID, documentID: String) {
        guard let reports = overrides[conversationID], reports.values.contains(where: { $0.documentID == documentID }) else { return }
        let retained = reports.filter { $0.value.documentID != documentID }
        overrides[conversationID] = retained.isEmpty ? nil : retained
    }
    func hasButtonOverride(scriptID: String, conversationID: UUID) -> Bool { overrides[conversationID]?[scriptID] != nil }
    func reportFloatingScripts(_ scriptIDs: Set<String>, runtimeID: UUID, allowedScriptIDs: Set<String>, reporterID: String,
                               windowScriptIDs: Set<String> = []) {
        let current = scriptIDs.intersection(allowedScriptIDs)
        let discovered = (floatingReports[runtimeID]?[reporterID]?.discovered ?? [])
            .intersection(allowedScriptIDs).union(current)
        guard !discovered.isEmpty else {
            removeFloatingScripts(runtimeID: runtimeID, reporterID: reporterID)
            return
        }
        let report = FloatingScriptReport(current: current, discovered: discovered, windows: windowScriptIDs.intersection(current))
        guard floatingReports[runtimeID]?[reporterID] != report else { return }
        floatingReports[runtimeID, default: [:]][reporterID] = report
    }
    func knownFloatingScripts(runtimeID: UUID) -> Set<String> {
        (floatingReports[runtimeID]?.values.map(\.discovered) ?? []).reduce(into: Set<String>()) { $0.formUnion($1) }
    }
    func knownWindowScripts(runtimeID: UUID) -> Set<String> {
        (floatingReports[runtimeID]?.values.map(\.windows) ?? []).reduce(into: Set<String>()) { $0.formUnion($1) }
    }
    func removeFloatingScripts(runtimeID: UUID, reporterID: String) {
        guard floatingReports[runtimeID]?[reporterID] != nil else { return }
        floatingReports[runtimeID]?[reporterID] = nil
        if floatingReports[runtimeID]?.isEmpty == true { floatingReports[runtimeID] = nil }
    }
    func removeConversation(_ id: UUID) { overrides[id] = nil; floatingReports[id] = nil }
}

extension JSONValue {
    /// Runtime transport is compact; pretty printing is reserved for editors/export.
    var helperCompactJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension AppStore {
    func appendHelperLog(_ message: String) {
        helperLogs.append(RuntimeLogRecord(message: String(message.prefix(2000))))
        if helperLogs.count > 200 { helperLogs.removeFirst(helperLogs.count - 200) }
    }
}

extension ImportedCharacter {
    /// Directory queries inspect only the collection shape; they must not parse
    /// every entry of every installed card on a message/variable mutation.
    var hasHelperWorldbook: Bool {
        let book = data["character_book"] ?? raw["character_book"]
        let entries = book?["entries"]
        return entries?.arrayValue != nil || entries?.objectValue != nil
    }
}

private struct HelperStreamTextProjection {
    private var buffer: GenerationTextBuffer?
    private var value = ""

    mutating func text(for next: GenerationTextBuffer) -> String {
        guard buffer != next else { return value }
        buffer = next
        value = next.fullText
        return value
    }
}

private struct HelperGenerationRequest {
    let presetName: String?
    let orderedPrompts: [APIChatMessage]?
    let historyLimit: Int?
    let injections: [ScriptPromptInjection]
    let userInput: String?
    let streams: Bool
    let id: String

    init(method: String, value: JSONValue) throws {
        guard let fields = value.objectValue else {
            throw HelperBridgeError.unavailable(String(localized: "生成配置必须为对象。"))
        }
        var allowed: Set<String> = ["preset_name", "user_input", "should_stream", "generation_id"]
        if method == "generateRaw" {
            allowed.insert("ordered_prompts")
        } else {
            allowed.formUnion(["max_chat_history", "injects"])
        }
        let unsupported = Set(fields.keys).subtracting(allowed).sorted()
        guard unsupported.isEmpty else {
            throw HelperBridgeError.unavailable(String(localized: "当前生成桥未支持这些选项：\(unsupported.joined(separator: "、"))"))
        }
        for key in ["preset_name", "user_input", "generation_id"] where fields[key] != nil {
            guard let text = fields[key]?.stringValue, key == "user_input" || !text.isEmpty else {
                throw HelperBridgeError.unavailable(String(localized: "生成配置 \(key) 需要有效文本。"))
            }
        }
        if let stream = fields["should_stream"], stream.boolValue == nil {
            throw HelperBridgeError.unavailable(String(localized: "should_stream 必须为布尔值。"))
        }
        presetName = fields["preset_name"]?.stringValue
        if let limit = fields["max_chat_history"], limit.stringValue != "all" {
            guard let count = limit.intValue, count >= 0 else {
                throw HelperBridgeError.unavailable(String(localized: "max_chat_history 需要非负整数或 all。"))
            }
            historyLimit = count
        } else {
            historyLimit = nil
        }
        if method == "generateRaw" {
            guard let rows = value["ordered_prompts"]?.arrayValue else {
                throw HelperBridgeError.unavailable(String(localized: "generateRaw 需要完整的 ordered_prompts 消息。"))
            }
            orderedPrompts = try rows.map { row in
                guard let fields = row.objectValue, Set(fields.keys).isSubset(of: ["role", "content"]),
                      let role = row["role"]?.stringValue.flatMap(ChatMessage.Role.init(rawValue:)),
                      let text = row["content"]?.stringValue else {
                    throw HelperBridgeError.unavailable(String(localized: "generateRaw 需要完整的 ordered_prompts 消息。"))
                }
                return APIChatMessage(role: role, content: text)
            }
        } else { orderedPrompts = nil }
        injections = try fields["injects"].map { try ScriptPromptInjection.read($0, hasIDs: false) } ?? []
        userInput = value["user_input"]?.stringValue?.nonEmpty
        streams = value["should_stream"]?.boolValue == true
        id = value["generation_id"]?.stringValue ?? UUID().uuidString
    }
}

private extension ScriptPromptInjection {
    static var invalid: HelperBridgeError {
        .unavailable(String(localized: "提示词注入需要有效的位置、深度、角色和正文，且不得超出数量或长度限制。"))
    }

    static func read(_ value: JSONValue, hasIDs: Bool) throws -> [Self] {
        guard let rows = value.arrayValue, rows.count <= maximumCount else { throw invalid }
        let allowed: Set<String> = ["position", "depth", "role", "content", "should_scan"]
        let keys = hasIDs ? allowed.union(["id"]) : allowed
        let injections = try rows.enumerated().map { index, row in
            let id = hasIDs ? row["id"]?.stringValue : String(index)
            guard let fields = row.objectValue, Set(fields.keys).isSubset(of: keys),
                  let id, !id.isEmpty, id.utf8.count <= 512,
                  let position = row["position"]?.stringValue.flatMap(Position.init(rawValue:)),
                  let depth = row["depth"]?.intValue, depth >= 0,
                  let role = row["role"]?.stringValue.flatMap(ChatMessage.Role.init(rawValue:)),
                  let content = row["content"]?.stringValue,
                  row["should_scan"] == nil || row["should_scan"]?.boolValue != nil else { throw invalid }
            return Self(id: id, position: position, depth: depth, role: role, content: content,
                        shouldScan: row["should_scan"]?.boolValue ?? false)
        }
        try checkLimits(injections)
        return injections
    }

    static func checkLimits(_ values: [Self]) throws {
        guard values.count <= maximumCount,
              values.reduce(0, { $0 + $1.content.utf8.count }) <= maximumTextSize else { throw invalid }
    }
}

private struct HelperGenerationStreamProjection {
    private var previous: [GenerationTextBuffer?] = [nil, nil]

    mutating func deliveries(_ update: APIStreamUpdate, generationID: String, hasReceivers: Bool) -> [(String, [JSONValue])] {
        let channels = [("js_stream_token_received", update.output), ("js_reasoning_token_received", update.thought)]
        var result: [(String, [JSONValue])] = []
        for (index, channel) in channels.enumerated() {
            let buffer = channel.1, old = previous[index]
            previous[index] = buffer
            guard hasReceivers, old != buffer, buffer.utf16Count > (old?.utf16Count ?? 0) else { continue }
            let full = buffer.fullText
            let suffix = old.flatMap { buffer.appendedText(since: $0) }
                ?? (full as NSString).substring(from: min(old?.utf16Count ?? 0, buffer.utf16Count))
            let identity = JSONValue.string(generationID)
            result.append((channel.0 + "_fully", [.string(full), identity]))
            result.append((channel.0 + "_incrementally", [.string(suffix), identity]))
        }
        return result
    }
}

private enum HelperMessageStructure {
    static func creating(_ value: JSONValue) throws -> [ChatMessage] {
        guard let rows = value.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "消息必须为数组。")) }
        return try rows.map { row in
            guard let role = row["role"]?.stringValue.flatMap(ChatMessage.Role.init(rawValue:)),
                  let text = row["message"]?.stringValue else {
                throw HelperBridgeError.unavailable(String(localized: "消息需要 role 和 message。"))
            }
            var message = ChatMessage(role: role, content: text)
            try message.applyHelperPatch(row)
            return message
        }
    }

    static func inserting(settings: JSONValue, identity: JSONValue, into messages: [ChatMessage]) throws -> Int {
        if let anchor = identity["before_uuid"]?.stringValue {
            guard let index = messages.firstIndex(where: { $0.id.uuidString == anchor }) else {
                throw HelperBridgeError.unavailable(String(localized: "插入位置的原消息已删除。"))
            }
            return index
        }
        guard let value = settings["insert_before"] ?? settings["insert_at"], value.stringValue != "end" else { return messages.count }
        guard let requested = value.intValue ?? (value.stringValue == "latest" ? -1 : Int(value.stringValue ?? "")) else {
            throw HelperBridgeError.unavailable(String(localized: "无效的消息序号。"))
        }
        let index = requested < 0 ? messages.count + requested : requested
        guard index >= 0 && index <= messages.count else {
            throw HelperBridgeError.unavailable(String(localized: "消息序号越界。"))
        }
        return index
    }

    static func rotating(_ messages: [ChatMessage], boundaries: [JSONValue]) throws -> [ChatMessage] {
        let values = try boundaries.map { value -> Int in
            guard let requested = value.intValue else { throw HelperBridgeError.unavailable(String(localized: "消息范围必须为整数。")) }
            return min(messages.count, max(0, requested < 0 ? messages.count + requested : requested))
        }
        let begin = values[0], end = values[2]
        guard begin <= end else { throw HelperBridgeError.unavailable(String(localized: "消息范围顺序无效。")) }
        let pivot = min(end, max(begin, values[1]))
        var result: [ChatMessage] = []
        result.reserveCapacity(messages.count)
        for range in [0..<begin, pivot..<end, begin..<pivot, end..<messages.count] {
            result.append(contentsOf: messages[range])
        }
        return result
    }

    static func deleting(_ requested: JSONValue, identity: JSONValue, from messages: [ChatMessage],
                         activeVariant: (Int) -> UUID) throws -> Set<Int> {
        guard let values = requested.arrayValue else { throw HelperBridgeError.unavailable(String(localized: "消息序号必须为数组。")) }
        if let targets = identity["messages"]?.arrayValue {
            var result: Set<Int> = []
            var positions: [String: Int] = [:]
            for (index, message) in messages.enumerated() where positions[message.id.uuidString] == nil { positions[message.id.uuidString] = index }
            for target in targets {
                guard let uuid = target["uuid"]?.stringValue, let index = positions[uuid],
                      target["variant_uuid"]?.stringValue == activeVariant(index).uuidString else {
                    throw HelperBridgeError.unavailable(String(localized: "待删除的原消息或回复版本已变化，请重新读取。"))
                }
                result.insert(index)
            }
            return result
        }
        return Set(values.compactMap { value in
            guard let offset = value.intValue else { return nil }
            let index = offset < 0 ? messages.count + offset : offset
            return messages.indices.contains(index) ? index : nil
        })
    }
}

private struct HelperMessageEdit {
    enum Output {
        case active(text: String?, data: [String: JSONValue]?, extra: [String: JSONValue]?)
        case pages(selection: Int?, texts: [JSONValue]?, data: [JSONValue]?, extras: [JSONValue]?)
    }

    let name: String?
    let role: ChatMessage.Role?
    let hidden: Bool?
    let output: Output

    init(_ row: JSONValue) throws {
        func require(_ fields: [String], accepts: (JSONValue) -> Bool, error: (String) -> String) throws {
            for field in fields {
                if let value = row[field], !accepts(value) {
                    throw HelperBridgeError.unavailable(error(field))
                }
            }
        }
        try require(["name", "message", "role"], accepts: { $0.stringValue != nil }, error: { String(localized: "\($0) 必须为文字。") })
        try require(["data", "extra"], accepts: { $0.objectValue != nil }, error: { String(localized: "\($0) 必须为对象。") })
        name = row["name"]?.stringValue
        role = row["role"]?.stringValue.flatMap(ChatMessage.Role.init(rawValue:))
        hidden = row["is_hidden"]?.boolValue
        if row["role"] != nil, role == nil {
            throw HelperBridgeError.unavailable(String(localized: "消息 role 必须为 system、user 或 assistant。"))
        }
        if row["is_hidden"] != nil, hidden == nil {
            throw HelperBridgeError.unavailable(String(localized: "is_hidden 必须为开关值。"))
        }
        let selected = row["swipe_id"]?.intValue
        if row["swipe_id"] != nil, selected.map({ $0 >= 0 }) != true {
            throw HelperBridgeError.unavailable(String(localized: "swipe_id 必须为非负整数。"))
        }
        let pageFields = ["swipe_id", "swipes", "swipes_data", "swipes_info"]
        if row["message"] != nil || row["data"] != nil || !pageFields.contains(where: { row[$0] != nil }) {
            output = .active(text: row["message"]?.stringValue, data: row["data"]?.objectValue,
                             extra: row["extra"]?.objectValue)
        } else {
            try require(["swipes", "swipes_data", "swipes_info"], accepts: { $0.arrayValue != nil }, error: { String(localized: "\($0) 格式无效。") })
            for field in ["swipes", "swipes_data", "swipes_info"] {
                let valid = row[field]?.arrayValue?.allSatisfy { field == "swipes" ? $0.stringValue != nil : $0.objectValue != nil } ?? true
                if !valid { throw HelperBridgeError.unavailable(String(localized: "\(field) 格式无效。")) }
            }
            output = .pages(selection: selected, texts: row["swipes"]?.arrayValue,
                            data: row["swipes_data"]?.arrayValue, extras: row["swipes_info"]?.arrayValue)
        }
    }

    func apply(to message: inout ChatMessage) {
        if let name { message.helperName = name }
        if let role { message.role = role }
        if let hidden { message.helperHidden = hidden }
        switch output {
        case let .active(text, data, extra):
            if let text { message.content = text }
            if let data { message.helperData = data }
            if let extra { message.replaceHelperExtra(extra) }
            if message.variants != nil { message.captureActiveVariant() }
        case let .pages(selection, texts, data, extras):
            let original = message.synchronizedVariants
            let lengths = [texts?.count, data?.count, extras?.count].compactMap { $0 }
            let count = max(1, lengths.max() ?? original.count)
            var pages: [ChatMessageVariant] = []
            pages.reserveCapacity(count)
            for offset in 0..<count {
                var page = original.indices.contains(offset) ? original[offset]
                    : ChatMessageVariant(id: UUID(), content: "", reasoning: nil, generationState: nil,
                                         createdAt: message.createdAt, helperData: nil, helperExtra: nil,
                                         helperHidden: message.helperHidden)
                if let texts { page.content = texts.indices.contains(offset) ? texts[offset].stringValue ?? "" : "" }
                if let data { page.helperData = data.indices.contains(offset) ? data[offset].objectValue ?? [:] : [:] }
                if let extras {
                    var fields = extras.indices.contains(offset) ? extras[offset].objectValue ?? [:] : [:]
                    page.reasoning = fields.removeValue(forKey: "reasoning")?.stringValue?.nonEmpty
                    page.helperExtra = fields
                } else {
                    page.helperExtra = page.helperExtra ?? [:]
                }
                page.helperHidden = message.helperHidden
                pages.append(page)
            }
            message.installVariantPages(pages, selecting: min(selection ?? message.variantIndex, count - 1))
        }
    }
}

extension ChatMessage {
    var helperExtraValue: JSONValue { ChatMessageVariant(message: self, identity: activeVariantID).transportExtra }

    func helperValue(index: Int, name: String) -> JSONValue {
        let pages = synchronizedVariants
        var fields: [String: JSONValue] = [
            "message_id": .number(Double(index)), "uuid": .string(id.uuidString),
            "variant_uuid": .string(activeVariantID.uuidString), "name": .string(helperName ?? name),
            "role": .string(role.rawValue), "message": .string(content),
            "is_hidden": .bool(helperHidden ?? false), "data": .object(helperData ?? [:]),
            "extra": helperExtraValue, "swipe_id": .number(Double(variantIndex))
        ]
        let columns: [(String, (ChatMessageVariant) -> JSONValue)] = [
            ("variant_uuids", { .string($0.id.uuidString) }), ("swipes", { .string($0.content) }),
            ("swipes_data", { .object($0.helperData ?? [:]) }), ("swipes_info", { $0.transportExtra })
        ]
        for (key, project) in columns { fields[key] = .array(pages.map(project)) }
        return .object(fields)
    }

    var helperVariantValues: [ChatMessageVariant] { synchronizedVariants }

    mutating func applyHelperPatch(_ row: JSONValue) throws {
        let edit = try HelperMessageEdit(row)
        edit.apply(to: &self)
    }

    mutating func replaceHelperExtra(_ value: [String: JSONValue]) {
        var fields = value
        reasoning = fields.removeValue(forKey: "reasoning")?.stringValue?.nonEmpty
        helperExtra = fields
    }
}

private struct HelperWorldbookProjection {
    let entry: WorldBookEntry
    let index: Int
    let enabled: Bool
    let mode: WorldBookActivationMode

    private var uid: JSONValue { .number(Double(Int(entry.id) ?? index)) }
    private var position: String {
        switch entry.insertionPosition {
        case 0: "before_character_definition"
        case 2: "before_author_note"
        case 3: "after_author_note"
        case 4: "at_depth"
        case 5: "before_example_messages"
        case 6: "after_example_messages"
        case 7: "outlet"
        default: "after_character_definition"
        }
    }
    private var logic: String {
        switch entry.selectiveLogic {
        case 1: "not_all"
        case 2: "not_any"
        case 3: "and_all"
        default: "and_any"
        }
    }
    private func inherited(_ native: String, _ embedded: String? = nil, default fallback: JSONValue) -> JSONValue {
        let value = entry.raw[native] ?? entry.raw["extensions"]?[embedded ?? native]
        guard let value, value != .null else { return fallback }
        return value
    }
    private func number(_ value: Int) -> JSONValue { .number(Double(value)) }
    private func optional(_ value: Int?) -> JSONValue { value.map(number) ?? .null }
    private func inheritedTimer(_ name: String) -> JSONValue {
        guard let value = inherited(name, default: .null).intValue, value != 0 else { return .null }
        return number(value)
    }

    var modern: JSONValue {
        let strategy: [String: JSONValue] = [
            "type": .string(mode == .normal ? "selective" : mode.rawValue),
            "keys": .array(entry.keys.map(JSONValue.string)),
            "keys_secondary": .object(["logic": .string(logic), "keys": .array(entry.secondaryKeys.map(JSONValue.string))]),
            "scan_depth": entry.scanDepth.map(number) ?? .string("same_as_global")
        ]
        let placement: [String: JSONValue] = ["type": .string(position), "role": .string(entry.role.rawValue),
                                              "depth": number(entry.depth), "order": number(entry.order)]
        return .object([
            "uid": uid, "name": .string(entry.name), "enabled": .bool(enabled),
            "strategy": .object(strategy), "position": .object(placement), "content": .string(entry.content),
            "probability": number(entry.useProbability ? entry.probability : 100),
            "recursion": .object(["prevent_incoming": .bool(entry.raw["excludeRecursion"]?.boolValue ?? false),
                                  "prevent_outgoing": .bool(entry.raw["preventRecursion"]?.boolValue ?? false),
                                  "delay_until": entry.raw["delayUntilRecursion"] ?? .null]),
            "effect": .object(Dictionary(uniqueKeysWithValues: ["sticky", "cooldown", "delay"].map { ($0, entry.raw[$0] ?? .null) })),
            "extra": entry.raw["extra"] ?? .object([:])
        ])
    }

    var legacy: JSONValue {
        var fields: [String: JSONValue] = [
            "uid": uid, "display_index": entry.raw["displayIndex"] ?? number(index),
            "comment": .string(entry.name), "enabled": .bool(enabled),
            "type": .string(mode == .normal ? "selective" : mode.rawValue),
            "position": .string(position == "at_depth" ? "at_depth_as_\(entry.role.rawValue)" : position),
            "depth": entry.insertionPosition == 4 ? number(entry.depth) : .null,
            "order": number(entry.order), "probability": number(entry.probability),
            "key": .array(entry.keys.map(JSONValue.string)), "keys": .array(entry.keys.map(JSONValue.string)),
            "filter": .array(entry.secondaryKeys.map(JSONValue.string)), "filters": .array(entry.secondaryKeys.map(JSONValue.string)),
            "logic": .string(logic), "scan_depth": entry.scanDepth.map(number) ?? .string("same_as_global"),
            "case_sensitive": entry.caseSensitive.map(JSONValue.bool) ?? .string("same_as_global"),
            "match_whole_words": entry.matchWholeWords.map(JSONValue.bool) ?? .string("same_as_global"),
            "content": .string(entry.content)
        ]
        let aliases: [(String, String, String, JSONValue)] = [
            ("use_group_scoring", "useGroupScoring", "use_group_scoring", .string("same_as_global")),
            ("exclude_recursion", "excludeRecursion", "exclude_recursion", .bool(false)),
            ("prevent_recursion", "preventRecursion", "prevent_recursion", .bool(false)),
            ("delay_until_recursion", "delayUntilRecursion", "delay_until_recursion", .bool(false)),
            ("group", "group", "group", .string("")),
            ("group_prioritized", "groupOverride", "group_override", .bool(false)),
            ("group_weight", "groupWeight", "group_weight", .number(100))
        ]
        for (target, native, embedded, fallback) in aliases {
            fields[target] = inherited(native, embedded, default: fallback)
        }
        fields["automation_id"] = inherited("automationId", "automation_id", default: .null).stringValue?.nonEmpty.map(JSONValue.string) ?? .null
        for key in ["sticky", "cooldown", "delay"] { fields[key] = inheritedTimer(key) }
        return .object(fields)
    }

    var native: JSONValue {
        var fields = entry.raw.objectValue ?? [:]
        let canonical: [String: JSONValue] = [
            "uid": uid, "key": .array(entry.keys.map(JSONValue.string)), "keysecondary": .array(entry.secondaryKeys.map(JSONValue.string)),
            "comment": .string(entry.raw["comment"]?.stringValue ?? entry.name), "content": .string(entry.content),
            "constant": .bool(mode == .constant), "vectorized": .bool(mode == .vectorized),
            "selective": .bool(entry.selective), "selectiveLogic": number(entry.selectiveLogic),
            "order": number(entry.order), "position": number(entry.insertionPosition), "disable": .bool(!enabled),
            "addMemo": .bool(!(entry.raw["comment"]?.stringValue ?? entry.name).isEmpty),
            "probability": number(entry.probability), "useProbability": .bool(entry.useProbability),
            "depth": number(entry.depth), "role": number(entry.role == .user ? 1 : entry.role == .assistant ? 2 : 0),
            "scanDepth": optional(entry.scanDepth), "caseSensitive": entry.caseSensitive.map(JSONValue.bool) ?? .null,
            "matchWholeWords": entry.matchWholeWords.map(JSONValue.bool) ?? .null
        ]
        fields.merge(canonical) { _, projected in projected }
        let aliases: [(String, String, JSONValue)] = [
            ("displayIndex", "display_index", number(index)), ("excludeRecursion", "exclude_recursion", .bool(false)),
            ("preventRecursion", "prevent_recursion", .bool(false)), ("delayUntilRecursion", "delay_until_recursion", .bool(false)),
            ("outletName", "outlet_name", .string("")), ("group", "group", .string("")),
            ("groupOverride", "group_override", .bool(false)), ("groupWeight", "group_weight", .number(100)),
            ("useGroupScoring", "use_group_scoring", .null), ("automationId", "automation_id", .string("")),
            ("sticky", "sticky", .null), ("cooldown", "cooldown", .null), ("delay", "delay", .null),
            ("triggers", "triggers", .array([])), ("ignoreBudget", "ignore_budget", .bool(false)),
            ("matchPersonaDescription", "match_persona_description", .bool(false)),
            ("matchCharacterDescription", "match_character_description", .bool(false)),
            ("matchCharacterPersonality", "match_character_personality", .bool(false)),
            ("matchCharacterDepthPrompt", "match_character_depth_prompt", .bool(false)),
            ("matchScenario", "match_scenario", .bool(false)), ("matchCreatorNotes", "match_creator_notes", .bool(false))
        ]
        for (native, embedded, fallback) in aliases { fields[native] = inherited(native, embedded, default: fallback) }
        return .object(fields)
    }
}

extension WorldBookEntry {
    func nativeWorldInfoValue(fallbackID: Int, enabled: Bool, mode: WorldBookActivationMode) -> JSONValue {
        HelperWorldbookProjection(entry: self, index: fallbackID, enabled: enabled, mode: mode).native
    }

    func legacyHelperValue(fallbackID: Int, enabled: Bool? = nil, mode: WorldBookActivationMode? = nil) -> JSONValue {
        HelperWorldbookProjection(entry: self, index: fallbackID, enabled: enabled ?? self.enabled, mode: mode ?? activationMode).legacy
    }

    func helperValue(fallbackID: Int, enabled: Bool? = nil, mode: WorldBookActivationMode? = nil) -> JSONValue {
        HelperWorldbookProjection(entry: self, index: fallbackID, enabled: enabled ?? self.enabled, mode: mode ?? activationMode).modern
    }
}

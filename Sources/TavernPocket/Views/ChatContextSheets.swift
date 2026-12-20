import SwiftUI

struct ChatPersonaPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Button { store.selectPersona(nil); dismiss() } label: {
                    selectionRow(String(localized: "不使用人设卡"), selected: store.state.selectedPersonaID == nil)
                }
                .selectionRowHighlight(isSelected: store.state.selectedPersonaID == nil)
                ForEach(store.state.personas) { persona in
                    Button {
                        guard store.state.personas.contains(where: { $0.id == persona.id }) else {
                            errorMessage = String(localized: "该人设卡已删除，请重新选择。")
                            return
                        }
                        store.selectPersona(persona.id)
                        dismiss()
                    } label: {
                        selectionRow(persona.name, selected: store.state.selectedPersonaID == persona.id)
                    }
                    .selectionRowHighlight(isSelected: store.state.selectedPersonaID == persona.id)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
            .navigationTitle(String(localized: "人设卡"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
        }
    }

    private func selectionRow(_ title: String, selected: Bool) -> some View {
        SelectionRowLabel(isSelected: selected) {
            Text(title).foregroundStyle(Color.primary)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CharacterScriptsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID
    let conversationID: UUID
    @State private var errorMessage: String?
    @State private var selectedContent: ItemContent?

    private var contextExists: Bool {
        store.state.selectedConversationID == conversationID
            && store.state.characters.contains(where: { $0.id == characterID })
            && store.state.conversations.contains(where: { $0.id == conversationID && $0.characterID == characterID })
    }

    private var scripts: [ManagedTavernScript] {
        let prefix = "character:\(characterID.uuidString):"
        return store.managedScripts.filter { !$0.isRemoved && $0.id.hasPrefix(prefix) }
    }

    var body: some View {
        let entries = scripts
        NavigationStack {
            List {
                if !contextExists {
                    LibraryEmptyStateView(title: String(localized: "角色或会话已变化"), systemImage: "exclamationmark.circle")
                } else if entries.isEmpty {
                    LibraryEmptyStateView(title: String(localized: "当前角色卡没有脚本"), systemImage: "curlybraces.square")
                } else {
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            Button {
                                selectedContent = store.itemContent(.script(entryID: entry.id, raw: false), title: entry.script.name)
                            } label: {
                                HStack {
                                    Text(entry.script.name).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(String(localized: "查看脚本内容"))
                            Toggle(String(localized: "启用 \(entry.script.name)"), isOn: Binding(
                                get: { entry.script.enabled },
                                set: { enabled in
                                    guard contextExists,
                                          scripts.contains(where: { $0.id == entry.id }) else {
                                        errorMessage = String(localized: "脚本已移除或会话已变化，请重新打开。")
                                        return
                                    }
                                    store.requestScriptEnabled(enabled, entryID: entry.id)
                                }
                            ))
                            .labelsHidden()
                            .fixedSize()
                        }
                        .frame(minHeight: 44)
                    }
                }
                if contextExists {
                    Section {
                        Toggle(isOn: Binding(
                            get: { store.greetingResetsFollowingMessages(characterID: characterID) },
                            set: { enabled in
                                guard contextExists else { return }
                                store.setGreetingResetsFollowingMessages(enabled, characterID: characterID)
                            }
                        )) {
                            Label(String(localized: "切换开场白时清理后续消息"), systemImage: "arrow.triangle.2.circlepath")
                        }
                    } header: {
                        Text(String(localized: "此角色卡的兼容选项"))
                    } footer: {
                        Text(String(localized: "默认关闭。仅为需要重置聊天的角色卡开启；开启后，原生或脚本切换开场白会删除当前对话中开场白之后的消息。其他角色卡不受影响。"))
                    }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
            .navigationTitle(String(localized: "角色脚本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
            .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
        }
    }
}

struct ConversationVariablesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let conversationID: UUID

    private var conversation: Conversation? {
        guard store.state.selectedConversationID == conversationID else { return nil }
        return store.state.conversations.first { $0.id == conversationID }
    }

    private func scripts(characterID: UUID) -> [ManagedTavernScript] {
        let prefix = "character:\(characterID.uuidString):"
        return store.managedScripts.filter { !$0.isRemoved && $0.id.hasPrefix(prefix) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let conversation {
                    Section(String(localized: "聊天")) {
                        variableLink(String(localized: "当前聊天"), target: .chat(conversationID: conversation.id))
                    }
                    if let characterID = conversation.characterID,
                       let character = store.state.characters.first(where: { $0.id == characterID }) {
                        Section(String(localized: "角色")) {
                            variableLink(character.name, target: .character(conversationID: conversation.id, characterID: characterID))
                        }
                        let entries = scripts(characterID: characterID)
                        if !entries.isEmpty {
                            Section(String(localized: "角色脚本")) {
                                ForEach(entries) { entry in
                                    variableLink(entry.script.name, target: .script(conversationID: conversation.id, characterID: characterID, scriptID: entry.id))
                                }
                            }
                        }
                    }
                    if !conversation.messages.isEmpty {
                        Section(String(localized: "消息")) {
                            ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                                variableLink(String(localized: "第 \(index + 1) 条 · \(roleName(message.role))"), target: .message(
                                    conversationID: conversation.id, messageID: message.id, variantID: message.activeVariantID
                                ))
                            }
                        }
                    }
                } else {
                    LibraryEmptyStateView(title: String(localized: "会话已变化或已删除"), systemImage: "exclamationmark.circle")
                }
            }
            .navigationTitle(String(localized: "运行变量"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
        }
    }

    private func variableLink(_ title: String, target: ConversationVariableTarget) -> some View {
        NavigationLink { ConversationVariableEditor(target: target, title: title) } label: {
            Label(title, systemImage: "curlybraces")
                .frame(minHeight: 32)
        }
    }

    private func roleName(_ role: ChatMessage.Role) -> String {
        switch role {
        case .user: String(localized: "玩家")
        case .assistant: String(localized: "角色")
        case .system: String(localized: "系统")
        }
    }
}

private struct ConversationVariableEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: ConversationVariableTarget
    let title: String
    @State private var draft: LongTextDraft?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            if let draft {
                LongTextEditor(draft: draft, monospaced: true, literalInput: true)
                    .disabled(saving)
                    .accessibilityLabel(String(localized: "JSON 对象"))
            } else if errorMessage == nil { ProgressView().frame(maxHeight: .infinity) }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if saving { ProgressView(String(localized: "保存中…")) }
        }
        .padding()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "保存"), action: save).disabled(draft == nil || saving) } }
        .task {
            guard draft == nil else { return }
            do {
                let values = try ConversationVariableAccess.read(target, store: store)
                let text = try await ConversationVariableJSON.encode(values)
                try Task.checkCancellation()
                draft = LongTextDraft(text)
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
        .onDisappear { saveTask?.cancel() }
    }

    private func save() {
        guard let source = draft?.committedText() else { return }
        saving = true
        errorMessage = nil
        saveTask = Task {
            defer { saving = false }
            do {
                let values = try await ConversationVariableJSON.decode(source)
                try Task.checkCancellation()
                try ConversationVariableAccess.write(values, target: target, store: store)
                dismiss()
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

private enum ConversationVariableTarget {
    case chat(conversationID: UUID)
    case character(conversationID: UUID, characterID: UUID)
    case message(conversationID: UUID, messageID: UUID, variantID: UUID)
    case script(conversationID: UUID, characterID: UUID, scriptID: String)

    var conversationID: UUID {
        switch self {
        case let .chat(id), let .character(id, _), let .message(id, _, _), let .script(id, _, _): id
        }
    }
}

nonisolated private enum ConversationVariableError: LocalizedError, Sendable {
    case unavailable(String)
    case expectedObject

    var errorDescription: String? {
        switch self {
        case let .unavailable(message): message
        case .expectedObject: String(localized: "请输入合法的 JSON 对象，例如 {}。")
        }
    }
}

/// This sheet's access boundary permits only the captured chat and its card.
/// It never derives a write target from a mutable selected-message index.
@MainActor private enum ConversationVariableAccess {
    static func read(_ target: ConversationVariableTarget, store: AppStore) throws -> [String: JSONValue] {
        let chat = try conversation(target, store: store)
        switch target {
        case .chat: return chat.variables
        case let .character(_, characterID):
            let character = try character(characterID, chat: chat, store: store)
            return try store.state.helperVariables["character:\(characterID.uuidString)"]
                ?? defaultObject(HelperExtensionTable(extensions: character.data["extensions"]).variables(legacyCharacter: true))
        case let .message(_, messageID, variantID):
            return try message(messageID, variantID: variantID, chat: chat).helperData ?? [:]
        case let .script(_, characterID, scriptID):
            _ = try character(characterID, chat: chat, store: store)
            let entry = try script(scriptID, characterID: characterID, store: store)
            return try store.state.helperVariables["script:\(scriptID)"] ?? defaultObject(entry.script.raw["data"])
        }
    }

    static func write(_ values: [String: JSONValue], target: ConversationVariableTarget, store: AppStore) throws {
        let chat = try conversation(target, store: store)
        switch target {
        case .chat:
            store.mutateConversation(id: chat.id) { $0.variables = values }
        case let .character(_, characterID):
            _ = try character(characterID, chat: chat, store: store)
            store.state.helperVariables["character:\(characterID.uuidString)"] = values
        case let .message(_, messageID, variantID):
            _ = try message(messageID, variantID: variantID, chat: chat)
            store.mutateConversation(id: chat.id) { current in
                guard let index = current.messages.firstIndex(where: { $0.id == messageID }) else { return }
                current.messages[index].helperData = values
                current.messages[index].captureActiveVariant()
            }
        case let .script(_, characterID, scriptID):
            _ = try character(characterID, chat: chat, store: store)
            _ = try script(scriptID, characterID: characterID, store: store)
            store.state.helperVariables["script:\(scriptID)"] = values
        }
        store.persist()
    }

    private static func conversation(_ target: ConversationVariableTarget, store: AppStore) throws -> Conversation {
        guard store.state.selectedConversationID == target.conversationID,
              let chat = store.state.conversations.first(where: { $0.id == target.conversationID }) else {
            throw ConversationVariableError.unavailable(String(localized: "原会话已变化或已删除，请重新打开运行变量。"))
        }
        return chat
    }

    private static func character(_ id: UUID, chat: Conversation, store: AppStore) throws -> ImportedCharacter {
        guard chat.characterID == id, let character = store.state.characters.first(where: { $0.id == id }) else {
            throw ConversationVariableError.unavailable(String(localized: "原角色卡已变化或已删除。"))
        }
        return character
    }

    private static func message(_ id: UUID, variantID: UUID, chat: Conversation) throws -> ChatMessage {
        guard let message = chat.messages.first(where: { $0.id == id }), message.activeVariantID == variantID else {
            throw ConversationVariableError.unavailable(String(localized: "原消息已删除或已切换回复，请重新打开。"))
        }
        return message
    }

    private static func script(_ id: String, characterID: UUID, store: AppStore) throws -> ManagedTavernScript {
        guard id.hasPrefix("character:\(characterID.uuidString):"),
              let entry = store.managedScripts.first(where: { $0.id == id && !$0.isRemoved }) else {
            throw ConversationVariableError.unavailable(String(localized: "原角色脚本已移除或已不存在。"))
        }
        return entry
    }

    private static func defaultObject(_ value: JSONValue?) throws -> [String: JSONValue] {
        guard let value, value != .null else { return [:] }
        guard let object = value.objectValue else { throw ConversationVariableError.expectedObject }
        return object
    }
}

nonisolated private enum ConversationVariableJSON {
    @concurrent static func encode(_ values: [String: JSONValue]) async throws -> String {
        try Task.checkCancellation()
        let data = try JSONValue.object(values).prettyPrintedData()
        try Task.checkCancellation()
        return String(decoding: data, as: UTF8.self)
    }

    @concurrent static func decode(_ source: String) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        let value = try JSONValue.decode(data: Data(source.utf8))
        guard let object = value.objectValue else { throw ConversationVariableError.expectedObject }
        try Task.checkCancellation()
        return object
    }
}

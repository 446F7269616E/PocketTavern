import PhotosUI
import SwiftUI

struct CharacterCardEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var session: CharacterCardAuthoringSession?
    @State private var content = CharacterCardAuthoringContent(card: CharacterCardAuthoringContent.blank())
    @State private var sheet: EditorSheet?
    @State private var photo: PhotosPickerItem?
    @State private var isLoadingAvatar = false
    @State private var confirmDiscard = false
    @State private var confirmRemoveBook = false
    @State private var errorMessage: String?

    let target: CharacterCardAuthoringTarget

    private struct EditorSheet: Identifiable {
        enum Kind {
            case strings(path: [String], title: String)
            case localizedNotes, extensions, embeddedBook, copyBook, linkedBooks, regex
        }

        let id = UUID()
        let kind: Kind
    }

    private var isDraft: Bool { target.location == .draft }
    private var canEdit: Bool { store.isDeveloperMode && !store.isRecovering && session != nil }
    private var canSave: Bool { canEdit && photo == nil && !isLoadingAvatar }
    private var hasName: Bool { !content.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasChanges: Bool {
        guard let session else { return false }
        return content != .init(card: session.expected)
    }

    var body: some View {
        Group {
            if !store.isDeveloperMode {
                DeveloperAuthoringUnavailableView()
            } else if session != nil {
                Form {
                    identity
                    characterText
                    prompts
                    lore
                    metadata
                }
                .scrollDismissesKeyboard(.interactively)
                .disabled(!canEdit)
            } else if errorMessage == nil {
                ProgressView()
            }
        }
        .task(id: target) { load() }
        .task(id: photo) { await loadAvatar(photo) }
        .onChange(of: store.isDeveloperMode) { _, enabled in
            if !enabled { sheet = nil }
        }
        .navigationTitle(isDraft ? String(localized: "编辑角色草稿") : String(localized: "编辑角色卡"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasChanges)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { confirmDiscard = true }
                }
            }
            ToolbarItemGroup(placement: .confirmationAction) {
                if isDraft && store.isAdvancedDeveloperMode {
                    Menu {
                        Button(String(localized: "保存为角色卡"), systemImage: "person.crop.rectangle") { save(publish: true) }
                            .disabled(!hasName)
                        Button(String(localized: "仅保存草稿"), systemImage: "square.and.pencil") { save() }
                    } label: {
                        Text(String(localized: "保存")).fontWeight(.semibold)
                    }
                    .disabled(!canSave)
                } else {
                    Button(String(localized: "保存")) { save() }
                        .disabled(!canSave || !hasChanges || (!isDraft && !hasName))
                }
            }
        }
        .sheet(item: $sheet) { presented in sheetContent(presented.kind) }
        .confirmationDialog(String(localized: "放弃未保存的角色卡更改？"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(String(localized: "放弃更改"), role: .destructive) { dismiss() }
        }
        .confirmationDialog(String(localized: "移除内嵌世界书？"), isPresented: $confirmRemoveBook, titleVisibility: .visible) {
            Button(String(localized: "移除内嵌世界书"), role: .destructive) { replaceBook(with: nil) }
        }
        .alert(String(localized: "无法完成操作"), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { closeError() } }
        )) {
            Button(String(localized: "好"), role: .cancel, action: closeError)
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var identity: some View {
        Section {
            HStack(spacing: 14) {
                CharacterAvatar(data: content.card.avatarData, name: content.card.authoringDisplayName, size: 56)
                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .compatible) {
                    Label(String(localized: "选择头像"), systemImage: "photo")
                }
                if isLoadingAvatar { ProgressView() }
            }
            if content.card.avatarData != nil {
                Button(String(localized: "移除头像"), role: .destructive) {
                    photo = nil
                    isLoadingAvatar = false
                    content.card.avatarData = nil
                }
            }
            TextField(String(localized: "角色名称"), text: $content.name)
            AuthoringTextField(title: "昵称", value: field(["nickname"]))
            Toggle(String(localized: "收藏角色卡"), isOn: $content.isFavorite)
        } header: {
            Text(String(localized: "基本信息"))
        } footer: {
            if isDraft { Text(String(localized: "草稿保存在本机。保存为角色卡后，再从新建聊天选用。")) }
        }
    }

    private var characterText: some View {
        Section(String(localized: "角色定义")) {
            AuthoringTextField(title: "角色描述", value: field(["description"]), multipleLines: true)
            AuthoringTextField(title: "角色性格", value: field(["personality"]), multipleLines: true)
            AuthoringTextField(title: "情境", value: field(["scenario"]), multipleLines: true)
            AuthoringTextField(title: "首条消息", value: field(["first_mes"]), multipleLines: true)
            stringsRow(String(localized: "备选开场白"), path: ["alternate_greetings"])
            stringsRow(String(localized: "群聊专用开场白"), path: ["group_only_greetings"])
            AuthoringTextField(title: "示例对话", value: field(["mes_example"]), multipleLines: true)
            VStack(alignment: .leading) {
                Slider(value: $content.talkativeness, in: 0...1, step: 0.01) {
                    Text(String(localized: "群聊发言倾向"))
                }
                LabeledContent(String(localized: "群聊发言倾向"), value: content.talkativeness.formatted(.percent.precision(.fractionLength(0))))
            }
        }
    }

    private var prompts: some View {
        Section(String(localized: "提示词")) {
            AuthoringTextField(title: "系统提示词", value: field(["system_prompt"]), multipleLines: true)
            AuthoringTextField(title: "历史后提示词", value: field(["post_history_instructions"]), multipleLines: true)
            AuthoringTextField(title: "角色备注", value: field(["extensions", "depth_prompt", "prompt"]), multipleLines: true)
            AuthoringIntegerField(title: "角色备注深度", value: field(["extensions", "depth_prompt", "depth"]), minimum: 0)
            AuthoringRolePicker(role: Binding(get: {
                .init(importedValue: content.value(["extensions", "depth_prompt", "role"]))
            }, set: { role in
                let path = ["extensions", "depth_prompt", "role"]
                let index = [ChatMessage.Role.system, .user, .assistant].firstIndex(of: role) ?? 0
                let value: JSONValue = content.value(path)?.stringValue != nil ? .string(role.rawValue) : .number(Double(index))
                content.set(path, to: value)
            }))
        }
    }

    private var lore: some View {
        Section(String(localized: "世界书与正则")) {
            if content.embeddedWorldBook != nil || store.isAdvancedDeveloperMode {
                Button { sheet = .init(kind: .embeddedBook) } label: {
                    Label(content.embeddedWorldBook == nil ? String(localized: "创建内嵌世界书") : String(localized: "编辑内嵌世界书"),
                          systemImage: "book.closed")
                }
            }
            if store.isAdvancedDeveloperMode, !store.state.worldBooks.isEmpty {
                Button(String(localized: "从资料库复制为内嵌世界书"), systemImage: "document.on.document") {
                    sheet = .init(kind: .copyBook)
                }
            }
            Button { sheet = .init(kind: .linkedBooks) } label: {
                LabeledContent(String(localized: "关联本机世界书"), value: content.linkedWorldBookIDs.count.formatted())
            }
            if content.embeddedWorldBook != nil {
                Button(String(localized: "移除内嵌世界书"), systemImage: "trash", role: .destructive) { confirmRemoveBook = true }
            }
            Button { sheet = .init(kind: .regex) } label: {
                LabeledContent(String(localized: "角色卡正则"), value: content.regexRules.count.formatted())
            }
        }
    }

    private var metadata: some View {
        Section(String(localized: "作者与扩展")) {
            AuthoringTextField(title: "作者", value: field(["creator"]))
            AuthoringTextField(title: "角色卡版本", value: field(["character_version"]))
            AuthoringTextField(title: "作者备注", value: field(["creator_notes"]), multipleLines: true)
            Button(String(localized: "多语言作者备注"), systemImage: "globe") { sheet = .init(kind: .localizedNotes) }
            stringsRow(String(localized: "标签"), path: ["tags"])
            Button(String(localized: "扩展字段 JSON"), systemImage: "curlybraces") { sheet = .init(kind: .extensions) }
            if let version = content.card.raw["spec_version"]?.stringValue {
                LabeledContent(String(localized: "角色卡格式"), value: version)
            }
            if let sources = content.value(["source"])?.arrayValue, !sources.isEmpty {
                LabeledContent(String(localized: "来源记录"), value: sources.count.formatted())
            }
        }
    }

    private func field(_ path: [String]) -> Binding<JSONValue?> {
        Binding(get: { content.value(path) }, set: { content.set(path, to: $0) })
    }

    private func stringsRow(_ title: String, path: [String]) -> some View {
        Button { sheet = .init(kind: .strings(path: path, title: title)) } label: {
            LabeledContent(title, value: (content.value(path)?.arrayValue?.count ?? 0).formatted())
        }
    }

    @ViewBuilder private func sheetContent(_ kind: EditorSheet.Kind) -> some View {
        switch kind {
        case let .strings(path, title):
            CharacterCardStringsEditor(title: title, values: content.value(path)?.arrayValue ?? [],
                                       multiline: path != ["tags"]) { values in
                guard canEdit else { return }
                content.set(path, to: .array(values))
            }
        case .localizedNotes:
            DeveloperRawJSONObjectEditor(title: String(localized: "多语言作者备注"),
                                          fields: content.value(["creator_notes_multilingual"])?.objectValue ?? [:]) { fields in
                try applyObject(fields, at: ["creator_notes_multilingual"])
            }
        case .extensions:
            DeveloperRawJSONObjectEditor(title: String(localized: "扩展字段 JSON"),
                                          fields: content.value(["extensions"])?.objectValue ?? [:]) { fields in
                try applyObject(fields, at: ["extensions"])
            }
        case .embeddedBook:
            WorldBookEditor(raw: content.embeddedWorldBook ?? WorldBookEditingFormat.character.emptyBook,
                            format: .character, requiresAdvancedMode: content.embeddedWorldBook == nil) { raw in
                guard canEdit else { throw ContentEditingError.changed }
                content.embeddedWorldBook = raw
            }
        case .copyBook:
            CharacterCardWorldBookPicker(linkedIDs: nil) { book in
                guard canEdit, store.isAdvancedDeveloperMode else { return }
                replaceBook(with: WorldBookEditingFormat.character.convertedBook(from: book.raw))
                sheet = nil
            }
        case .linkedBooks:
            CharacterCardWorldBookPicker(linkedIDs: Binding(get: { content.linkedWorldBookIDs }, set: {
                guard canEdit else { return }
                content.linkedWorldBookIDs = $0
            })) { _ in }
        case .regex:
            CharacterCardRegexEditor(rules: content.regexRules) { rules in
                guard canEdit else { return }
                content.regexRules = rules
            }
        }
    }

    private func replaceBook(with raw: JSONValue?) {
        guard canEdit else { return }
        content.embeddedWorldBook = raw
        content.preservesWorldBookOverrides = false
    }

    private func applyObject(_ fields: [String: JSONValue], at path: [String]) throws {
        guard canEdit else { throw ContentEditingError.changed }
        content.set(path, to: .object(fields))
    }

    private func load() {
        if session != nil { return }
        do {
            let loaded = try store.characterAuthoringSession(for: target)
            content = .init(card: loaded.expected)
            session = loaded
        } catch { errorMessage = error.localizedDescription }
    }

    private func loadAvatar(_ item: PhotosPickerItem?) async {
        guard let item, canEdit else { return }
        isLoadingAvatar = true
        defer {
            if !Task.isCancelled && photo == item {
                isLoadingAvatar = false
                photo = nil
            }
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = await AvatarThumbnailStore.shared.thumbnail(data: data, pixelSize: 512)
            else { throw ContentEditingError.invalid(String(localized: "无法读取角色头像。")) }
            guard !Task.isCancelled, photo == item, canEdit else { return }
            content.card.avatarData = image
        } catch {
            if !Task.isCancelled && photo == item && canEdit { errorMessage = error.localizedDescription }
        }
    }

    private func save(publish: Bool = false) {
        guard canSave, let session else { return }
        do {
            _ = try store.saveCharacterAuthoring(session, content: content, publish: publish)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }

    private func closeError() {
        guard errorMessage != nil else { return }
        errorMessage = nil
        if session == nil { dismiss() }
    }
}

private struct CharacterCardStringsEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [CharacterCardAuthoringRow]
    let title: String
    let multiline: Bool
    let onSave: ([JSONValue]) -> Void

    init(title: String, values: [JSONValue], multiline: Bool, onSave: @escaping ([JSONValue]) -> Void) {
        self.title = title
        self.multiline = multiline
        self.onSave = onSave
        _rows = State(initialValue: values.map { CharacterCardAuthoringRow(raw: $0) })
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    Form {
                        Section {
                            ForEach($rows) { $row in
                                if row.raw.stringValue != nil {
                                    let text = Binding(get: { row.raw.stringValue ?? "" }, set: { row.raw = .string($0) })
                                    if multiline {
                                        LongTextFormField(title: Text(title), text: text)
                                    } else {
                                        TextField(title, text: text)
                                    }
                                } else {
                                    Text(row.raw.prettyPrintedString()).font(.system(.caption, design: .monospaced))
                                }
                            }
                            .onDelete { rows.remove(atOffsets: $0) }
                            .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                            if store.isAdvancedDeveloperMode {
                                Button(String(localized: "新增一项"), systemImage: "plus") { rows.append(.init(raw: .string(""))) }
                            }
                        } header: {
                            HStack {
                                Text(title)
                                Spacer()
                                if !rows.isEmpty { EditButton() }
                            }
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        guard store.isDeveloperMode, !store.isRecovering else { return }
                        onSave(rows.map(\.raw))
                        dismiss()
                    }
                    .disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct CharacterCardAuthoringRow: Identifiable {
    let id = UUID()
    var raw: JSONValue
}

private struct CharacterCardWorldBookPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var bookToCopy: ImportedWorldBook?
    let linkedIDs: Binding<[UUID]>?
    let onCopy: (ImportedWorldBook) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !store.isDeveloperMode { DeveloperAuthoringUnavailableView() }
                else if linkedIDs == nil, !store.isAdvancedDeveloperMode { DeveloperAuthoringUnavailableView(requiresAdvancedMode: true) }
                else if store.state.worldBooks.isEmpty {
                    ContentUnavailableView(String(localized: "没有可关联的世界书"), systemImage: "book.closed")
                } else {
                    List(store.state.worldBooks) { book in
                        if let linkedIDs {
                            Toggle(book.name, isOn: Binding(get: { linkedIDs.wrappedValue.contains(book.id) }, set: { linked in
                                guard store.isDeveloperMode, !store.isRecovering else { return }
                                var ids = linkedIDs.wrappedValue.filter { $0 != book.id }
                                if linked { ids.append(book.id) }
                                linkedIDs.wrappedValue = ids
                            }))
                        } else {
                            Button(book.name, systemImage: "book.closed") { bookToCopy = book }
                        }
                    }
                }
            }
            .navigationTitle(linkedIDs == nil ? String(localized: "复制世界书") : String(localized: "关联本机世界书"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
            .confirmationDialog(String(localized: "复制并替换内嵌世界书？"), isPresented: Binding(
                get: { bookToCopy != nil }, set: { if !$0 { bookToCopy = nil } }
            ), presenting: bookToCopy) { book in
                Button(String(localized: "复制世界书")) {
                    if store.isAdvancedDeveloperMode, !store.isRecovering { onCopy(book) }
                }
            }
        }
    }
}

private struct CharacterCardRegexEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [CharacterCardAuthoringRow]
    @State private var selectedRule: CharacterCardAuthoringRow?
    let onSave: ([JSONValue]) -> Void

    init(rules: [JSONValue], onSave: @escaping ([JSONValue]) -> Void) {
        _rows = State(initialValue: rules.map { CharacterCardAuthoringRow(raw: $0) })
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    List {
                        ForEach(rows) { row in
                            Button(row.raw["scriptName"]?.stringValue?.nonEmpty ?? String(localized: "未命名正则"), systemImage: "curlybraces") {
                                selectedRule = row
                            }
                            .disabled(row.raw.objectValue == nil)
                            .contextMenu {
                                if row.raw.objectValue != nil {
                                    Button(String(localized: "编辑"), systemImage: "pencil") { selectedRule = row }
                                }
                                Button(String(localized: "删除"), systemImage: "trash", role: .destructive) {
                                    rows.removeAll { $0.id == row.id }
                                }
                            }
                        }
                        .onDelete { rows.remove(atOffsets: $0) }
                        .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                        if store.isAdvancedDeveloperMode {
                            Button(String(localized: "新增正则"), systemImage: "plus") { addRule() }
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(String(localized: "角色卡正则"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItemGroup(placement: .confirmationAction) {
                    if store.isDeveloperMode && !rows.isEmpty { EditButton() }
                    Button(String(localized: "完成")) {
                        guard store.isDeveloperMode, !store.isRecovering else { return }
                        onSave(rows.map(\.raw))
                        dismiss()
                    }
                    .disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
            .sheet(item: $selectedRule) { row in
                CharacterCardRegexRuleEditor(row: row) { raw in
                    guard let index = rows.firstIndex(where: { $0.id == row.id }) else {
                        if store.isAdvancedDeveloperMode { rows.append(.init(raw: raw)) }
                        return
                    }
                    rows[index].raw = raw
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func addRule() {
        selectedRule = .init(raw: .object([
            "id": .string(UUID().uuidString),
            "scriptName": .string(""), "findRegex": .string(""), "replaceString": .string(""),
            "trimStrings": .array([]), "placement": .array([.number(2)]),
            "disabled": .bool(false), "markdownOnly": .bool(false), "promptOnly": .bool(false),
            "runOnEdit": .bool(true), "substituteRegex": .number(0), "minDepth": .null, "maxDepth": .null
        ]))
    }
}

private struct CharacterCardRegexRuleEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var fields: [String: JSONValue]
    @State private var showRaw = false
    let onSave: (JSONValue) -> Void

    init(row: CharacterCardAuthoringRow, onSave: @escaping (JSONValue) -> Void) {
        _fields = State(initialValue: row.raw.objectValue ?? [:])
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    Form {
                        Section(String(localized: "正则表达式")) {
                            AuthoringTextField(title: "规则名称", value: field("scriptName"))
                            AuthoringTextField(title: "匹配表达式", value: field("findRegex"), multipleLines: true, monospaced: true)
                            AuthoringTextField(title: "替换为", value: field("replaceString"), multipleLines: true, monospaced: true)
                            AuthoringStringList(title: "去除捕获中的字符串", value: field("trimStrings"))
                            Toggle(String(localized: "启用规则"), isOn: flag("disabled", inverted: true))
                        }
                        placement
                        Section(String(localized: "使用条件")) {
                            Toggle(String(localized: "仅用于显示"), isOn: flag("markdownOnly"))
                            Toggle(String(localized: "仅用于提示词"), isOn: flag("promptOnly"))
                            Toggle(String(localized: "编辑消息时运行"), isOn: flag("runOnEdit"))
                            AuthoringIntegerField(title: "最小深度", value: field("minDepth"), minimum: -1)
                            AuthoringIntegerField(title: "最大深度", value: field("maxDepth"), minimum: -1)
                            Picker(String(localized: "匹配表达式中的宏"), selection: Binding(get: {
                                fields["substituteRegex"]?.intValue ?? 0
                            }, set: { fields["substituteRegex"] = .number(Double($0)) })) {
                                Text(String(localized: "不替换")).tag(0)
                                Text(String(localized: "直接替换")).tag(1)
                                Text(String(localized: "转义后替换")).tag(2)
                                if let mode = fields["substituteRegex"]?.intValue, !(0...2).contains(mode) {
                                    Text(mode.formatted()).tag(mode)
                                }
                            }
                            Button(String(localized: "正则字段 JSON"), systemImage: "curlybraces") { showRaw = true }
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(String(localized: "编辑正则"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        guard store.isDeveloperMode, !store.isRecovering else { return }
                        onSave(.object(fields))
                        dismiss()
                    }
                    .disabled(!store.isDeveloperMode || store.isRecovering || fields["findRegex"]?.stringValue?.nonEmpty == nil)
                }
            }
            .sheet(isPresented: $showRaw) {
                DeveloperRawJSONObjectEditor(title: String(localized: "正则字段 JSON"), fields: fields) { fields = $0 }
            }
        }
        .interactiveDismissDisabled()
    }

    private var placement: some View {
        Section(String(localized: "作用位置")) {
            placementToggle("用户输入", 1)
            placementToggle("模型回复", 2)
            placementToggle("斜杠命令", 3)
            placementToggle("世界书", 5)
            placementToggle("思考内容", 6)
        }
    }

    private func placementToggle(_ title: LocalizedStringKey, _ position: Int) -> some View {
        Toggle(title, isOn: Binding(get: { fields["placement"]?.arrayValue?.contains { $0.intValue == position } == true }, set: { enabled in
            var values = fields["placement"]?.arrayValue ?? []
            values.removeAll { $0.intValue == position }
            if enabled { values.append(.number(Double(position))) }
            fields["placement"] = .array(values)
        }))
    }

    private func flag(_ key: String, inverted: Bool = false) -> Binding<Bool> {
        Binding(get: { (fields[key]?.boolValue ?? false) != inverted }, set: { fields[key] = .bool($0 != inverted) })
    }

    private func field(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { fields[key] }, set: { fields[key] = $0 })
    }
}

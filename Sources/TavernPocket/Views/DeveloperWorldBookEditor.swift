import SwiftUI
import UniformTypeIdentifiers

struct DeveloperWorldBookLibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var route: EditorRoute?
    @State private var deleting: ImportedWorldBook?
    @State private var isImporting = false
    @State private var errorMessage: String?
    @State private var activationSettings: ActivationSettingsRoute?

    private struct EditorRoute: Identifiable {
        let id = UUID()
        let original: ImportedWorldBook?
        let raw: JSONValue
        let recoveryID: UUID
    }

    private struct ActivationSettingsRoute: Identifiable {
        let id = UUID()
        let original: SillyTavernSettings?
        let recoveryID: UUID
    }

    var body: some View {
        Group {
            if store.isDeveloperMode {
                List {
                    Button(String(localized: "世界书激活设置"), systemImage: "slider.horizontal.3") {
                        activationSettings = .init(original: store.state.importedSettings, recoveryID: store.recoveryRevision)
                    }
                    .disabled(store.isRecovering)
                    if store.state.worldBooks.isEmpty {
                        ContentUnavailableView(String(localized: "尚未导入世界书"), systemImage: "books.vertical")
                    }
                    ForEach(store.state.worldBooks) { book in
                        bookRow(book)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if store.isAdvancedDeveloperMode {
                            Menu {
                                Button(String(localized: "新建世界书"), systemImage: "doc.badge.plus") {
                                    route = EditorRoute(original: nil, raw: WorldBookEditingFormat.standalone.emptyBook, recoveryID: store.recoveryRevision)
                                }
                                Button(String(localized: "导入世界书"), systemImage: "square.and.arrow.down") { isImporting = true }
                            } label: { Label(String(localized: "添加世界书"), systemImage: "plus") }
                            .disabled(store.isRecovering)
                        } else {
                            Button(String(localized: "导入世界书"), systemImage: "plus") { isImporting = true }
                                .disabled(store.isRecovering)
                        }
                    }
                }
            } else { DeveloperAuthoringUnavailableView() }
        }
        .navigationTitle(String(localized: "世界书库"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $route) { route in
            WorldBookEditor(raw: route.raw, format: .standalone, requiresAdvancedMode: route.original == nil) { raw in
                try store.saveAuthoredWorldBook(original: route.original, raw: raw, recoveryID: route.recoveryID)
            }
        }
        .modifier(ResourceFileImporter(isPresented: $isImporting, kind: .worldBooks))
        .sheet(item: $activationSettings) { route in
            DeveloperWorldBookActivationSettingsEditor(original: route.original, recoveryID: route.recoveryID)
        }
        .alert(String(localized: "将世界书移到回收站？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { book in
            Button(String(localized: "移到回收站"), role: .destructive) {
                do { try store.deleteAuthoredWorldBook(book) }
                catch { errorMessage = error.localizedDescription }
            }
            Button(String(localized: "取消"), role: .cancel) { }
        } message: { book in Text(book.name) }
        .modifier(DeveloperAuthoringError(message: $errorMessage))
    }

    private func bookRow(_ book: ImportedWorldBook) -> some View {
        HStack {
            Button { edit(book) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.name).foregroundStyle(.primary)
                    Text(String(localized: "\(book.entryCount) 条目")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            Toggle(book.name, isOn: Binding(
                get: { store.state.selectedWorldBookIDs.contains(book.id) },
                set: { value in
                    if value != store.state.selectedWorldBookIDs.contains(book.id) { store.toggleWorldBook(book) }
                }
            ))
            .labelsHidden()
        }
        .contextMenu {
            Button(String(localized: "编辑"), systemImage: "pencil") { edit(book) }
            if store.isAdvancedDeveloperMode {
                Button(String(localized: "复制"), systemImage: "plus.square.on.square") {
                    var fields = book.raw.objectValue ?? [:]
                    fields["name"] = .string(String(localized: "\(book.name) 副本"))
                    route = EditorRoute(original: nil, raw: .object(fields), recoveryID: store.recoveryRevision)
                }
            }
            ShareLink(item: DeveloperAuthoringExport(raw: book.raw, name: book.name), preview: SharePreview(book.name)) {
                Label(String(localized: "导出原始 JSON"), systemImage: "square.and.arrow.up")
            }
            Button(String(localized: "移到回收站"), systemImage: "trash", role: .destructive) { deleting = book }
        }
    }

    private func edit(_ book: ImportedWorldBook) {
        guard store.isDeveloperMode, !store.isRecovering else { return }
        var fields = book.raw.objectValue ?? [:]
        if fields["name"]?.stringValue == nil { fields["name"] = .string(book.name) }
        route = EditorRoute(original: book, raw: .object(fields), recoveryID: store.recoveryRevision)
    }
}

private struct DeveloperWorldBookActivationSettingsEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorldBookActivationSettingsDraft
    @State private var errorMessage: String?
    let original: SillyTavernSettings?
    let recoveryID: UUID

    init(original: SillyTavernSettings?, recoveryID: UUID) {
        self.original = original
        self.recoveryID = recoveryID
        _draft = State(initialValue: .init(raw: original?.raw))
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    Form {
                        Section(String(localized: "匹配范围")) {
                            AuthoringIntegerField(title: "扫描深度", value: field("depth"), minimum: 0)
                            AuthoringBooleanField(title: "扫描角色和玩家名称", value: field("include_names"))
                            AuthoringBooleanField(title: "区分大小写", value: field("case_sensitive"))
                            AuthoringBooleanField(title: "全词匹配", value: field("match_whole_words"))
                        }
                        Section(String(localized: "激活条件")) {
                            AuthoringBooleanField(title: "递归扫描", value: field("recursive"))
                            AuthoringIntegerField(title: "最大递归步数", value: field("max_recursion_steps"), minimum: 0)
                            AuthoringIntegerField(title: "最少激活条目数", value: field("min_activations"), minimum: 0)
                            AuthoringIntegerField(title: "最少激活的最大扫描深度", value: field("min_activations_depth_max"), minimum: 0)
                            AuthoringBooleanField(title: "按匹配得分选组", value: field("use_group_scoring"))
                            Picker(String(localized: "世界书优先策略"), selection: Binding(get: {
                                draft["character_strategy"]?.intValue
                            }, set: { value in
                                draft["character_strategy"] = value.map { .number(Double($0)) }
                            })) {
                                if let code = draft["character_strategy"]?.intValue, ![0, 1, 2].contains(code) {
                                    Text(verbatim: String(code)).tag(Optional(code))
                                }
                                Text(String(localized: "默认")).tag(nil as Int?)
                                Text(String(localized: "统一按条目优先级")).tag(Optional(0))
                                Text(String(localized: "角色世界书优先")).tag(Optional(1))
                                Text(String(localized: "全局世界书优先")).tag(Optional(2))
                            }
                        }
                        Section(String(localized: "提示词预算")) {
                            AuthoringIntegerField(title: "上下文占用百分比", value: field("budget"), minimum: 0, maximum: 100)
                            AuthoringIntegerField(title: "令牌预算上限", value: field("budget_cap"), minimum: 0)
                            AuthoringBooleanField(title: "预算溢出提醒", value: field("overflow_alert"))
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(String(localized: "世界书激活设置"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存"), action: save)
                        .disabled(!store.isDeveloperMode || store.isRecovering || !draft.hasChanges)
                }
            }
            .modifier(DeveloperAuthoringError(message: $errorMessage))
        }
        .interactiveDismissDisabled()
    }

    private func field(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { draft[key] }, set: { draft[key] = $0 })
    }

    private func save() {
        do {
            try store.saveWorldBookActivationSettings(draft, original: original, recoveryID: recoveryID)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct WorldBookEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorldBookEditingDraft
    @State private var selectedEntry: WorldBookEditingDraft.Row?
    @State private var rawMetadata = false
    @State private var errorMessage: String?
    let format: WorldBookEditingFormat
    let requiresAdvancedMode: Bool
    let onSave: (JSONValue) throws -> Void

    private var canEdit: Bool { store.isDeveloperMode && (!requiresAdvancedMode || store.isAdvancedDeveloperMode) }

    init(raw: JSONValue, format: WorldBookEditingFormat, requiresAdvancedMode: Bool = false,
         onSave: @escaping (JSONValue) throws -> Void) {
        _draft = State(initialValue: WorldBookEditingDraft(raw: raw, format: format))
        self.format = format
        self.requiresAdvancedMode = requiresAdvancedMode
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if canEdit {
                    Form {
                        details
                        entries
                    }
                    .sheet(item: $selectedEntry) { row in
                        WorldBookEntryAuthoringView(row: row, format: format) { raw in
                            guard let index = draft.entries.firstIndex(where: { $0.id == row.id }) else { return }
                            draft.entries[index].raw = raw
                        }
                    }
                    .sheet(isPresented: $rawMetadata) {
                        DeveloperRawJSONObjectEditor(title: String(localized: "世界书属性 JSON"), fields: draft.metadata) { fields in
                            guard fields["entries"] == nil else {
                                throw ContentEditingError.invalid(String(localized: "请在条目列表编辑 entries。"))
                            }
                            draft.metadata = fields
                        }
                    }
                } else { DeveloperAuthoringUnavailableView(requiresAdvancedMode: requiresAdvancedMode) }
            }
            .navigationTitle(String(localized: "编辑世界书"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存"), action: save).disabled(!canEdit || store.isRecovering)
                }
            }
            .modifier(DeveloperAuthoringError(message: $errorMessage))
        }
        .interactiveDismissDisabled()
    }

    private var details: some View {
        Section(String(localized: "基本信息")) {
            AuthoringTextField(title: "名称", value: metadataField("name"))
            AuthoringTextField(title: "描述", value: metadataField("description"), multipleLines: true)
            AuthoringIntegerField(title: "扫描深度", value: metadataField("scan_depth"), minimum: 0)
            AuthoringIntegerField(title: "令牌预算", value: metadataField("token_budget"), minimum: 0)
            AuthoringBooleanField(title: "递归扫描", value: metadataField("recursive_scanning"))
            Button(String(localized: "世界书属性 JSON"), systemImage: "curlybraces") { rawMetadata = true }
        }
    }

    private var entries: some View {
        Section {
            ForEach(draft.entries) { row in
                Button { selectedEntry = row } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).foregroundStyle(.primary).lineLimit(1)
                        if let content = row.raw["content"]?.stringValue?.nonEmpty {
                            Text(content.prefix(160)).foregroundStyle(.secondary).font(.caption).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .contextMenu {
                    Button(String(localized: "编辑"), systemImage: "pencil") { selectedEntry = row }
                    if store.isAdvancedDeveloperMode {
                        Button(String(localized: "复制"), systemImage: "plus.square.on.square") { _ = draft.addEntry(duplicating: row) }
                    }
                    Button(String(localized: "删除"), systemImage: "trash", role: .destructive) {
                        draft.entries.removeAll { $0.id == row.id }
                    }
                }
            }
            .onDelete { draft.entries.remove(atOffsets: $0) }
            .onMove { draft.entries.move(fromOffsets: $0, toOffset: $1) }
            if store.isAdvancedDeveloperMode {
                Button(String(localized: "新增条目"), systemImage: "plus") { _ = draft.addEntry() }
            }
        } header: {
            HStack {
                Text(String(localized: "条目"))
                Spacer()
                if !draft.entries.isEmpty { EditButton() }
            }
        } footer: {
            Text(String(localized: "列表顺序用于编辑与导出，发送位置和优先级由每个条目的配置决定。"))
        }
    }

    private func metadataField(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { draft.metadata[key] }, set: { draft.metadata[key] = $0 })
    }

    private func save() {
        do {
            guard store.isDeveloperMode else { throw ContentEditingError.developerModeRequired }
            guard canEdit else { throw ContentEditingError.advancedDeveloperModeRequired }
            try onSave(draft.serialized())
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct WorldBookEntryAuthoringView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorldBookEntryEditorDraft
    @State private var rawEditor = false
    let onSave: (JSONValue) -> Void

    init(row: WorldBookEditingDraft.Row, format: WorldBookEditingFormat, onSave: @escaping (JSONValue) -> Void) {
        _draft = State(initialValue: .init(raw: row.raw, format: format))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    Form {
                        contentSection
                        activationSection
                        positionSection
                        matchingSection
                        compatibilitySection
                    }
                    .sheet(isPresented: $rawEditor) {
                        DeveloperRawJSONObjectEditor(title: String(localized: "条目 JSON"), fields: draft.raw.objectValue ?? [:]) { fields in
                            guard fields["id"] == draft.raw["id"], fields["uid"] == draft.raw["uid"] else {
                                throw ContentEditingError.invalid(String(localized: "不能修改条目 ID。"))
                            }
                            draft.raw = .object(fields)
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(String(localized: "编辑世界书条目"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        guard store.isDeveloperMode, !store.isRecovering else { return }
                        onSave(draft.raw)
                        dismiss()
                    }
                    .disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var contentSection: some View {
        Section(String(localized: "内容")) {
            Toggle(String(localized: "启用条目"), isOn: $draft.isEnabled)
            AuthoringTextField(title: "标题或备注", value: field(.name))
            AuthoringTextField(title: "条目内容", value: field(.content), multipleLines: true)
        }
    }

    private var activationSection: some View {
        Section(String(localized: "激活条件")) {
            Picker(String(localized: "发送模式"), selection: activationMode) {
                ForEach(WorldBookActivationMode.allCases) { Text($0.title).tag($0) }
            }
            AuthoringStringList(title: "触发词", value: field(.keys))
            if draft.format == .character {
                AuthoringBooleanField(title: "将触发词作为正则表达式", value: field(.useRegex))
            }
            AuthoringStringList(title: "附加触发词", value: field(.secondaryKeys))
            Toggle(String(localized: "匹配附加触发词"), isOn: boolean(.selective, fallback: draft.format == .standalone))
            Picker(String(localized: "附加匹配逻辑"), selection: integer(.selectiveLogic, fallback: 0)) {
                Text("AND ANY").tag(0)
                Text("NOT ALL").tag(1)
                Text("NOT ANY").tag(2)
                Text("AND ALL").tag(3)
            }
            Toggle(String(localized: "使用触发概率"), isOn: boolean(.useProbability, fallback: true))
            AuthoringIntegerField(title: "触发概率 (%)", value: field(.probability), minimum: 0, maximum: 100)
            AuthoringTriggers(value: field(.triggers))
        }
    }

    private var positionSection: some View {
        Section(String(localized: "提示词插入")) {
            Picker(String(localized: "插入位置"), selection: integer(.position, fallback: draft.format == .character ? 1 : 0)) {
                Text(String(localized: "角色定义前")).tag(0)
                Text(String(localized: "角色定义后")).tag(1)
                Text(String(localized: "作者注释前")).tag(2)
                Text(String(localized: "作者注释后")).tag(3)
                Text(String(localized: "聊天历史内")).tag(4)
                Text(String(localized: "示例对话前")).tag(5)
                Text(String(localized: "示例对话后")).tag(6)
                Text(String(localized: "命名出口")).tag(7)
            }
            AuthoringIntegerField(title: "插入顺序", value: field(.order))
            AuthoringIntegerField(title: "插入深度", value: field(.depth), minimum: 0)
            AuthoringRolePicker(role: Binding(get: { ChatMessage.Role(importedValue: draft[.role]) }, set: { role in
                draft[.role] = .number(role == .system ? 0 : role == .user ? 1 : 2)
            }))
            AuthoringTextField(title: "出口名称", value: field(.outletName))
        }
    }

    private var matchingSection: some View {
        Section(String(localized: "匹配范围")) {
            AuthoringIntegerField(title: "扫描深度", value: field(.scanDepth), minimum: 0)
            AuthoringBooleanField(title: "区分大小写", value: field(.caseSensitive))
            AuthoringBooleanField(title: "全词匹配", value: field(.matchWholeWords))
            Toggle(String(localized: "匹配人设卡"), isOn: boolean(.matchPersonaDescription))
            Toggle(String(localized: "匹配角色描述"), isOn: boolean(.matchCharacterDescription))
            Toggle(String(localized: "匹配角色性格"), isOn: boolean(.matchCharacterPersonality))
            Toggle(String(localized: "匹配角色备注"), isOn: boolean(.matchCharacterDepthPrompt))
            Toggle(String(localized: "匹配情景"), isOn: boolean(.matchScenario))
            Toggle(String(localized: "匹配创作者备注"), isOn: boolean(.matchCreatorNotes))
            NavigationLink(String(localized: "角色筛选")) {
                Form {
                    Toggle(String(localized: "排除指定角色"), isOn: Binding(
                        get: { (draft[.characterFilter]?["isExclude"] ?? draft[.characterFilter]?["is_exclude"])?.boolValue ?? false },
                        set: { enabled in
                            var filter = draft[.characterFilter]?.objectValue ?? [:]
                            filter["isExclude"] = .bool(enabled)
                            if filter["is_exclude"] != nil { filter["is_exclude"] = .bool(enabled) }
                            draft[.characterFilter] = .object(filter)
                        }
                    ))
                    AuthoringStringList(title: "角色名称", value: filter("names"))
                    AuthoringStringList(title: "角色标签", value: filter("tags"))
                }
                .navigationTitle(String(localized: "角色筛选"))
            }
        }
    }

    private var compatibilitySection: some View {
        Section {
            NavigationLink(String(localized: "递归、分组与定时")) {
                Form {
                    Section(String(localized: "递归")) {
                        Toggle(String(localized: "不接受递归触发"), isOn: boolean(.excludeRecursion))
                        Toggle(String(localized: "不继续触发递归"), isOn: boolean(.preventRecursion))
                        AuthoringIntegerField(title: "递归等待层级", value: Binding(get: {
                            let value = draft[.delayUntilRecursion]
                            return value?.boolValue.map { .number($0 ? 1 : 0) } ?? value
                        }, set: { draft[.delayUntilRecursion] = $0 }), minimum: 0)
                    }
                    Section(String(localized: "分组")) {
                        AuthoringTextField(title: "包含组", value: field(.group))
                        Toggle(String(localized: "按顺序优先包含"), isOn: boolean(.groupOverride))
                        AuthoringIntegerField(title: "组内权重", value: field(.groupWeight), minimum: 0)
                        AuthoringBooleanField(title: "按匹配得分选组", value: field(.useGroupScoring))
                    }
                    Section(String(localized: "定时效果")) {
                        AuthoringIntegerField(title: "持续消息数", value: field(.sticky), minimum: 0)
                        AuthoringIntegerField(title: "冷却消息数", value: field(.cooldown), minimum: 0)
                        AuthoringIntegerField(title: "激活前消息数", value: field(.delay), minimum: 0)
                    }
                    Section(String(localized: "其他")) {
                        AuthoringTextField(title: "自动化 ID", value: field(.automationId))
                        Toggle(String(localized: "忽略令牌预算"), isOn: boolean(.ignoreBudget))
                        AuthoringIntegerField(title: "预算优先级", value: field(.priority))
                    }
                }
                .navigationTitle(String(localized: "高级激活条件"))
            }
            Button(String(localized: "条目 JSON"), systemImage: "curlybraces") { rawEditor = true }
        } header: { Text(String(localized: "高级")) }
    }

    private func field(_ key: WorldBookAuthoringField) -> Binding<JSONValue?> {
        Binding(get: { draft[key] }, set: { draft[key] = $0 })
    }

    private func boolean(_ key: WorldBookAuthoringField, fallback: Bool = false) -> Binding<Bool> {
        Binding(get: { draft[key]?.boolValue ?? fallback }, set: { draft[key] = .bool($0) })
    }

    private func integer(_ key: WorldBookAuthoringField, fallback: Int) -> Binding<Int> {
        Binding(get: { draft[key]?.intValue ?? fallback }, set: { draft[key] = .number(Double($0)) })
    }

    private var activationMode: Binding<WorldBookActivationMode> {
        Binding(get: {
            if draft[.constant]?.boolValue == true { return .constant }
            if draft[.vectorized]?.boolValue == true { return .vectorized }
            return .normal
        }, set: {
            draft[.constant] = .bool($0 == .constant)
            draft[.vectorized] = .bool($0 == .vectorized)
        })
    }

    private func filter(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { draft[.characterFilter]?[key] }, set: { setFilter($0, key: key) })
    }

    private func setFilter(_ value: JSONValue?, key: String) {
        var filter = draft[.characterFilter]?.objectValue ?? [:]
        filter[key] = value
        draft[.characterFilter] = .object(filter)
    }
}

struct DeveloperAuthoringUnavailableView: View {
    var requiresAdvancedMode = false

    var body: some View {
        let requirement: ContentEditingError = requiresAdvancedMode ? .advancedDeveloperModeRequired : .developerModeRequired
        ContentUnavailableView(requirement.localizedDescription, systemImage: "doc.badge.gearshape")
    }
}

struct DeveloperAuthoringError: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert(String(localized: "无法完成操作"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(String(localized: "好"), role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }
}

struct DeveloperRawJSONObjectEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LongTextDraft
    @State private var errorMessage: String?
    let title: String
    let onApply: ([String: JSONValue]) throws -> Void

    init(title: String, fields: [String: JSONValue], onApply: @escaping ([String: JSONValue]) throws -> Void) {
        self.title = title
        self.onApply = onApply
        _draft = State(initialValue: LongTextDraft(JSONValue.object(fields).prettyPrintedString()))
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    LongTextEditor(draft: draft, monospaced: true, literalInput: true)
                        .accessibilityLabel(title)
                        .padding(.horizontal)
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成"), action: apply).disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
            .modifier(DeveloperAuthoringError(message: $errorMessage))
        }
        .interactiveDismissDisabled()
    }

    private func apply() {
        do {
            guard store.isDeveloperMode, !store.isRecovering else { throw ContentEditingError.developerModeRequired }
            let raw = try JSONValue.decode(data: Data(draft.committedText().utf8))
            guard let fields = raw.objectValue else { throw ContentEditingError.invalid(String(localized: "请输入 JSON 对象。")) }
            try onApply(fields)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct AuthoringTextField: View {
    let title: LocalizedStringKey
    @Binding var value: JSONValue?
    var multipleLines = false
    var monospaced = false

    var body: some View {
        let text = Binding(get: { value?.stringValue ?? "" }, set: { value = .string($0) })
        if multipleLines {
            LongTextFormField(title: Text(title), text: text, monospaced: monospaced)
        } else { TextField(title, text: text) }
    }
}

struct AuthoringIntegerField: View {
    let title: LocalizedStringKey
    @Binding var value: JSONValue?
    var minimum: Int? = nil
    var maximum: Int? = nil

    var body: some View {
        LabeledContent {
            TextField(String(localized: "默认"), value: Binding<Int?>(get: { value?.intValue }, set: { number in
                guard let number else { value = nil; return }
                let clamped = min(maximum ?? .max, max(minimum ?? .min, number))
                if let precise = Double(exactly: clamped) { value = .number(precise) }
            }), format: .number.grouping(.never))
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(Text(title))
        } label: { Text(title) }
    }
}

struct AuthoringBooleanField: View {
    let title: LocalizedStringKey
    @Binding var value: JSONValue?

    var body: some View {
        Picker(selection: Binding(get: { value?.boolValue }, set: { value = $0.map(JSONValue.bool) })) {
            Text(String(localized: "默认")).tag(nil as Bool?)
            Text(String(localized: "开启")).tag(true as Bool?)
            Text(String(localized: "关闭")).tag(false as Bool?)
        } label: { Text(title) }
    }
}

struct AuthoringStringList: View {
    let title: LocalizedStringKey
    @Binding var value: JSONValue?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField(String(localized: "每行一项"), text: Binding(get: {
                JSONValue.stringArray(value).joined(separator: "\n")
            }, set: {
                value = .array($0.isEmpty ? [] : $0.components(separatedBy: "\n").map(JSONValue.string))
            }), axis: .vertical)
            .lineLimit(2...9)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(Text(title))
        }
    }
}

struct AuthoringRolePicker: View {
    @Binding var role: ChatMessage.Role

    var body: some View {
        Picker(String(localized: "消息角色"), selection: $role) {
            Text(String(localized: "系统")).tag(ChatMessage.Role.system)
            Text(String(localized: "用户")).tag(ChatMessage.Role.user)
            Text(String(localized: "助手")).tag(ChatMessage.Role.assistant)
        }
    }
}

struct AuthoringTriggers: View {
    @Binding var value: JSONValue?

    private struct Trigger: Identifiable {
        let id: String
        let title: String
    }

    private var triggers: [Trigger] {
        [.init(id: "normal", title: String(localized: "普通发送")),
         .init(id: "continue", title: String(localized: "续写")),
         .init(id: "impersonate", title: String(localized: "代写用户消息")),
         .init(id: "swipe", title: String(localized: "生成回复版本")),
         .init(id: "regenerate", title: String(localized: "重新生成")),
         .init(id: "quiet", title: String(localized: "后台静默生成"))]
    }

    var body: some View {
        DisclosureGroup(String(localized: "生成触发类型")) {
            ForEach(triggers) { trigger in
                Toggle(trigger.title, isOn: Binding(get: { JSONValue.stringArray(value).contains(trigger.id) }, set: { enabled in
                    var rows = value?.arrayValue ?? []
                    rows.removeAll { $0.stringValue == trigger.id }
                    if enabled { rows.append(.string(trigger.id)) }
                    value = .array(rows)
                }))
            }
            Text(String(localized: "全部未选时适用于所有生成类型。")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct DeveloperAuthoringExport: Transferable {
    let raw: JSONValue
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in try item.raw.prettyPrintedData() }
            .suggestedFileName { $0.name }
    }
}

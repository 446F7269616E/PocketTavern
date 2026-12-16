import SwiftUI

struct PresetsView: View {
    @Environment(AppStore.self) private var store
    @State private var showingImporter = false
    @State private var selectedContent: ItemContent?
    @State private var generationContent: ItemContent?
    @State private var scriptWindows = ScriptWindowSession()
    @State private var presentation = PresetPresentationCache()
    @State private var authoringRoute: DeveloperPresetEditorRoute?
    @State private var deletingPreset: ImportedPreset?
    @State private var authoringError: String?

    var body: some View {
        @Bindable var scriptWindows = scriptWindows
        List {
            Section(String(localized: "预设列表")) {
                selectionRow(name: String(localized: "不使用预设"), detail: String(localized: "使用角色卡的默认提示"), selected: presentation.selectedID == nil) { selectPreset(nil) }
                ForEach(presentation.summaries) { preset in
                    PresetSummaryRow(preset: preset, isSelected: presentation.selectedID == preset.id,
                                     showContent: { selectedContent = store.itemContent(.preset(preset.id), title: preset.name) },
                                     select: { selectPreset(preset.id) })
                        .equatable()
                        .contextMenu {
                            if store.isDeveloperMode {
                                if store.isAdvancedDeveloperMode {
                                    Button(String(localized: "编辑预设"), systemImage: "pencil") { openEditor(preset.id) }
                                    Button(String(localized: "复制"), systemImage: "plus.square.on.square") { openEditor(preset.id, copying: true) }
                                }
                                Button(String(localized: "移到回收站"), systemImage: "trash", role: .destructive) {
                                    deletingPreset = store.state.presets.first { $0.id == preset.id }
                                }
                            }
                        }
                }
            }
            if !presentation.isPrepared {
                ProgressView().frame(maxWidth: .infinity)
            } else if presentation.summaries.isEmpty {
                LibraryEmptyStateView(title: String(localized: "还没有预设"), systemImage: "slider.horizontal.3", description: String(localized: "从右上角添加预设。"))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if store.isAdvancedDeveloperMode, let selected = presentation.selectedID {
                Section {
                    Button(String(localized: "编辑预设"), systemImage: "pencil") { openEditor(selected) }
                }
                .disabled(store.isRecovering)
            }
            PresetDetailSections(presentation: presentation, selectedContent: $selectedContent,
                                 generationContent: $generationContent)
        }
        .navigationTitle(String(localized: "预设"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let presetID = presentation.selectedID {
                    PresetScriptWindowControl(presetID: presetID, windowSession: scriptWindows)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if store.isAdvancedDeveloperMode {
                    Menu {
                        Button(String(localized: "新建预设"), systemImage: "doc.badge.plus") {
                            authoringRoute = .init(original: nil, template: nil, recoveryID: store.recoveryRevision)
                        }
                        Button(String(localized: "导入预设"), systemImage: "square.and.arrow.down") { showingImporter = true }
                    } label: { Label(String(localized: "添加预设"), systemImage: "plus") }
                    .disabled(store.isRecovering)
                } else {
                    Button(String(localized: "导入预设"), systemImage: "plus") { showingImporter = true }
                        .disabled(store.isRecovering)
                }
            }
        }
        .modifier(ResourceFileImporter(isPresented: $showingImporter, kind: .presets))
        .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
        .sheet(item: $generationContent) { PresetGenerationParametersEditor(item: $0) }
        .sheet(item: $authoringRoute) { DeveloperPresetEditor(route: $0) }
        .sheet(item: $scriptWindows.presentation) { request in
            ScriptRuntimePage(request: request)
        }
        .alert(String(localized: "将预设移到回收站？"), isPresented: Binding(get: { deletingPreset != nil }, set: {
            if !$0 { deletingPreset = nil }
        }), presenting: deletingPreset) { preset in
            Button(String(localized: "移到回收站"), role: .destructive) {
                do { try store.deleteAuthoredPreset(preset) }
                catch { authoringError = error.localizedDescription }
            }
            Button(String(localized: "取消"), role: .cancel) { }
        } message: { preset in Text(preset.name) }
        .modifier(DeveloperAuthoringError(message: $authoringError))
        .onAppear { presentation.start(store: store) }
        .onChange(of: presentation.selectedID) { previousID, _ in
            stopPresetWindow(previousID)
        }
        .onDisappear {
            presentation.stop()
            stopPresetWindow(presentation.selectedID)
        }
    }

    private func openEditor(_ id: UUID, copying: Bool = false) {
        guard store.isAdvancedDeveloperMode, !store.isRecovering,
              let preset = store.state.presets.first(where: { $0.id == id }) else { return }
        authoringRoute = .init(original: copying ? nil : preset, template: copying ? preset : nil,
                               recoveryID: store.recoveryRevision)
    }

    private func stopPresetWindow(_ id: UUID?) {
        guard let id else { return }
        // The library never starts a hidden browser. A window opened explicitly
        // still releases its page-owned resources when leaving this source.
        scriptWindows.stop(context: .init(conversationID: id, presetID: id))
    }

    private func selectPreset(_ id: UUID?) {
        // Only this list replacement is immediate; native sheets, scrolling,
        // Toggle feedback and navigation retain their own system transitions.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            store.selectPreset(id)
            presentation.refresh()
        }
    }

    private func selectionRow(name: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).foregroundStyle(Color.primary)
                    Text(detail).font(.caption).foregroundStyle(Color.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                SelectionIndicator(isSelected: selected)
            }
            .padding(.vertical, 3)
            .frame(minHeight: 44)
        }
        .selectionRowHighlight(isSelected: selected)
    }
}

/// Observe prompt/parameter changes below the library. Its
/// sections retain native List behavior and stable source/prompt identities.
private struct PresetDetailSections: View {
    @Environment(AppStore.self) private var store
    let presentation: PresetPresentationCache
    @Binding var selectedContent: ItemContent?
    @Binding var generationContent: ItemContent?

    var body: some View {
        if let preset = presentation.selection {
            let generation = preset.generation
            Section {
                if preset.prompts.isEmpty {
                    Text(String(localized: "此预设包含生成参数，没有可切换的提示子项。")).foregroundStyle(Color.secondary)
                }
                ForEach(preset.prompts) { item in
                    PresetPromptRow(presetID: preset.id, item: item, showContent: {
                        selectedContent = store.itemContent(.prompt(presetID: preset.id, identifier: item.id), title: item.name)
                    }, setEnabled: { enabled in
                        store.setPresetPromptEnabled(presetID: preset.id, identifier: item.id, enabled: enabled)
                        presentation.refresh()
                    })
                    .equatable()
                }
            } header: { Text(String(localized: "提示子项")) } footer: {
                Text(String(localized: "按导入预设中的顺序使用。开关只影响使用状态，保留原始文件内容。"))
            }
            Section(String(localized: "生成参数")) {
                if let value = generation.temperature { LabeledContent(String(localized: "温度"), value: value.formatted()) }
                if let value = generation.topP { LabeledContent(String(localized: "Top P 采样"), value: value.formatted()) }
                if let value = generation.maxTokens { LabeledContent(String(localized: "最大回复长度"), value: String(value)) }
                if let value = generation.frequencyPenalty { LabeledContent(String(localized: "频率惩罚"), value: value.formatted()) }
                if let value = generation.presencePenalty { LabeledContent(String(localized: "存在惩罚"), value: value.formatted()) }
                PresetGenerationEditButton(presetID: preset.id, content: $generationContent)
            }
        }
    }
}

/// Rows compare bounded display values and never observe the full AppState.
private struct PresetSummaryRow: View, Equatable {
    let preset: PresetPresentationCache.Summary
    let isSelected: Bool
    let showContent: () -> Void
    let select: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.preset == rhs.preset && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: showContent) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name).foregroundStyle(Color.primary)
                    Text(String(localized: "\(preset.promptCount) 个提示项 · \(preset.apiFamily)"))
                        .font(.caption).foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(String(localized: "查看预设内容"))
            Button(action: select) {
                Group {
                    if isSelected {
                        SelectionIndicator(isSelected: true)
                    } else {
                        Text(String(localized: "选用")).font(.subheadline)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "选择预设：\(preset.name)"))
            .accessibilityValue(isSelected ? String(localized: "已选中") : String(localized: "未选中"))
        }
        .selectionRowHighlight(isSelected: isSelected)
    }
}

private struct PresetPromptRow: View, Equatable {
    let presetID: UUID
    let item: PresetPresentationCache.Prompt
    let showContent: () -> Void
    let setEnabled: @MainActor @Sendable (Bool) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.presetID == rhs.presetID && lhs.item == rhs.item
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: showContent) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).foregroundStyle(Color.primary)
                    Text(item.preview)
                        .font(.caption).foregroundStyle(Color.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(String(localized: "查看提示内容"))
            Toggle(item.name, isOn: Binding(get: { item.enabled }, set: setEnabled))
                .labelsHidden()
        }
    }
}

private struct PresetGenerationEditButton: View {
    @Environment(AppStore.self) private var store
    let presetID: UUID
    @Binding var content: ItemContent?

    var body: some View {
        if store.isDeveloperMode {
            Button(String(localized: "编辑生成参数"), systemImage: "slider.horizontal.3") {
                content = store.itemContent(.presetGeneration(presetID), title: String(localized: "生成参数"))
            }
            .disabled(store.isRecovering)
        }
    }
}

private struct PresetScriptWindowControl: View {
    @Environment(AppStore.self) private var store
    let presetID: UUID
    let windowSession: ScriptWindowSession

    var body: some View {
        let context = HelperRuntimeContext(conversationID: presetID, presetID: presetID)
        if store.hasAvailableRuntimeScripts(context: context, excludingPresentedSource: true) {
            ScriptFloatingWindowButton(context: context,
                                       title: String(localized: "预设悬浮窗"), windowSession: windowSession)
        }
    }
}

private struct PresetGenerationParametersEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: ItemContent
    @State private var fields: [PresetGenerationParameter: String]
    @State private var errorMessage: String?

    init(item: ItemContent) {
        self.item = item
        let raw = item.target?.expectedSource ?? .object([:])
        _fields = State(initialValue: Dictionary(uniqueKeysWithValues: PresetGenerationParameter.allCases.map { ($0, $0.text(in: raw)) }))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(PresetGenerationParameter.allCases) { parameter in
                        LabeledContent(parameter.title) {
                            TextField(String(localized: "模型默认"), text: Binding(get: { fields[parameter] ?? "" }, set: { fields[parameter] = $0 }))
                                .keyboardType(.numbersAndPunctuation)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel(parameter.title)
                        }
                    }
                } footer: {
                    Text(String(localized: "留空使用模型默认值。保存后在下次生成时生效；具体支持范围由所选模型决定。"))
                }
            }
            .navigationTitle(String(localized: "生成参数"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存"), action: save)
                        .disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
            .alert(String(localized: "无法保存"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(String(localized: "好"), role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
        .interactiveDismissDisabled()
    }

    private func save() {
        do {
            guard let target = item.target else { throw ContentEditingError.unavailable }
            let updated = try PresetGenerationParameter.updating(target.expectedSource, fields: fields)
            _ = try store.saveItemContent(target, text: updated.prettyPrintedString(), title: item.title)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

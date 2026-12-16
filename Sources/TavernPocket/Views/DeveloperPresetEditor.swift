import SwiftUI

struct DeveloperPresetEditorRoute: Identifiable {
    let id = UUID()
    let original: ImportedPreset?
    let template: ImportedPreset?
    let recoveryID: UUID
}

struct DeveloperPresetEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PresetEditingDraft
    @State private var editingPrompt: PresetEditingDraft.Prompt?
    @State private var editingRawSettings = false
    @State private var errorMessage: String?
    private let route: DeveloperPresetEditorRoute
    private var canEdit: Bool { store.isAdvancedDeveloperMode }

    init(route: DeveloperPresetEditorRoute) {
        self.route = route
        let preset = route.original ?? route.template ?? PresetEditingDraft.blank
        let name = route.template.map { String(localized: "\($0.name) 副本") } ?? preset.name
        _draft = State(initialValue: PresetEditingDraft(preset: preset, name: name))
    }

    var body: some View {
        NavigationStack {
            Group {
                if canEdit {
                    Form {
                        basics
                        prompts
                        settings
                    }
                    .sheet(item: $editingPrompt) { prompt in
                        DeveloperPresetPromptEditor(prompt: prompt, onSave: { draft.update($0) })
                    }
                    .sheet(isPresented: $editingRawSettings) {
                        DeveloperRawJSONObjectEditor(title: String(localized: "预设属性 JSON"), fields: draft.settings) { fields in
                            guard fields["prompts"] == nil, fields["prompt_order"] == nil else {
                                throw ContentEditingError.invalid(String(localized: "请在提示词列表编辑 prompts 和 prompt_order。"))
                            }
                            draft.settings = fields
                        }
                    }
                } else {
                    DeveloperAuthoringUnavailableView(requiresAdvancedMode: true)
                }
            }
            .navigationTitle(route.original == nil ? String(localized: "新建预设") : String(localized: "编辑预设"))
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

    private var basics: some View {
        Section(String(localized: "基本信息")) {
            AuthoringTextField(title: "名称", value: value("name"))
        }
    }

    private var prompts: some View {
        Group {
            Section {
                ForEach(draft.used) { prompt in
                    promptRow(prompt, assigned: true)
                }
                if store.isAdvancedDeveloperMode {
                    Button(String(localized: "添加提示词"), systemImage: "plus") {
                        editingPrompt = draft.addPrompt()
                    }
                }
            } header: {
                Text(String(localized: "提示词顺序"))
            }
            if !draft.unused.isEmpty {
                Section(String(localized: "未使用的提示词")) {
                    ForEach(draft.unused) { prompt in
                        promptRow(prompt, assigned: false)
                    }
                }
            }
        }
    }

    private func promptRow(_ prompt: PresetEditingDraft.Prompt, assigned: Bool) -> some View {
        HStack {
            Button { editingPrompt = prompt } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(prompt.name).foregroundStyle(Color.primary)
                    if prompt.fields == nil {
                        Text(String(localized: "缺少提示词定义")).font(.caption).foregroundStyle(Color.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(prompt.fields == nil && !store.isAdvancedDeveloperMode)
            if assigned {
                Toggle(prompt.name, isOn: Binding(get: { prompt.enabled }, set: {
                    var next = prompt
                    next.enabled = $0
                    draft.update(next)
                }))
                .labelsHidden()
            }
            Menu {
                promptActions(prompt, assigned: assigned)
            } label: {
                Label(String(localized: "提示词操作"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .contextMenu { promptActions(prompt, assigned: assigned) }
    }

    @ViewBuilder private func promptActions(_ prompt: PresetEditingDraft.Prompt, assigned: Bool) -> some View {
        if prompt.fields != nil || store.isAdvancedDeveloperMode {
            Button(String(localized: "编辑"), systemImage: "pencil") { editingPrompt = prompt }
        }
        if assigned {
            let index = draft.used.firstIndex { $0.id == prompt.id }
            Button(String(localized: "上移"), systemImage: "arrow.up") { movePrompt(prompt.id, by: -1) }
                .disabled(index == nil || index == draft.used.indices.first)
            Button(String(localized: "下移"), systemImage: "arrow.down") { movePrompt(prompt.id, by: 1) }
                .disabled(index == nil || index == draft.used.indices.last)
            if !prompt.isPinned, prompt.fields != nil {
                Button(String(localized: "移出顺序"), systemImage: "tray.and.arrow.down") { draft.unassign(prompt) }
            }
        } else {
            Button(String(localized: "加入顺序"), systemImage: "tray.and.arrow.up") { draft.assign(prompt) }
        }
        if store.isAdvancedDeveloperMode, prompt.fields != nil, !prompt.isMarker {
            Button(String(localized: "复制"), systemImage: "plus.square.on.square") {
                editingPrompt = draft.addPrompt(duplicating: prompt)
            }
        }
        if !prompt.isPinned {
            Button(String(localized: "删除"), systemImage: "trash", role: .destructive) { draft.remove(prompt) }
        }
    }

    private var settings: some View {
        Section(String(localized: "预设设置")) {
            NavigationLink(String(localized: "生成参数")) { generationSettings }
            NavigationLink(String(localized: "格式与分隔提示词")) { formattingSettings }
            NavigationLink(String(localized: "模型与请求设置")) { requestSettings }
            Button(String(localized: "预设属性 JSON"), systemImage: "curlybraces") { editingRawSettings = true }
        }
    }

    private var generationSettings: some View {
        Form {
            Section(String(localized: "生成参数")) {
                AuthoringDecimalField(title: "温度", value: value("temp_openai", aliases: PresetGenerationParameter.temperature.keys), minimum: 0)
                AuthoringDecimalField(title: "Top P 采样", value: value("top_p_openai", aliases: PresetGenerationParameter.topP.keys), minimum: 0, maximum: 1)
                AuthoringIntegerField(title: "最大回复长度", value: value("openai_max_tokens", aliases: PresetGenerationParameter.maxTokens.keys), minimum: 1)
                AuthoringDecimalField(title: "频率惩罚", value: value("freq_pen_openai", aliases: PresetGenerationParameter.frequencyPenalty.keys), minimum: -2, maximum: 2)
                AuthoringDecimalField(title: "存在惩罚", value: value("pres_pen_openai", aliases: PresetGenerationParameter.presencePenalty.keys), minimum: -2, maximum: 2)
                AuthoringIntegerField(title: "Top K 采样", value: value("top_k_openai", aliases: ["top_k", "top_k_openai"]), minimum: -1)
                AuthoringIntegerField(title: "随机种子", value: value("seed"), minimum: -1)
                AuthoringIntegerField(title: "上下文长度", value: value("openai_max_context"), minimum: 1)
            }
            Section(String(localized: "预设中的扩展参数")) {
                AuthoringDecimalField(title: "重复惩罚", value: value("repetition_penalty", aliases: ["repetition_penalty", "repetition_penalty_openai"]), minimum: 0)
                AuthoringDecimalField(title: "Min P 采样", value: value("min_p", aliases: ["min_p", "min_p_openai"]), minimum: 0, maximum: 1)
                AuthoringDecimalField(title: "Top A 采样", value: value("top_a", aliases: ["top_a", "top_a_openai"]), minimum: 0, maximum: 1)
                AuthoringIntegerField(title: "候选回复数", value: value("n"), minimum: 1)
            }
            Section(String(localized: "停止序列")) {
                AuthoringStringList(title: "停止序列", value: Binding(get: {
                    let stored = draft[aliases: ["stop", "stop_sequences", "stopping_strings"]]
                    return stored?.stringValue.map { .array([.string($0)]) } ?? stored
                }, set: { draft[aliases: ["stop", "stop_sequences", "stopping_strings"]] = $0 }))
                Button(String(localized: "使用模型默认停止规则")) {
                    draft[aliases: ["stop", "stop_sequences", "stopping_strings"]] = nil
                }
            }
        }
        .navigationTitle(String(localized: "生成参数"))
    }

    private var formattingSettings: some View {
        Form {
            AuthoringTextField(title: "新聊天分隔提示", value: value("new_chat_prompt"), multipleLines: true)
            AuthoringTextField(title: "对话示例分隔提示", value: value("new_example_chat_prompt"), multipleLines: true)
            AuthoringTextField(title: "群聊分隔提示", value: value("new_group_chat_prompt"), multipleLines: true)
            AuthoringTextField(title: "角色性格格式", value: value("personality_format"), multipleLines: true)
            AuthoringTextField(title: "情景格式", value: value("scenario_format"), multipleLines: true)
            AuthoringTextField(title: "世界书格式", value: value("wi_format"), multipleLines: true)
            AuthoringTextField(title: "代写用户消息提示", value: value("impersonation_prompt"), multipleLines: true)
            AuthoringTextField(title: "续写提示", value: value("continue_nudge_prompt"), multipleLines: true)
            AuthoringTextField(title: "补全前缀", value: value("assistant_prefill"), multipleLines: true)
            AuthoringBooleanField(title: "合并系统消息", value: value("squash_system_messages"))
            AuthoringBooleanField(title: "为用户消息加引号", value: value("wrap_in_quotes"))
            Picker(String(localized: "角色名称前缀"), selection: Binding(get: {
                draft.settings["names_behavior"]?.intValue
            }, set: {
                draft.settings["names_behavior"] = $0.map { .number(Double($0)) }
            })) {
                if let code = draft.settings["names_behavior"]?.intValue, ![-1, 0, 1, 2].contains(code) {
                    Text(verbatim: String(code)).tag(Optional(code))
                }
                Text(String(localized: "默认")).tag(nil as Int?)
                Text(String(localized: "不添加")).tag(Optional(-1))
                Text(String(localized: "按模型默认处理")).tag(Optional(0))
                Text(String(localized: "使用消息名称字段")).tag(Optional(1))
                Text(String(localized: "写入消息正文")).tag(Optional(2))
            }
        }
        .navigationTitle(String(localized: "格式与分隔提示词"))
    }

    private var requestSettings: some View {
        Form {
            Section(String(localized: "思考与系统提示词")) {
                Picker(String(localized: "思考强度"), selection: Binding(get: {
                    draft.settings["reasoning_effort"]?.stringValue
                }, set: {
                    draft.settings["reasoning_effort"] = $0.map(JSONValue.string)
                })) {
                    Text(String(localized: "默认")).tag(nil as String?)
                    ForEach(reasoningChoices, id: \.self) { choice in
                        Text(verbatim: choice).tag(Optional(choice))
                    }
                }
                AuthoringBooleanField(title: "请求思考内容", value: value("show_thoughts", aliases: ["show_thoughts", "request_thoughts"]))
                AuthoringBooleanField(title: "Claude 系统提示字段", value: value("claude_use_sysprompt", aliases: ["claude_use_sysprompt", "anthropic_use_system_prompt"]))
                AuthoringBooleanField(title: "Gemini 系统提示字段", value: value("use_sysprompt", aliases: ["use_sysprompt", "gemini_use_system_prompt"]))
            }
            Section(String(localized: "预设中的扩展参数")) {
                AuthoringTextField(title: "Chat Completion 来源", value: value("chat_completion_source"))
                AuthoringTextField(title: "OpenAI 模型名称", value: value("openai_model"))
                AuthoringBooleanField(title: "流式输出", value: value("stream_openai"))
                AuthoringBooleanField(title: "启用函数调用", value: value("function_calling"))
                AuthoringBooleanField(title: "启用网络搜索", value: value("enable_web_search"))
                AuthoringBooleanField(title: "请求图片", value: value("request_images"))
                AuthoringBooleanField(title: "发送图片", value: value("image_inlining"))
                AuthoringTextField(title: "内嵌图片质量", value: value("inline_image_quality"))
                AuthoringBooleanField(title: "发送视频", value: value("video_inlining"))
            }
        }
        .navigationTitle(String(localized: "模型与请求设置"))
    }

    private var reasoningChoices: [String] {
        let defaults = ["auto", "min", "low", "medium", "high", "max"]
        guard let value = draft.settings["reasoning_effort"]?.stringValue, !defaults.contains(value) else { return defaults }
        return defaults + [value]
    }

    private func value(_ canonical: String, aliases: [String] = []) -> Binding<JSONValue?> {
        Binding(get: {
            draft[aliases: aliases.isEmpty ? [canonical] : aliases]
        }, set: { newValue in
            if aliases.allSatisfy({ draft.settings[$0] == nil }) {
                draft.settings[canonical] = newValue
            } else {
                draft[aliases: aliases] = newValue
            }
        })
    }

    private func movePrompt(_ id: String, by offset: Int) {
        guard let index = draft.used.firstIndex(where: { $0.id == id }),
              draft.used.indices.contains(index + offset) else { return }
        draft.used.swapAt(index, index + offset)
    }

    private func save() {
        do {
            let result = try draft.serialized()
            try store.saveAuthoredPreset(original: route.original, template: route.template, raw: result.raw,
                                         editedEnabledIDs: result.editedEnabledIDs, removedIDs: result.removedIDs,
                                         recoveryID: route.recoveryID)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct DeveloperPresetPromptEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var prompt: PresetEditingDraft.Prompt
    @State private var editingSource = false
    let onSave: (PresetEditingDraft.Prompt) -> Void

    init(prompt: PresetEditingDraft.Prompt, onSave: @escaping (PresetEditingDraft.Prompt) -> Void) {
        var prompt = prompt
        if prompt.fields == nil { prompt.fields = PresetEditingDraft.Prompt.definition(prompt.id, name: prompt.id) }
        _prompt = State(initialValue: prompt)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isDeveloperMode {
                    Form {
                        Section(String(localized: "基本信息")) {
                            AuthoringTextField(title: "名称", value: field("name"))
                            LabeledContent(String(localized: "提示词标识"), value: prompt.id)
                            Toggle(String(localized: "启用"), isOn: $prompt.enabled)
                            AuthoringRolePicker(role: Binding(get: {
                                ChatMessage.Role(importedValue: prompt.fields?["role"])
                            }, set: { prompt.fields?["role"] = .string($0.rawValue) }))
                            if !prompt.isMarker {
                                AuthoringTextField(title: "提示词正文", value: field("content"), multipleLines: true)
                            }
                            if prompt.id == "main" || prompt.id == "jailbreak" {
                                Toggle(String(localized: "禁止角色卡覆盖"), isOn: Binding(get: {
                                    prompt.fields?["forbid_overrides"]?.boolValue ?? false
                                }, set: { prompt.fields?["forbid_overrides"] = .bool($0) }))
                            }
                        }
                        Section(String(localized: "注入设置")) {
                            if prompt.id != "chatHistory" {
                                let position = Binding(get: { prompt.fields?["injection_position"]?.intValue ?? 0 },
                                    set: { prompt.fields?["injection_position"] = .number(Double($0)) })
                                Picker(String(localized: "插入位置"), selection: position) {
                                    Text(String(localized: "按提示顺序")).tag(0)
                                    Text(String(localized: "插入聊天历史")).tag(1)
                                    if position.wrappedValue != 0, position.wrappedValue != 1 {
                                        Text(verbatim: String(position.wrappedValue)).tag(position.wrappedValue)
                                    }
                                }
                                if position.wrappedValue == 1 {
                                    AuthoringIntegerField(title: "注入深度", value: field("injection_depth"), minimum: 0)
                                    AuthoringIntegerField(title: "同层顺序", value: field("injection_order"), minimum: 0)
                                }
                            }
                            AuthoringTriggers(value: field("injection_trigger"))
                        }
                        Section {
                            Button(String(localized: "提示词 JSON"), systemImage: "curlybraces") { editingSource = true }
                        }
                    }
                    .sheet(isPresented: $editingSource) {
                        DeveloperRawJSONObjectEditor(title: String(localized: "提示词 JSON"), fields: prompt.fields ?? [:]) { fields in
                            guard fields["identifier"] == prompt.fields?["identifier"],
                                  fields["id"] == prompt.fields?["id"],
                                  fields["marker"] == prompt.fields?["marker"],
                                  fields["system_prompt"] == prompt.fields?["system_prompt"] else {
                                throw ContentEditingError.invalid(String(localized: "请保留提示词标识、系统项和占位符类型。"))
                            }
                            guard fields["content"] == nil || fields["content"]?.stringValue != nil else {
                                throw ContentEditingError.invalid(String(localized: "提示项的 content 必须为文本。"))
                            }
                            if let enabled = fields["enabled"], enabled != prompt.fields?["enabled"] {
                                guard let value = enabled.boolValue else {
                                    throw ContentEditingError.invalid(String(localized: "提示项的 enabled 必须为布尔值。"))
                                }
                                prompt.enabled = value
                            }
                            prompt.fields = fields
                        }
                    }
                } else { DeveloperAuthoringUnavailableView() }
            }
            .navigationTitle(String(localized: "编辑提示词"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        if store.isDeveloperMode, !store.isRecovering { onSave(prompt); dismiss() }
                    }
                    .disabled(!store.isDeveloperMode || store.isRecovering)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func field(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { prompt.fields?[key] }, set: { prompt.fields?[key] = $0 })
    }
}

private struct AuthoringDecimalField: View {
    let title: LocalizedStringKey
    @Binding var value: JSONValue?
    var minimum: Double? = nil
    var maximum: Double? = nil

    var body: some View {
        LabeledContent {
            TextField(String(localized: "默认"), value: Binding<Double?>(get: { value?.doubleValue }, set: { number in
                guard let number else { value = nil; return }
                guard number.isFinite else { return }
                value = .number(min(maximum ?? .greatestFiniteMagnitude, max(minimum ?? -.greatestFiniteMagnitude, number)))
            }), format: .number.grouping(.never).precision(.fractionLength(0...8)))
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(Text(title))
        } label: { Text(title) }
    }
}

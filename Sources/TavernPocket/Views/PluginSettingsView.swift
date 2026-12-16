import SwiftUI

struct PluginSettingsView: View {
    @Environment(AppStore.self) private var store
    let pluginID: UUID
    @State private var draft: [String: JSONValue] = [:]
    @State private var isLoaded = false
    @State private var message: String?
    private var plugin: InstalledPlugin? { store.pluginManager.plugins.first { $0.id == pluginID } }

    var body: some View {
        Form {
            if draft.isEmpty {
                Section { ContentUnavailableView(String(localized: "暂无设置"), systemImage: "slider.horizontal.3", description: Text(String(localized: "插件初始化后提供的设置会显示在这里。"))) }
            } else {
                Section(String(localized: "插件选项")) {
                    ForEach(draft.keys.sorted(), id: \.self) { key in
                        PluginSettingField(name: key, value: Binding(get: { draft[key] ?? .null }, set: { draft[key] = $0 }))
                    }
                }
            }
            Section {
                NavigationLink(String(localized: "高级设置")) { PluginSettingsSourceEditor(value: $draft) }
            } footer: {
                Text(String(localized: "设置由插件提供；更改在保存后交给插件使用。"))
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle(String(localized: "插件设置"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "保存")) {
                    store.pluginManager.statusMessage = nil
                    store.pluginManager.replaceSettings(draft, pluginID: pluginID)
                    message = store.pluginManager.statusMessage ?? String(localized: "设置已保存")
                }
            }
        }
        .onAppear {
            guard !isLoaded else { return }
            draft = plugin?.settings ?? [:]
            isLoaded = true
        }
    }
}

private struct PluginSettingField: View {
    let name: String
    @Binding var value: JSONValue
    var body: some View {
        switch value {
        case .bool(let flag):
            Toggle(name, isOn: Binding(get: { value.boolValue ?? flag }, set: { value = .bool($0) }))
        case .string:
            if name.localizedCaseInsensitiveContains("key") || name.localizedCaseInsensitiveContains("token") || name.localizedCaseInsensitiveContains("password") {
                SecureField(name, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
            } else {
                TextField(name, text: text, axis: .vertical).lineLimit(1...5)
            }
        case .number:
            LabeledContent(name) {
                TextField(name, value: Binding(get: { value.doubleValue ?? 0 }, set: { value = .number($0) }), format: .number)
                    .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
            }
        case .object(let object):
            DisclosureGroup(name) {
                ForEach(object.keys.sorted(), id: \.self) { key in
                    PluginSettingField(name: key, value: Binding(get: { value[key] ?? .null }, set: { updated in
                        var object = value.objectValue ?? [:]; object[key] = updated; value = .object(object)
                    }))
                }
            }
        case .array(let items):
            DisclosureGroup("\(name) · \(items.count)") {
                ForEach(items.indices, id: \.self) { index in
                    PluginSettingField(name: "\(index + 1)", value: Binding(get: {
                        let rows = value.arrayValue ?? []; return rows.indices.contains(index) ? rows[index] : .null
                    }, set: { updated in
                        var rows = value.arrayValue ?? []; guard rows.indices.contains(index) else { return }; rows[index] = updated; value = .array(rows)
                    }))
                }
            }
        case .null: LabeledContent(name, value: String(localized: "未设置"))
        }
    }
    private var text: Binding<String> { Binding(get: { value.stringValue ?? "" }, set: { value = .string($0) }) }
}

private struct PluginSettingsSourceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var value: [String: JSONValue]
    @State private var source: LongTextDraft
    @State private var error: String?

    init(value: Binding<[String: JSONValue]>) {
        _value = value
        _source = State(initialValue: LongTextDraft(JSONValue.object(value.wrappedValue).prettyPrintedString()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "完整配置")).font(.headline)
            LongTextEditor(draft: source, style: .caption1, monospaced: true, literalInput: true)
                .accessibilityLabel(String(localized: "完整配置"))
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .padding(.horizontal)
        .navigationTitle(String(localized: "高级设置"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "应用")) {
                    do {
                        guard let object = try JSONValue.decode(data: Data(source.committedText().utf8)).objectValue else { throw PluginError.unsupported(String(localized: "配置需要是 JSON 对象。")) }
                        value = object
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}

import SwiftUI

struct AppRuntimeSettingsView: View {
    @Environment(AppStore.self) private var store

    static var title: String {
        AppEdition.allowsAuthorCode ? String(localized: "聊天与脚本") : String(localized: "聊天与显示")
    }

    var body: some View {
        Form {
            outputSection
            Section {
                Toggle(String(localized: "启用聊天运行环境"), isOn: setting(\.enabled))
                if store.runtimeConfiguration.enabled {
                    Toggle(String(localized: "渲染 HTML"), isOn: setting(\.renderHTML))
                    Toggle(String(localized: "渲染 Markdown"), isOn: setting(\.renderMarkdown))
                    if AppEdition.allowsAuthorCode {
                        Toggle(String(localized: "运行 JS 脚本"), isOn: setting(\.runScripts))
                    }
                }
            } header: {
                Text(AppEdition.allowsAuthorCode ? String(localized: "交互内容") : String(localized: "显示设置"))
            }
            messageDisplaySection
            if AppEdition.allowsExternalResources { externalResourcesSection }
            Section(String(localized: "诊断")) {
                RuntimeLogsLink()
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var outputSection: some View {
        Section {
            Toggle(String(localized: "启用流式输出"), isOn: setting(\.streamingEnabled))
            Toggle(String(localized: "尽可能在后台运行"), isOn: setting(\.backgroundGenerationEnabled))
        } header: {
            Text(String(localized: "回复输出"))
        } footer: {
            Text(String(localized: "开启后，仅在模型回复尚未结束时申请后台运行时间，尽可能继续接收消息；回复结束后停止后台运行，实际持续时间由 iOS 决定。"))
        }
    }

    private var messageDisplaySection: some View {
        Section {
            Picker(String(localized: "显示消息数量"), selection: Binding(get: { store.runtimeConfiguration.transcriptMessageLimit }, set: { value in
                var settings = store.runtimeConfiguration
                settings.transcriptMessageLimit = value
                store.setRuntimeConfiguration(settings)
            })) {
                ForEach([20, 50, 100, 200, 500, 1000, 0], id: \.self) { value in
                    Text(value == 0 ? String(localized: "全部") : String(localized: "最近 \(value) 条")).tag(value)
                }
            }
            Picker(String(localized: "自动展开模型回复"), selection: Binding(get: {
                store.runtimeConfiguration.automaticExpandedMessageCount
            }, set: { value in
                var settings = store.runtimeConfiguration
                settings.automaticExpandedMessageCount = value
                store.setRuntimeConfiguration(settings)
            })) {
                ForEach(ChatMessageExpansionPolicy.supportedCounts, id: \.self) { count in
                    Text(String(localized: "最新 \(count) 条")).tag(count)
                }
            }
            Picker(String(localized: "缓存聊天数量"), selection: Binding(get: {
                store.runtimeConfiguration.cachedConversationCount
            }, set: { value in
                var settings = store.runtimeConfiguration
                settings.cachedConversationCount = value
                store.setRuntimeConfiguration(settings)
            })) {
                ForEach(ChatSessionCachePolicy.supportedCounts, id: \.self) { count in
                    Text(count, format: .number).tag(count)
                }
            }
        } header: {
            Text(String(localized: "消息显示"))
        }
    }

    private var externalResourcesSection: some View {
        Section(String(localized: "外部资源")) {
            Toggle(String(localized: "加载外部资源"), isOn: Binding(get: {
                store.runtimeConfiguration.allowExternalResources
            }, set: { enabled in
                if enabled { HelperExternalResourceConsent.shared.requestEnabling(store: store) }
                else {
                    var settings = store.runtimeConfiguration
                    settings.allowExternalResources = false
                    settings.hasExternalResourceDecision = true
                    store.setRuntimeConfiguration(settings)
                }
            }))
        }
    }

    private func setting(_ keyPath: WritableKeyPath<TavernHelperConfiguration, Bool>) -> Binding<Bool> {
        Binding(get: { store.runtimeConfiguration[keyPath: keyPath] }, set: { value in
            var settings = store.runtimeConfiguration
            settings[keyPath: keyPath] = value
            store.setRuntimeConfiguration(settings)
        })
    }


}

struct RuntimeLogsLink: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        NavigationLink { RuntimeLogsView() } label: {
            LabeledContent {
                Text(store.helperLogs.isEmpty ? String(localized: "无日志") : String(localized: "\(store.helperLogs.count) 条"))
                    .font(.subheadline).foregroundStyle(.secondary)
            } label: {
                Label(String(localized: "运行日志"), systemImage: "list.bullet.rectangle")
            }
        }
    }
}

private struct RuntimeLogsView: View {
    @State private var selection = LogExportSelection()
    @Environment(AppStore.self) private var store

    var body: some View {
        let logs = store.helperLogs.suffix(50)
        List {
            if logs.isEmpty {
                ContentUnavailableView(String(localized: "暂无运行日志"), systemImage: "list.bullet.rectangle")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(logs) { log in
                        let row = Text(verbatim: log.message).font(.caption.monospaced())
                        if selection.selecting {
                            LogSelectionRow(selection: $selection, id: log.id) { row }
                        } else {
                            row.textSelection(.enabled)
                                .swipeActions {
                                    Button(String(localized: "导出日志"), systemImage: "square.and.arrow.up") {
                                        selection.export = .runtime([log])
                                    }
                                    .tint(.accentColor)
                                }
                        }
                    }
                } footer: {
                    Text(String(localized: "显示最近 50 条日志。"))
                }
            }
        }
        .logExport($selection, visible: Set(logs.map(\.id))) { ids in
            .runtime(logs.filter { ids.contains($0.id) })
        }
        .navigationTitle(String(localized: "运行日志"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !selection.selecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "清除")) { store.helperLogs = [] }
                        .disabled(logs.isEmpty)
                }
            }
        }
    }
}

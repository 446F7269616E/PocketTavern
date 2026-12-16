import SwiftUI
import UIKit

struct PluginsView: View {
    @Environment(AppStore.self) private var store
    @State private var showingInstaller = false
    @State private var isVisible = false
    @State private var deletion: PluginDeletionRequest?

    private var manager: PluginManager { store.pluginManager }
    private var visiblePlugins: [InstalledPlugin] {
        AppEdition.allowsAuthorCode ? manager.plugins : manager.plugins.filter { !$0.regexRules.isEmpty }
    }

    var body: some View {
        List {
            if AppEdition.allowsAuthorCode {
                Section {
                    NavigationLink { ScriptRunnerView() } label: {
                        Label(String(localized: "脚本管理"), systemImage: "curlybraces.square")
                    }
                }
            }
            Section(String(localized: "已安装")) {
                if visiblePlugins.isEmpty {
                    if AppEdition.allowsAuthorCode {
                        LibraryEmptyStateView(title: String(localized: "还没有插件"), systemImage: "puzzlepiece.extension", description: String(localized: "从右上角添加脚本或插件。"))
                            .listRowBackground(Color.clear)
                    } else {
                        LibraryEmptyStateView(title: String(localized: "还没有正则规则"), systemImage: "text.magnifyingglass")
                            .listRowBackground(Color.clear)
                    }
                }
                ForEach(visiblePlugins) { plugin in
                    NavigationLink { PluginDetailView(pluginID: plugin.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: plugin.canEnable ? "puzzlepiece.extension.fill" : "shippingbox.fill")
                                .font(.title2).foregroundStyle(plugin.canEnable ? store.theme.accent : Color.secondary)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plugin.name).font(.headline).foregroundStyle(Color.primary)
                                if AppEdition.allowsAuthorCode {
                                    Text(plugin.compatibility.title).font(.caption).foregroundStyle(Color.secondary)
                                }
                            }
                            Spacer()
                            SelectionIndicator(isSelected: plugin.enabled)
                        }
                        .padding(.vertical, 5)
                    }
                    .accessibilityValue(plugin.enabled ? String(localized: "已启用") : String(localized: "未启用"))
                    .contextMenu {
                        if plugin.canEnable {
                            Button(plugin.enabled ? String(localized: "停用") : String(localized: "启用"),
                                   systemImage: plugin.enabled ? "pause" : "play") {
                                store.requestPluginEnabled(!plugin.enabled, plugin: plugin)
                            }
                        }
                        Button(String(localized: "移到回收站"), systemImage: "trash", role: .destructive) {
                            deletion = PluginDeletionRequest(plugin)
                        }
                        .disabled(manager.isInstalling)
                    }
                }
            }
        }
        .navigationTitle(AppEdition.allowsAuthorCode ? String(localized: "插件") : String(localized: "正则"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingInstaller = true
                } label: {
                    Label(AppEdition.allowsAuthorCode ? String(localized: "通过 URL 导入") : String(localized: "导入正则"), systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .disabled(manager.isInstalling)
            }
        }
        .alert(String(localized: "插件操作失败"), isPresented: errorBinding) {
            Button(String(localized: "好"), role: .cancel) { manager.lastErrorMessage = nil }
        } message: { Text(manager.lastErrorMessage ?? "") }
        .modifier(PluginDeletionConfirmation(request: $deletion))
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        #if POCKET_TAVERN_APP_STORE
        .modifier(ResourceFileImporter(isPresented: $showingInstaller, kind: .plugins))
        #else
        .sheet(isPresented: $showingInstaller) { PluginURLImportSheet() }
        #endif
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { isVisible && !showingInstaller && manager.lastErrorMessage != nil },
                set: { if !$0 && isVisible && !showingInstaller { manager.lastErrorMessage = nil } })
    }
}

#if !POCKET_TAVERN_APP_STORE
struct PluginURLImportSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sourceURL = ""
    @State private var downloadTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var importedPlugin: InstalledPlugin?
    @FocusState private var isSourceFocused: Bool

    private var manager: PluginManager { store.pluginManager }
    private var canImport: Bool {
        downloadTask == nil && !manager.isInstalling && !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "资源 URL"), text: $sourceURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isSourceFocused)
                        .submitLabel(.go)
                        .onSubmit(startImport)
                        .disabled(downloadTask != nil)
                    Button(String(localized: "下载并导入"), action: startImport)
                        .disabled(!canImport)
                }
                if downloadTask != nil {
                    Section(String(localized: "正在下载")) {
                        if let progress = manager.progress { PluginDownloadStatus(progress: progress) }
                        else { ProgressView() }
                        Button(String(localized: "取消下载"), role: .cancel) { downloadTask?.cancel() }
                    }
                }
                if let errorMessage {
                    Section { Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
            }
            .navigationTitle(String(localized: "通过 URL 导入"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } } }
            .alert(String(localized: "启用已导入的内容？"), isPresented: isConfirmingActivation, presenting: importedPlugin) { plugin in
                Button(String(localized: "暂不启用"), role: .cancel) { dismiss() }
                Button(String(localized: "启用")) {
                    store.setPluginEnabled(true, plugin: plugin, authorizingExecution: true)
                    finishImport()
                }
            } message: { plugin in
                Text(plugin.requiresExecutionAuthorization ? "\(plugin.name)\n\n\(plugin.executionPermissionDisclosure)" : plugin.name)
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.medium, .large] : [.medium])
        .presentationDragIndicator(.visible)
        .onDisappear { downloadTask?.cancel() }
    }

    private var isConfirmingActivation: Binding<Bool> {
        Binding(get: { importedPlugin != nil }, set: { if !$0 { importedPlugin = nil } })
    }

    private func startImport() {
        guard canImport else { return }
        let address = sourceURL
        isSourceFocused = false
        errorMessage = nil
        downloadTask = Task {
            defer { downloadTask = nil }
            let previousRevision = manager.presentationRevision
            let plugin = await manager.install(sourceURL: address)
            if manager.presentationRevision != previousRevision { store.migrateScriptVariableScopes() }
            guard !Task.isCancelled else { return }
            if let plugin, plugin.canEnable {
                importedPlugin = plugin
            } else {
                finishImport()
            }
        }
    }

    private func finishImport() {
        if let message = manager.lastErrorMessage {
            errorMessage = message
            manager.lastErrorMessage = nil
        } else {
            dismiss()
        }
    }
}
#endif

private struct PluginDownloadStatus: View {
    let progress: PluginDownloadProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(progress.message).font(.subheadline)
            if let fraction = progress.fraction { ProgressView(value: fraction) }
            else { ProgressView() }
            if progress.totalFiles > 0 {
                Text(String(localized: "\(progress.completedFiles) / \(progress.totalFiles) 个文件"))
                    .font(.caption).foregroundStyle(Color.secondary)
            }
        }
    }
}

private struct PluginDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var updateTask: Task<Void, Never>?
    @State private var selectedContent: ItemContent?
    @State private var isVisible = false
    @State private var deletion: PluginDeletionRequest?
    let pluginID: UUID

    private var manager: PluginManager { store.pluginManager }
    private var plugin: InstalledPlugin? { manager.plugins.first { $0.id == pluginID } }

    var body: some View {
        List {
            if let plugin {
                Section {
                    Toggle(AppEdition.allowsAuthorCode ? String(localized: "启用插件") : String(localized: "启用规则"), isOn: Binding(get: { self.plugin?.enabled ?? false }, set: { enabled in
                        store.requestPluginEnabled(enabled, plugin: plugin)
                    }))
                    .disabled(!plugin.canEnable)
                    if AppEdition.allowsAuthorCode { LabeledContent(String(localized: "适配"), value: plugin.compatibility.title) }
                    if AppEdition.allowsAuthorCode, let manifest = plugin.manifest {
                        LabeledContent(String(localized: "版本"), value: manifest.version)
                        LabeledContent(String(localized: "作者"), value: manifest.author)
                        if let javascript = manifest.javascript { LabeledContent("JS", value: javascript) }
                        if let stylesheet = manifest.stylesheet { LabeledContent("CSS", value: stylesheet) }
                        if !manifest.requires.isEmpty { LabeledContent(String(localized: "服务依赖"), value: manifest.requires.joined(separator: "、")) }
                        if !manifest.dependencies.isEmpty { LabeledContent(String(localized: "扩展依赖"), value: manifest.dependencies.joined(separator: "、")) }
                    }
                    if let version = plugin.versionReference { Text(version).font(.caption).foregroundStyle(Color.secondary) }
                    if let revision = plugin.revision {
                        LabeledContent(String(localized: "来源版本"), value: String(revision.prefix(12))).font(.caption.monospaced())
                    }
                } footer: {
                    if AppEdition.allowsAuthorCode, plugin.compatibility == .nativeExtension {
                        Text(String(localized: "开启后处理聊天事件和自定义 Slash 命令。原生扩展桥支持同步数据逻辑；不支持浏览器界面和后台网络。"))
                    } else if AppEdition.allowsAuthorCode, plugin.compatibility == .nativeData {
                        Text(String(localized: "正则随聊天处理；已启用脚本通过 App 自带运行环境随聊天加载，脚本开关可单独管理。"))
                    } else if AppEdition.allowsAuthorCode, plugin.compatibility == .legacyBrowserArchive {
                        Text(String(localized: "插件快照独立保存。App 的 HTML 和脚本运行环境可直接使用，在“聊天与脚本”中设置。"))
                    }
                }
                if plugin.canEnable, plugin.requiresExecutionAuthorization {
                    Section(String(localized: "插件权限")) { Text(plugin.executionPermissionDisclosure) }
                }
                if !plugin.issues.isEmpty {
                    Section(String(localized: "兼容性说明")) {
                        ForEach(Array(plugin.issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue).font(.footnote).foregroundStyle(Color.secondary)
                        }
                    }
                }
                if AppEdition.allowsAuthorCode, plugin.compatibility == .nativeExtension {
                    Section { NavigationLink(String(localized: "插件设置")) { PluginSettingsView(pluginID: plugin.id) } }
                }
                if AppEdition.allowsAuthorCode && (plugin.moduleSource != nil || plugin.manifest != nil) {
                    Section(String(localized: "内容")) {
                        if plugin.moduleSource != nil {
                            Button(String(localized: "插件源代码")) {
                                selectedContent = store.itemContent(.pluginModule(plugin.id), title: plugin.name)
                            }
                        }
                        if plugin.manifest != nil {
                            Button(String(localized: "插件清单")) {
                                selectedContent = store.itemContent(.pluginManifest(plugin.id), title: String(localized: "插件清单"))
                            }
                        }
                    }
                }
                if AppEdition.allowsAuthorCode, !plugin.scripts.isEmpty {
                    Section(String(localized: "脚本")) {
                        NavigationLink(String(localized: "管理脚本与运行界面")) { ScriptRunnerView() }
                        ForEach(plugin.scripts) { script in
                            let scriptID = "plugin:\(plugin.id.uuidString):\(script.id)"
                            HStack(spacing: 12) {
                                Button {
                                    selectedContent = store.itemContent(.pluginScript(pluginID: plugin.id, scriptID: script.id, raw: false), title: script.name)
                                } label: {
                                    Text(script.name).foregroundStyle(Color.primary)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityHint(String(localized: "查看脚本内容"))
                                Toggle(script.name, isOn: Binding(
                                    get: { plugin.enabled && (store.state.scriptEnabledOverrides[scriptID] ?? script.enabled) },
                                    set: { store.requestScriptEnabled($0, entryID: scriptID) }
                                ))
                                .labelsHidden()
                                .disabled(!plugin.canEnable || store.state.hiddenScriptIDs.contains(scriptID))
                            }
                        }
                    }
                }
                if !plugin.regexRules.isEmpty {
                    Section(String(localized: "正则")) {
                        ForEach(plugin.regexRules) { rule in
                            let ruleID = "plugin:\(plugin.id.uuidString):\(rule.id)"
                            HStack(spacing: 12) {
                                Button {
                                    selectedContent = store.itemContent(.pluginRegex(pluginID: plugin.id, ruleID: rule.id), title: rule.name)
                                } label: {
                                    Text(rule.name).foregroundStyle(Color.primary)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityHint(String(localized: "查看正则内容"))
                                Toggle(rule.name, isOn: Binding(
                                    get: { plugin.enabled && (store.state.regexEnabledOverrides[ruleID] ?? rule.enabled) },
                                    set: { store.setRegexEnabled(ruleID, enabled: $0) }
                                )).labelsHidden().disabled(!plugin.enabled || !plugin.canEnable)
                            }
                        }
                    }
                }
                if AppEdition.allowsAuthorCode, let address = plugin.repositoryURL, let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil {
                    Section {
                        Link(destination: url) { Label(String(localized: "查看来源"), systemImage: "arrow.up.right.square") }
                        Button(String(localized: "检查更新")) { startUpdate(plugin) }
                            .disabled(manager.isInstalling)
                    }
                }
                if updateTask != nil, let progress = manager.progress {
                    Section {
                        PluginDownloadStatus(progress: progress)
                        Button(String(localized: "取消下载"), role: .cancel) { updateTask?.cancel() }
                    }
                }
                Section {
                    Button(String(localized: "移到回收站"), role: .destructive) {
                        deletion = PluginDeletionRequest(plugin)
                    }.disabled(manager.isInstalling)
                }
            } else { LibraryEmptyStateView(title: String(localized: "插件已删除"), systemImage: "puzzlepiece.extension") }
        }
        .navigationTitle(plugin?.name ?? String(localized: "插件"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
        .alert(String(localized: "插件操作失败"), isPresented: Binding(
            get: { isVisible && manager.lastErrorMessage != nil },
            set: { if !$0 && isVisible { manager.lastErrorMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { manager.lastErrorMessage = nil }
        } message: { Text(manager.lastErrorMessage ?? "") }
        .modifier(PluginDeletionConfirmation(request: $deletion) { dismiss() })
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func startUpdate(_ plugin: InstalledPlugin) {
        guard updateTask == nil, !manager.isInstalling else { return }
        updateTask = Task {
            defer { updateTask = nil }
            await manager.update(plugin)
        }
    }
}

private extension InstalledPlugin {
    var executionPermissionDisclosure: String {
        if scripts.isEmpty {
            return String(localized: "读取并修改本应用当前会话、变量和此插件设置，监听聊天事件，提供 Slash 命令。")
        }
        return String(localized: "读取和修改本应用开放的聊天、角色、预设、世界书与变量，运行界面和命令。生成请求、外部资源及文件分享按各自的应用授权或系统确认处理。")
    }
}

extension AppStore {
    func requestPluginEnabled(_ enabled: Bool, plugin: InstalledPlugin) {
        guard enabled, plugin.requiresExecutionAuthorization else {
            setPluginEnabled(enabled, plugin: plugin)
            return
        }
        confirmPluginExecution(plugin) { [weak self] in
            self?.setPluginEnabled(true, plugin: plugin, authorizingExecution: true)
        }
    }

    func requestScriptEnabled(_ enabled: Bool, entryID: String) {
        guard enabled, let pluginID = managedScripts.first(where: { $0.id == entryID })?.pluginID,
              let plugin = pluginManager.plugins.first(where: { $0.id == pluginID }),
              !plugin.enabled, plugin.canEnable, plugin.requiresExecutionAuthorization else {
            setScriptEnabled(enabled, entryID: entryID)
            return
        }
        confirmPluginExecution(plugin) { [weak self] in
            self?.setScriptEnabled(true, entryID: entryID, authorizedPlugin: plugin)
        }
    }

    private func confirmPluginExecution(_ plugin: InstalledPlugin, onConfirm: @escaping @MainActor () -> Void) {
        let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap { $0.keyWindow?.rootViewController }.first
        guard var presenter = root else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed else { return }
        let alert = UIAlertController(title: String(localized: "允许“\(plugin.name)”运行？"),
                                      message: plugin.executionPermissionDisclosure, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "暂不启用"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "启用"), style: .default) { _ in onConfirm() })
        presenter.present(alert, animated: true)
    }
}

private struct PluginDeletionRequest {
    let id: UUID
    let name: String

    init(_ plugin: InstalledPlugin) {
        id = plugin.id
        name = plugin.name
    }
}

private struct PluginDeletionConfirmation: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var request: PluginDeletionRequest?
    var onRemoved: () -> Void = {}

    func body(content: Content) -> some View {
        content.alert(String(localized: "将插件移到回收站？"), isPresented: isPresented, presenting: request) { request in
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "移到回收站"), role: .destructive) { removePlugin(id: request.id) }
        } message: { request in
            Text(request.name)
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { request != nil }, set: { if !$0 { request = nil } })
    }

    private func removePlugin(id: UUID) {
        let manager = store.pluginManager
        guard !store.isRecovering, !store.isClearingRecycleBin,
              let plugin = manager.plugins.first(where: { $0.id == id }) else { return }
        manager.remove(plugin)
        if !manager.plugins.contains(where: { $0.id == id }) { onRemoved() }
    }
}

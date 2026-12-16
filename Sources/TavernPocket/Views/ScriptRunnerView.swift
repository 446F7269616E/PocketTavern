import SwiftUI

struct ScriptRunnerView: View {
    @Environment(AppStore.self) private var store
    @State private var showingImporter = false
    @State private var query = ""
    @State private var isSearchPresented = false

    var body: some View {
        let catalogue = store.managedScripts
        let visibleScripts = ScriptLibraryCatalogue.filtered(catalogue, removed: false, query: query)
        List {
            if !store.runtimeConfiguration.enabled || !store.runtimeConfiguration.runScripts {
                Section {
                    Label(String(localized: "脚本运行已关闭"), systemImage: "pause.circle").foregroundStyle(Color.secondary)
                } footer: {
                    Text(String(localized: "可以继续管理脚本，在“聊天与脚本”中开启运行后生效。"))
                }
            }
            Section {
                Button { showingImporter = true } label: { Label(String(localized: "通过 URL 导入"), systemImage: "square.and.arrow.down") }
                    .disabled(store.pluginManager.isInstalling)
                NavigationLink {
                    RemovedScriptLibraryView()
                } label: {
                    Label(String(localized: "已移除脚本"), systemImage: "trash")
                }
                .badge(catalogue.filter(\.isRemoved).count)
            }
            if visibleScripts.isEmpty {
                LibraryEmptyStateView(title: String(localized: "没有脚本"), systemImage: "curlybraces.square",
                                      description: query.isEmpty ? String(localized: "导入脚本，或导入包含脚本的角色卡、预设和设置。") : String(localized: "没有匹配的脚本。"))
                    .listRowBackground(Color.clear)
            }
            ScriptLibrarySections(entries: visibleScripts, removed: false, query: query)
            if let message = store.statusMessage {
                Section { Text(message).font(.footnote).foregroundStyle(Color.secondary).textSelection(.enabled) }
            }
        }
        .navigationTitle(String(localized: "脚本管理"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CollapsibleSearchPresentation(isPresented: $isSearchPresented, hasQuery: !query.isEmpty))
        .searchable(text: $query, isPresented: $isSearchPresented,
                    placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "名称或来源"))
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: isSearchPresented) { if !isSearchPresented { query = "" } }
        #if !POCKET_TAVERN_APP_STORE
        .sheet(isPresented: $showingImporter) { PluginURLImportSheet() }
        #endif
    }

}

/// Active and removed libraries use the same stable source grouping and search.
private enum ScriptLibraryCatalogue {
    static func filtered(_ entries: [ManagedTavernScript], removed: Bool, query: String) -> [ManagedTavernScript] {
        entries.filter {
            $0.isRemoved == removed && (query.isEmpty || $0.script.name.localizedStandardContains(query)
                || $0.sourceName.localizedStandardContains(query))
        }
    }

    static func groups(_ entries: [ManagedTavernScript]) -> [ScriptLibraryGroup] {
        var groups: [ScriptLibraryGroup] = []
        for scope in ScriptScope.allCases {
            var positions: [String: Int] = [:]
            for entry in entries where entry.script.scope == scope {
                // Source UUIDs keep identically named cards/presets separate.
                let key = scope == .global ? scope.rawValue
                    : entry.id.split(separator: ":", maxSplits: 2).prefix(2).joined(separator: ":")
                if let index = positions[key] { groups[index].entries.append(entry) }
                else {
                    positions[key] = groups.count
                    let prefix = scope == .character ? String(localized: "角色 · ") : String(localized: "预设 · ")
                    let title = entry.sourceName.hasPrefix(prefix) ? String(entry.sourceName.dropFirst(prefix.count)) : entry.sourceName
                    groups.append(ScriptLibraryGroup(id: key, title: scope == .global ? String(localized: "全局与插件") : title,
                                                     scope: scope, entries: [entry]))
                }
            }
        }
        return groups
    }
}

private struct ScriptLibraryGroup: Identifiable {
    let id: String
    let title: String
    let scope: ScriptScope
    var entries: [ManagedTavernScript]
}

private struct ScriptLibrarySections: View {
    let entries: [ManagedTavernScript]
    let removed: Bool
    let query: String

    var body: some View {
        let groups = ScriptLibraryCatalogue.groups(entries)
        ForEach([ScriptScope.character, .preset], id: \.rawValue) { scope in
            let sources = groups.filter { $0.scope == scope }
            if !sources.isEmpty {
                Section(scope == .character ? String(localized: "角色卡") : String(localized: "预设")) {
                    ForEach(sources) { group in
                        NavigationLink {
                            SourceScriptListView(sourceID: group.id, sourceName: group.title, scope: scope,
                                                 removed: removed, initialQuery: query)
                        } label: {
                            HStack(spacing: 12) {
                                Label(group.title, systemImage: scope == .character ? "person.crop.rectangle" : "slider.horizontal.3")
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                Text("\(group.entries.count)").foregroundStyle(Color.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        ForEach(groups.filter { $0.scope == .global }) { group in
            Section(group.title) {
                ForEach(group.entries) { ManagedScriptRow(entry: $0) }
            }
        }
    }
}

private struct RemovedScriptLibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var isSearchPresented = false

    var body: some View {
        let entries = ScriptLibraryCatalogue.filtered(store.managedScripts, removed: true, query: query)
        List {
            if entries.isEmpty {
                LibraryEmptyStateView(title: String(localized: "没有已移除脚本"), systemImage: "trash",
                                      description: query.isEmpty ? String(localized: "移除的脚本会显示在这里，可按来源查看并恢复。") : String(localized: "没有匹配的脚本。"))
                    .listRowBackground(Color.clear)
            }
            ScriptLibrarySections(entries: entries, removed: true, query: query)
        }
        .navigationTitle(String(localized: "已移除脚本"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CollapsibleSearchPresentation(isPresented: $isSearchPresented, hasQuery: !query.isEmpty))
        .searchable(text: $query, isPresented: $isSearchPresented,
                    placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "名称或来源"))
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: isSearchPresented) { if !isSearchPresented { query = "" } }
    }
}

private struct SourceScriptListView: View {
    @Environment(AppStore.self) private var store
    let sourceID: String
    let sourceName: String
    let scope: ScriptScope
    let removed: Bool
    @State private var query: String
    @State private var isSearchPresented = false

    init(sourceID: String, sourceName: String, scope: ScriptScope, removed: Bool, initialQuery: String) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.scope = scope
        self.removed = removed
        _query = State(initialValue: initialQuery)
    }

    private var entries: [ManagedTavernScript] {
        ScriptLibraryCatalogue.filtered(store.managedScripts, removed: removed, query: query).filter {
            $0.script.scope == scope && $0.id.hasPrefix(sourceID + ":")
        }
    }

    var body: some View {
        let visibleEntries = entries
        List {
            if visibleEntries.isEmpty {
                LibraryEmptyStateView(title: removed ? String(localized: "没有已移除脚本") : String(localized: "没有脚本"), systemImage: "curlybraces.square",
                                      description: query.isEmpty ? String(localized: "此来源下没有对应的脚本。") : String(localized: "没有匹配的脚本。"))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(visibleEntries) { ManagedScriptRow(entry: $0) }
                }
            }
        }
        .navigationTitle(sourceName)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CollapsibleSearchPresentation(isPresented: $isSearchPresented, hasQuery: !query.isEmpty))
        .searchable(text: $query, isPresented: $isSearchPresented,
                    placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "脚本名称"))
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: isSearchPresented) { if !isSearchPresented { query = "" } }
    }
}

/// Shared by the flat scopes and each source's second-level script list.
private struct ManagedScriptRow: View {
    @Environment(AppStore.self) private var store
    let entry: ManagedTavernScript
    @State private var selectedContent: ItemContent?
    @State private var showingManagement = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                selectedContent = store.itemContent(.script(entryID: entry.id, raw: false), title: entry.script.name)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.script.name).foregroundStyle(Color.primary)
                    Text(entry.sourceName).font(.caption).foregroundStyle(Color.secondary)
                    Text(entry.status).font(.caption).foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(String(localized: "查看脚本内容"))
            Toggle(entry.script.name, isOn: Binding(
                get: { entry.isEnabled },
                set: { store.requestScriptEnabled($0, entryID: entry.id) }
            ))
            .labelsHidden()
            .disabled(entry.isRemoved)
            Button { showingManagement = true } label: {
                Image(systemName: "ellipsis.circle").font(.body).frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "管理脚本：\(entry.script.name)"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if entry.isRemoved {
                restoreAction.tint(.green)
            } else {
                removeAction
                enabledAction.tint(store.theme.accent)
            }
        }
        .contextMenu {
            if entry.isRemoved {
                restoreAction
            } else {
                enabledAction
                removeAction
            }
        }
        .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
        .sheet(isPresented: $showingManagement) { ScriptManagementSheet(entryID: entry.id) }
    }

    private var restoreAction: some View {
        Button(String(localized: "恢复"), systemImage: "arrow.uturn.backward") { store.restoreScript(entryID: entry.id) }
    }

    private var enabledAction: some View {
        Button(entry.isEnabled ? String(localized: "停用") : String(localized: "启用"),
               systemImage: entry.isEnabled ? "pause" : "play") {
            store.requestScriptEnabled(!entry.isEnabled, entryID: entry.id)
        }
    }

    private var removeAction: some View {
        Button(String(localized: "移除"), systemImage: "trash", role: .destructive) { store.removeScript(entryID: entry.id) }
    }
}

private struct ScriptManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entryID: String

    var body: some View {
        NavigationStack {
            ScriptDetailView(entryID: entryID)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } }
                }
        }
    }
}

/// Every native launcher uses the same managed-frame host as background
/// execution. Parent-document UI and author event callbacks keep their realms.
struct ScriptRuntimePage: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: ScriptWindowSession.Presentation
    @State private var selectedScriptID: String
    @State private var claimedScriptID: String?
    @State private var height: CGFloat = 300
    @State private var hasVisibleContent = false
    @State private var windowWaitExpired = false
    @State private var runtimeErrors: [String: String] = [:]
    @State private var resourceFailureCount = 0
    @State private var resourceLoadProgress: HelperResourceLoadProgress?
    @State private var reloadID = UUID()
    @State private var userSelectedScript = false
    @State private var hasShownWindow = false
    @State private var browserController = ScriptWindowBrowserController()
    @State private var isSaving = false
    @State private var saveFailed = false
    @State private var showingUnsavedExit = false

    init(request: ScriptWindowSession.Presentation) {
        self.request = request
        _selectedScriptID = State(initialValue: request.initialScriptID ?? "")
    }

    private var selectedScript: TavernScript? { request.scripts.first { $0.id == selectedScriptID } }
    private var availableIDs: Set<String> {
        Set(ScriptWindowSession.availableScripts(store: store, context: request.context).map(\.id))
    }
    private var runtimeScripts: [TavernScript] {
        guard let selectedScript else { return [] }
        let source = ScriptWindowSession.sourceIdentifier(for: selectedScript.id)
        return ScriptWindowSession.availableScripts(store: store, context: request.context).filter {
            ScriptWindowSession.sourceIdentifier(for: $0.id) == source
        }
    }
    private var sourceDocumentID: String { ScriptWindowSession.sourceIdentifier(for: selectedScriptID) }
    private var runtimeError: String? {
        // Companion errors remain recorded for their own page in the picker.
        runtimeErrors[selectedScriptID] ?? runtimeErrors["$host:\(sourceDocumentID)"]
    }
    private var windowPriorities: [String: Int] {
        store.scriptWindowPriorities(in: request.scripts, runtimeID: request.context.conversationID)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let script = selectedScript, availableIDs.contains(script.id) {
                    let documentSource = ScriptWindowSession.sourceIdentifier(for: script.id)
                    let documentReloadID = reloadID
                    ScriptRuntimeBrowserView(browser: HelperBrowserView(store: store, context: request.context, source: "",
                                      mode: "scriptOverlay", scripts: runtimeScripts, height: $height,
                                      presentedScriptIDs: [script.id],
                                      scriptWindowController: browserController,
                                      onScriptWindowContentChange: {
                                          guard sourceDocumentID == documentSource, selectedScriptID == script.id,
                                                reloadID == documentReloadID else { return }
                                          hasVisibleContent = $0
                                          if $0, windowPriorities[selectedScriptID] == 0 { hasShownWindow = true }
                                      },
                                      onRuntimeError: { scriptID, message in
                                          guard sourceDocumentID == documentSource, reloadID == documentReloadID else { return }
                                          let key = scriptID ?? "$host:\(documentSource)"
                                          if runtimeErrors[key] != message { runtimeErrors[key] = message }
                                      },
                                      onResourceFailureCountChange: { count in
                                          guard sourceDocumentID == documentSource, reloadID == documentReloadID else { return }
                                          resourceFailureCount = count
                                      },
                                      onResourceLoadProgressChange: { progress in
                                          guard sourceDocumentID == documentSource, reloadID == documentReloadID else { return }
                                          resourceLoadProgress = progress
                                      }, resourceCacheScope: request.resourceScope))
                        // Source changes create separate parent documents. A
                        // preset cannot leave unattributed DOM in a card page.
                        .id(documentSource)
                        .allowsHitTesting(!isSaving)
                        .overlay {
                            if !hasVisibleContent {
                                VStack(spacing: 12) {
                                    if runtimeError == nil && !windowWaitExpired { ProgressView() }
                                    Image(systemName: runtimeError == nil ? "macwindow" : "exclamationmark.triangle")
                                        .font(.title2).foregroundStyle(.secondary)
                                    Text(runtimeError == nil ? (windowWaitExpired ? String(localized: "脚本尚未显示窗口") : String(localized: "正在准备脚本界面")) : String(localized: "脚本运行遇到问题"))
                                        .font(.headline)
                                    Text(runtimeError ?? (hasResourceLoadingProblem
                                        ? String(localized: "部分外部资源暂未加载成功，页面会继续等待；也可重新加载。")
                                        : String(localized: "可从左侧切换其他脚本。依赖外部资源的脚本需完成资源授权与加载。")))
                                        .font(.footnote).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                    if windowWaitExpired || runtimeError != nil || hasResourceLoadingProblem {
                                        Button(String(localized: "重新加载")) { reloadCurrentPage() }
                                            .disabled(isSaving)
                                    }
                                }
                                .padding(24)
                                .frame(maxWidth: 420)
                            }
                        }
                } else if selectedScriptID.isEmpty {
                    ContentUnavailableView(request.preferredScope == .character ? String(localized: "角色卡没有可用悬浮窗") : String(localized: "此来源没有可用悬浮窗"),
                                           systemImage: "macwindow",
                                           description: Text(String(localized: "可从左上角切换到其他来源。预设窗口仅在明确选择后显示。")))
                } else {
                    ContentUnavailableView(String(localized: "脚本已不可用"), systemImage: "curlybraces",
                                           description: Text(String(localized: "此脚本可能已停用，或原来的运行来源已切换。")))
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { resourceProgressHeader }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if hasResourceLoadingProblem || (hasVisibleContent && runtimeError != nil) {
                    VStack(alignment: .leading, spacing: 8) {
                        if hasVisibleContent, let runtimeError {
                            Label(runtimeError, systemImage: "exclamationmark.triangle")
                        }
                        if let message = resourceLoadingProblem {
                            Label(message, systemImage: "exclamationmark.triangle")
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial)
                    .allowsHitTesting(false)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker(String(localized: "切换悬浮窗"), selection: Binding(get: { selectedScriptID }, set: { selectScript($0) })) {
                            if request.initialScriptID == nil {
                                Text(sourceTitle(request.preferredScope)).tag("")
                            }
                            ForEach([ScriptScope.character, .preset, .global], id: \.rawValue) { scope in
                                let scripts = request.scripts.filter { ScriptWindowSession.sourceScope(for: $0) == scope }
                                if !scripts.isEmpty {
                                    Section(sourceTitle(scope)) {
                                        ForEach(scripts) { script in
                                            Text(request.scriptLabels[script.id] ?? script.name).tag(script.id)
                                                .disabled(!availableIDs.contains(script.id))
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(selectedScript.map { sourceTitle(ScriptWindowSession.sourceScope(for: $0)) }
                                 ?? sourceTitle(request.preferredScope))
                                .lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(.thinMaterial, in: Capsule())
                    }
                    .disabled(isSaving)
                    .accessibilityLabel(String(localized: "切换悬浮窗"))
                    .accessibilityValue(selectedScript?.name ?? sourceTitle(request.preferredScope))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "刷新"), systemImage: "arrow.clockwise") { reloadCurrentPage() }
                        .disabled(isSaving || selectedScript == nil || !availableIDs.contains(selectedScriptID))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if saveFailed { showingUnsavedExit = true }
                        else { saveAndClose() }
                    } label: {
                        if isSaving { ProgressView().controlSize(.small) }
                        else { Label(String(localized: "退出"), systemImage: "xmark") }
                    }
                    .disabled(isSaving)
                    .accessibilityLabel(isSaving ? String(localized: "正在保存") : String(localized: "退出悬浮窗"))
                }
            }
        }
        // A swipe cannot destroy a debounced settings write before its receipt.
        // Exit performs that flush; a failed save offers an explicit discard.
        .interactiveDismissDisabled(true)
        .confirmationDialog(String(localized: "脚本设置尚未保存成功"), isPresented: $showingUnsavedExit, titleVisibility: .visible) {
            Button(String(localized: "重试保存并退出")) { saveFailed = false; saveAndClose() }
            Button(String(localized: "直接退出"), role: .destructive) { dismiss() }
            Button(String(localized: "继续编辑"), role: .cancel) {}
        }
        .onAppear {
            if let script = selectedScript, availableIDs.contains(script.id) { claim(scriptID: script.id) }
        }
        .task(id: "\(selectedScriptID):\(reloadID)") {
            do { try await Task.sleep(for: .seconds(12)) }
            catch { return }
            guard !Task.isCancelled else { return }
            windowWaitExpired = true
        }
        .onChange(of: availableIDs) { _, values in
            if !selectedScriptID.isEmpty, !values.contains(selectedScriptID) { dismiss() }
        }
        .onChange(of: sourceDocumentID) { _, source in
            resourceFailureCount = 0
            resourceLoadProgress = nil
            runtimeErrors["$host:\(source)"] = nil
            for script in runtimeScripts { runtimeErrors[script.id] = nil }
        }
        .onChange(of: windowPriorities) { _, priorities in
            guard !userSelectedScript, !hasShownWindow else { return }
            if hasVisibleContent, priorities[selectedScriptID] == 0 {
                hasShownWindow = true
                return
            }
            let scope = request.preferredScope
            let candidates = request.scripts.filter {
                ScriptWindowSession.sourceScope(for: $0) == scope && availableIDs.contains($0.id)
            }
            guard let script = candidates.min(by: { (priorities[$0.id] ?? 3) < (priorities[$1.id] ?? 3) }),
                  (priorities[script.id] ?? 3) < (priorities[selectedScriptID] ?? 3) else { return }
            selectScript(script.id, userInitiated: false)
        }
        .onDisappear { releaseClaim() }
    }

    private var hasResourceLoadingProblem: Bool {
        (resourceLoadProgress?.failedCount ?? resourceFailureCount) > 0
            || (resourceLoadProgress?.stalledCount ?? 0) > 0
    }

    private var resourceLoadingProblem: String? {
        guard hasResourceLoadingProblem else { return nil }
        if (resourceLoadProgress?.stalledCount ?? 0) > 0 {
            if (resourceLoadProgress?.failedCount ?? resourceFailureCount) > 0 {
                return String(localized: "部分外部资源加载失败或长时间未完成，界面可能无法完整显示。")
            }
            return String(localized: "部分外部资源长时间未完成，界面可能无法完整显示。")
        }
        return String(localized: "部分外部资源加载失败，界面可能无法完整显示。")
    }

    @ViewBuilder private var resourceProgressHeader: some View {
        if selectedScript != nil, availableIDs.contains(selectedScriptID) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if resourceLoadProgress == nil || resourceLoadProgress?.isLoading == true {
                        ProgressView().controlSize(.mini)
                    }
                    Text(String(localized: "外部资源"))
                    Spacer(minLength: 8)
                    if let progress = resourceLoadProgress, progress.totalCount > 0 {
                        Text(String(localized: "已完成 \(progress.loadedCount) / 已发现 \(progress.totalCount)"))
                            .monospacedDigit()
                    } else if resourceLoadProgress == nil {
                        Text(String(localized: "正在准备"))
                    } else if resourceLoadProgress?.isLoading == true {
                        Text(String(localized: "正在加载"))
                    } else {
                        Text(String(localized: "暂未发现外部资源"))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let fraction = resourceLoadProgress?.fractionCompleted {
                    ProgressView(value: fraction).accessibilityLabel(String(localized: "外部资源加载进度"))
                }
                if resourceLoadProgress?.isDiscoveryLimited == true {
                    Text(String(localized: "仅统计已发现的资源"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    private func sourceTitle(_ scope: ScriptScope) -> String {
        switch scope {
        case .character: String(localized: "角色卡悬浮窗")
        case .preset: String(localized: "预设悬浮窗")
        case .global: String(localized: "全局及插件脚本")
        }
    }

    private func selectScript(_ id: String, userInitiated: Bool = true) {
        guard !isSaving else { return }
        let isEmptySource = id.isEmpty && request.initialScriptID == nil
        guard isEmptySource || (request.scripts.contains(where: { $0.id == id }) && availableIDs.contains(id)) else { return }
        if userInitiated { userSelectedScript = true }
        guard id != selectedScriptID else { return }
        if userInitiated {
            isSaving = true
            Task { @MainActor in
                defer { isSaving = false }
                do {
                    let documentSource = sourceDocumentID
                    try await browserController.flushPendingWrites()
                    guard sourceDocumentID == documentSource,
                          isEmptySource || availableIDs.contains(id) else {
                        throw HelperBridgeError.unavailable(String(localized: "脚本来源已切换，请重新选择。"))
                    }
                    applySelection(id, isEmptySource: isEmptySource)
                } catch { reportSaveFailure(error) }
            }
        } else { applySelection(id, isEmptySource: isEmptySource) }
    }

    private func applySelection(_ id: String, isEmptySource: Bool) {
        // Preserve a source's synchronous libraries, but move to a new parent
        // document only after its explicit writes have been acknowledged.
        if isEmptySource { releaseClaim() }
        else { claim(scriptID: id) }
        hasVisibleContent = false
        windowWaitExpired = false
        saveFailed = false
        selectedScriptID = id
    }

    private func saveAndClose() {
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await browserController.flushPendingWrites()
                dismiss()
            } catch {
                reportSaveFailure(error)
                showingUnsavedExit = true
            }
        }
    }

    private func reloadCurrentPage() {
        guard !isSaving else { return }
        isSaving = true
        let source = sourceDocumentID
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await browserController.reloadAfterSaving()
                guard sourceDocumentID == source else { return }
                runtimeErrors["$host:\(source)"] = nil
                for script in runtimeScripts { runtimeErrors[script.id] = nil }
                resourceFailureCount = 0
                resourceLoadProgress = nil
                hasVisibleContent = false
                windowWaitExpired = false
                saveFailed = false
                reloadID = UUID()
            } catch { reportSaveFailure(error) }
        }
    }

    private func reportSaveFailure(_ error: Error) {
        saveFailed = true
        runtimeErrors["$host:\(sourceDocumentID)"] = String(localized: "未能保存脚本设置，请重试或关闭。")
        store.appendHelperLog(error.localizedDescription)
    }

    private func claim(scriptID: String) {
        claimedScriptID = scriptID
        if store.manualScriptID != scriptID || store.manualScriptConversationID != request.context.conversationID {
            store.setManualScriptPresentation(scriptID: scriptID, conversationID: request.context.conversationID)
        }
    }

    private func releaseClaim() {
        guard let capturedScriptID = claimedScriptID,
              store.manualScriptID == capturedScriptID,
              store.manualScriptConversationID == request.context.conversationID else { return }
        store.setManualScriptPresentation(scriptID: nil, conversationID: request.context.conversationID)
        claimedScriptID = nil
    }
}

private struct ScriptDetailView: View {
    @Environment(AppStore.self) private var store
    @State private var presentation: ScriptWindowSession.Presentation?
    let entryID: String

    private var entry: ManagedTavernScript? { store.managedScripts.first { $0.id == entryID } }
    private var runtimeEnabled: Bool { store.runtimeConfiguration.enabled && store.runtimeConfiguration.runScripts }
    private var runtimeContext: HelperRuntimeContext? {
        if entry?.script.scope == .preset, let presetID = store.selectedPresetID,
           entryID.hasPrefix("preset:\(presetID.uuidString):") {
            return .init(conversationID: presetID, presetID: presetID)
        }
        return store.selectedConversation.map { .init(conversationID: $0.id) }
    }

    var body: some View {
        List {
            if let entry {
                Section {
                    Toggle(String(localized: "启用脚本"), isOn: Binding(get: { self.entry?.isEnabled ?? false }, set: {
                        store.requestScriptEnabled($0, entryID: entryID)
                    }))
                    .disabled(entry.isRemoved)
                    LabeledContent(String(localized: "来源"), value: entry.sourceName)
                    LabeledContent(String(localized: "状态"), value: entry.status)
                    if !entry.script.info.isEmpty { Text(entry.script.info).font(.subheadline).textSelection(.enabled) }
                }
                Section {
                    Button {
                        guard let context = runtimeContext else { return }
                        presentation = ScriptWindowSession.prepareRequest(store: store, context: context, scripts: [entry.script], title: entry.script.name)
                    } label: {
                        Label(String(localized: "打开运行界面"), systemImage: "play.circle.fill")
                    }
                    .disabled(!entry.canRun || !runtimeEnabled || runtimeContext == nil)
                } footer: {
                    Text(runDescription(entry))
                }
                Section {
                    NavigationLink(String(localized: "查看 JavaScript")) { ItemContentDestination(reference: .script(entryID: entry.id, raw: false), title: entry.script.name) }
                    NavigationLink(String(localized: "查看原始数据")) { ItemContentDestination(reference: .script(entryID: entry.id, raw: true), title: String(localized: "原始脚本数据")) }
                }
                Section {
                    if entry.isRemoved {
                        Button(String(localized: "恢复到脚本库"), systemImage: "arrow.uturn.backward") { store.restoreScript(entryID: entryID) }
                    } else {
                        Button(String(localized: "移除脚本"), systemImage: "trash", role: .destructive) { store.removeScript(entryID: entryID) }
                    }
                } footer: {
                    Text(String(localized: "移除后停止自动运行，可在脚本管理的“已移除脚本”中恢复。"))
                }
            } else {
                LibraryEmptyStateView(title: String(localized: "脚本不存在"), systemImage: "curlybraces")
            }
        }
        .navigationTitle(entry?.script.name ?? String(localized: "脚本"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $presentation) { request in
            ScriptRuntimePage(request: request)
        }
    }

    private func runDescription(_ entry: ManagedTavernScript) -> String {
        if !runtimeEnabled { return String(localized: "在“聊天与脚本”中开启运行环境与脚本运行后，可以打开此脚本。") }
        if !entry.isCurrentSource { return String(localized: "请先选择对应角色或预设，再运行此脚本。") }
        if !entry.isSourceEnabled { return String(localized: "启用脚本时会同时开启它的来源插件。") }
        if runtimeContext == nil { return String(localized: "请先打开一个角色聊天。") }
        return String(localized: "已启用脚本会随聊天自动加载。打开运行界面时，同一来源的配套脚本转入独立前台页面；其他来源保持后台运行，切换后才显示其界面。")
    }
}


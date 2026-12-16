import SwiftUI

struct APIProfileEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    private let isNewProfile: Bool
    private let opensAtConsent: Bool
    @State private var profile: APIProfile
    @State private var preset: APIServicePreset
    @State private var apiKey = ""
    @State private var keyIsMasked = false
    @State private var connection = APIConnectionManager()
    @State private var requestTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showingModels = false
    @State private var usesDraftConnection = false
    @State private var acceptedConnectionInputs: APIConnectionInputs?
    @State private var consentPreviewID: UUID?

    init(profile: APIProfile? = nil, opensAtConsent: Bool = false) {
        self.opensAtConsent = opensAtConsent
        isNewProfile = profile == nil
        let profile = profile ?? APIProfile()
        var value = profile
        let service: APIServicePreset = profile.endpoint.isEmpty ? .gpt : .matching(profile)
        if profile.endpoint.isEmpty {
            value.provider = service.provider
            value.endpoint = service.endpoint
        }
        let defaultName = Self.defaultName(service: service, endpoint: value.endpoint)
        if value.name.trimmingCharacters(in: .whitespacesAndNewlines) == defaultName { value.name = "" }
        _profile = State(initialValue: value)
        _preset = State(initialValue: service)
    }

    private var connectionState: APIConnectionState {
        usesDraftConnection ? connection.state(for: profile.id) : store.connections.state(for: profile.id)
    }
    private var connectionInputs: APIConnectionInputs {
        APIConnectionInputs(profile: profile, apiKey: apiKey)
    }
    private var busy: Bool { connectionState.status == .connecting }
    private var catalogMode: APIModelCatalogMode { profile.compatibilitySettings.modelCatalog }
    private var defaultConnectionName: String { Self.defaultName(service: preset, endpoint: profile.endpoint) }
    private var modelRecipient: ModelServiceRecipient? { try? ModelServiceRecipient(profile: profile) }
    private var modelConsent: ModelServiceConsent { .shared }
    private var editorIsActive: Bool {
        !store.isRecovering && consentPreviewID.map(modelConsent.hasPreview) == true
    }
    private var canConnect: Bool {
        editorIsActive && !busy && profile.hasConnectionInputs(apiKey: apiKey)
            && (!catalogMode.requestsCatalog
                || modelRecipient.map { modelConsent.isAllowed($0, previewID: previewScope(for: $0)) } == true)
    }
    private var canSave: Bool {
        editorIsActive && !busy && !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if opensAtConsent { consentSection }
                serviceSection
                Section {
                    APIKeyField(title: String(localized: "API Key"), text: $apiKey,
                                masked: keyIsMasked, showsClearButton: true)
                        .disabled(!profile.requiresAPIKey)
                } header: {
                    Text(String(localized: "密钥"))
                }
                if catalogMode.requestsCatalog {
                    if !opensAtConsent { consentSection }
                    connectionSection
                    modelSection
                } else {
                    modelSection
                    connectionSection
                    if !opensAtConsent { consentSection }
                }
                compatibilitySection
                if let errorMessage {
                    Section { Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
            }
            .navigationTitle(String(localized: "API 连接"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消"), action: close) }
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "保存"), action: save).disabled(!canSave) }
            }
            .sheet(isPresented: $showingModels) {
                NavigationStack {
                    APIModelSelectionView(models: connectionState.models, selectedModelID: profile.model) {
                        profile.model = $0
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "完成")) { showingModels = false }
                        }
                    }
                }
            }
            .onAppear(perform: loadStoredConnection)
            .onChange(of: apiKey) { if apiKey.isEmpty { keyIsMasked = false } }
            .onChange(of: connectionState.status) { _, status in
                if status.isConnected && !apiKey.isEmpty && acceptedConnectionInputs == connectionInputs {
                    keyIsMasked = true
                }
            }
            .onChange(of: preset) { _, service in
                invalidate()
                profile.name = ""
                profile.provider = service.provider
                profile.endpoint = service.endpoint
                profile.model = ""
                profile.reasoning = nil
                profile.compatibility = nil
                apiKey = ""
            }
            .onChange(of: profile.provider) { profile.reasoning = nil }
            .onChange(of: connectionInputs) { _, inputs in
                guard acceptedConnectionInputs != nil, acceptedConnectionInputs != inputs else { return }
                acceptedConnectionInputs = inputs
                invalidate()
            }
            .onChange(of: profile.model) {
                useDraftConnection()
                profile.modelThinking = connectionState.models.first { $0.id == profile.model }?.thinking
            }
            .onChange(of: modelRecipient) { _, recipient in
                if let consentPreviewID { modelConsent.keepPreviewGrant(consentPreviewID, matching: recipient) }
            }
            .onChange(of: editorIsActive) { if !editorIsActive { requestTask?.cancel() } }
            .onDisappear(perform: endPreview)
        }
    }

    @ViewBuilder private var consentSection: some View {
        if let modelRecipient {
            ModelServiceConsentSection(recipient: modelRecipient, isAllowed: consentBinding(for: modelRecipient))
                .disabled(!editorIsActive)
        }
    }

    private var serviceSection: some View {
        Section {
            Picker(String(localized: "服务商"), selection: $preset) {
                ForEach(APIServicePreset.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "名称")).font(.subheadline.weight(.medium))
                TextField(String(localized: "名称"), text: $profile.name, prompt: Text(defaultConnectionName).foregroundStyle(.secondary))
                    .accessibilityLabel(String(localized: "名称"))
            }
            .padding(.vertical, 4)
            if preset == .custom {
                Picker(String(localized: "API 格式"), selection: $profile.provider) {
                    ForEach(APIProvider.allCases) { Text($0.title).tag($0) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "API 链接")).font(.subheadline.weight(.medium))
                TextField("https://…", text: $profile.endpoint, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...4)
                    .accessibilityLabel(String(localized: "API 链接"))
                Text(String(localized: "连接失败时可尝试在末尾加上 /v1"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } header: {
            Text(String(localized: "服务"))
        }
    }

    private var connectionSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "circle.fill")
                    .font(.body)
                    .imageScale(.small)
                    .foregroundStyle(connectionState.status.isConnected ? Color.green : connectionState.status == .manualConfigured ? Color.orange : Color.red)
                    .accessibilityHidden(true)
                Text(connectionState.status.title)
                    .foregroundStyle(connectionStatusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            APIConnectionActionRow(isConnecting: busy, canConnect: canConnect,
                                   mode: catalogMode,
                                   connect: connect, cancel: cancelConnection)
            if let detail = connectionState.status.detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "连接状态"))
        }
    }

    private var connectionStatusColor: Color {
        if case .failed = connectionState.status { return .red }
        return connectionState.status.isConnected ? .primary : .secondary
    }

    private var modelSection: some View {
        Section {
            if catalogMode.requestsCatalog && !connectionState.models.isEmpty {
                Button { showingModels = true } label: {
                    HStack {
                        Text(String(localized: "从列表选择")).foregroundStyle(.primary)
                        Spacer()
                        Text(String(localized: "\(connectionState.models.count) 个模型")).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 28)
                }
            }
            TextField(String(localized: "模型 ID"), text: $profile.model, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...3)
        } header: {
            Text(String(localized: "模型"))
        }
    }

    private func compatibilityBinding<Value>(_ path: WritableKeyPath<APICompatibilitySettings, Value>) -> Binding<Value> {
        Binding(get: { profile.compatibilitySettings[keyPath: path] }, set: { value in
            var settings = profile.compatibilitySettings
            settings[keyPath: path] = value
            profile.compatibility = settings == APICompatibilitySettings() ? nil : settings
        })
    }

    private var compatibilitySection: some View {
        Section {
            DisclosureGroup(String(localized: "兼容性设置")) {
                Picker(String(localized: "认证方式"), selection: compatibilityBinding(\.authentication)) {
                    ForEach(APIAuthenticationMode.allCases) { Text($0.title).tag($0) }
                }
                if profile.compatibilitySettings.authentication == .apiKeyHeader {
                    TextField(String(localized: "密钥请求头名称"), text: compatibilityBinding(\.apiKeyHeaderName))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Picker(String(localized: "模型目录"), selection: compatibilityBinding(\.modelCatalog)) {
                    ForEach(APIModelCatalogMode.allCases) { Text($0.title).tag($0) }
                }
                if profile.provider == .openAICompatible {
                    Picker(String(localized: "输出上限字段"), selection: compatibilityBinding(\.outputTokenField)) {
                        ForEach(APIOutputTokenField.allCases) { Text($0.title).tag($0) }
                    }
                }
                if profile.provider == .gemini {
                    Picker(String(localized: "Gemini 思考参数"), selection: compatibilityBinding(\.geminiThinkingParameter)) {
                        ForEach(APIGeminiThinkingParameter.allCases) { Text($0.title).tag($0) }
                    }
                }
                Picker(String(localized: "消息后处理"), selection: compatibilityBinding(\.promptProcessing)) {
                    ForEach(APIPromptProcessing.allCases) { Text($0.title).tag($0) }
                }
                Toggle(String(localized: "省略采样参数"), isOn: compatibilityBinding(\.omitSamplingParameters))
                Text(String(localized: "手动配置仅在本机检查。发送前请开启模型服务授权。消息后处理会改变提示词结构，请按服务文档调整。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        guard canSave, let consentPreviewID else { return }
        do {
            var savedProfile = profile
            savedProfile.name = savedProfile.name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? defaultConnectionName
            savedProfile.name = store.uniqueProfileName(savedProfile.name, excluding: savedProfile.id)
            savedProfile.reasoning = nil
            let recipient = try ModelServiceRecipient(profile: savedProfile)
            savedProfile.model = savedProfile.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let checkedState = acceptedConnectionInputs == connectionInputs ? connectionState : APIConnectionState()
            if let model = checkedState.models.first(where: { $0.id == savedProfile.model }) {
                savedProfile.modelThinking = model.thinking
            } else if savedProfile.modelThinking?.modelID != savedProfile.model {
                savedProfile.modelThinking = nil
            }
            // Keep the entered resource URL: an explicit /chat/completions at
            // the server root must not turn into the default /v1 after saving.
            savedProfile.endpoint = savedProfile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let savedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if store.state.profiles.first(where: { $0.id == profile.id }) == savedProfile,
               store.apiKey(for: savedProfile) == savedKey {
                if usesDraftConnection { store.connections.mergeResults(checkedState, for: profile.id) }
                close()
            } else if store.upsertProfile(savedProfile, apiKey: savedKey) {
                if modelConsent.isAllowed(recipient, previewID: consentPreviewID) {
                    modelConsent.setAllowed(true, for: recipient)
                }
                store.connections.adopt(checkedState, for: profile.id)
                close()
            } else { errorMessage = store.statusMessage }
        } catch { errorMessage = error.localizedDescription }
    }

    private static func defaultName(service: APIServicePreset, endpoint: String) -> String {
        if service != .custom { return service.title }
        return URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.nonEmpty ?? String(localized: "自定义连接")
    }

    private func loadStoredConnection() {
        guard acceptedConnectionInputs == nil, !store.isRecovering,
              isNewProfile || store.state.profiles.contains(where: { $0.id == profile.id }) else { return }
        consentPreviewID = modelConsent.beginPreview(profileID: profile.id)
        let key = store.apiKey(for: profile)
        keyIsMasked = !key.isEmpty
        apiKey = key
        acceptedConnectionInputs = APIConnectionInputs(profile: profile, apiKey: key)
    }

    private func endPreview() {
        requestTask?.cancel()
        if let consentPreviewID { modelConsent.endPreview(consentPreviewID) }
    }

    private func close() {
        endPreview()
        dismiss()
    }

    private func useDraftConnection() {
        guard !usesDraftConnection else { return }
        connection.adopt(store.connections.settledState(for: profile.id), for: profile.id)
        usesDraftConnection = true
    }

    private func invalidate() {
        requestTask?.cancel()
        usesDraftConnection = true
        connection.invalidate(profile.id)
        profile.modelThinking = nil
        errorMessage = nil
    }

    private func cancelConnection() {
        if usesDraftConnection { requestTask?.cancel() }
        else { store.connections.cancelConnection(profile.id) }
    }

    private func previewScope(for recipient: ModelServiceRecipient) -> UUID? {
        let saved = store.state.profiles.first { $0.id == recipient.profileID }
        let savedRecipient = saved.flatMap { try? ModelServiceRecipient(profile: $0) }
        return savedRecipient == recipient ? nil : consentPreviewID
    }

    private func consentBinding(for recipient: ModelServiceRecipient) -> Binding<Bool> {
        Binding(get: { modelConsent.isAllowed(recipient, previewID: previewScope(for: recipient)) }, set: { allowed in
            guard editorIsActive, recipient == modelRecipient else { return }
            let scope = previewScope(for: recipient)
            modelConsent.setAllowed(allowed, for: recipient, previewID: scope)
            if !allowed {
                if scope == nil { store.connections.invalidate(profile.id) }
                invalidate()
            }
        })
    }

    private func connect() {
        guard canConnect else { return }
        requestTask?.cancel()
        errorMessage = nil
        useDraftConnection()
        let draft = profile
        let key = apiKey
        let scope = modelRecipient.flatMap(previewScope)
        requestTask = Task { await connection.connect(profile: draft, apiKey: key, previewID: scope) }
    }
}

private struct APIConnectionInputs: Equatable {
    let provider: APIProvider
    let endpoint: String
    let apiKey: String
    let authentication: APIAuthenticationMode
    let apiKeyHeaderName: String
    let modelCatalog: APIModelCatalogMode

    init(profile: APIProfile, apiKey: String) {
        provider = profile.provider
        endpoint = profile.endpoint
        self.apiKey = apiKey
        authentication = profile.compatibilitySettings.authentication
        apiKeyHeaderName = authentication == .apiKeyHeader ? profile.compatibilitySettings.apiKeyHeaderName : ""
        modelCatalog = profile.compatibilitySettings.modelCatalog
    }
}

/// A native full-row action for settings and compact connection controls.
/// Networking and cancellation stay with the owning feature.
struct APIConnectionActionRow: View {
    let isConnecting: Bool
    var canConnect = true
    let mode: APIModelCatalogMode
    let connect: () -> Void
    let cancel: () -> Void

    var body: some View {
        Button {
            if isConnecting { cancel() }
            else { connect() }
        } label: {
            HStack(spacing: 12) {
                Text(isConnecting ? String(localized: "取消连接") : mode.checkTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
            }
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.automatic)
        .disabled(!isConnecting && !canConnect)
        .accessibilityValue(isConnecting ? String(localized: "连接中…") : "")
        .accessibilityHint(isConnecting ? "" : mode.checkHint)
    }
}

struct APIConnectionStatusLabel: View {
    let status: APIConnectionStatus

    var body: some View {
        HStack(spacing: 6) {
            APIConnectionIndicator(status: status)
            Text(status.title)
        }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "API 连接"))
            .accessibilityValue(status.title)
    }
}

struct APIConnectionIndicator: View {
    let status: APIConnectionStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.isConnected ? Color.green : status == .manualConfigured ? Color.orange : Color.red)
                .frame(width: 13, height: 13)
            if status == .connecting {
                ProgressView().controlSize(.mini)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The same native, searchable list serves API editing and chat switching.
/// Large server catalogs are kept out of toolbar menus and instantiated lazily.
struct APIModelSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    let models: [APIModel]
    let selectedModelID: String
    let onSelect: (String) -> Void
    @State private var searchText = ""

    private var filteredModels: [APIModel] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return models }
        return models.filter { $0.id.localizedStandardContains(query) || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        let visibleModels = filteredModels
        List(visibleModels) { model in
            Button {
                onSelect(model.id)
                dismiss()
            } label: {
                SelectionRowLabel(isSelected: model.id == selectedModelID) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).foregroundStyle(Color.primary)
                        if model.name != model.id {
                            Text(model.id).font(.caption).foregroundStyle(Color.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .selectionRowHighlight(isSelected: model.id == selectedModelID)
        }
        .overlay {
            if visibleModels.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: String(localized: "搜索模型名称或 ID"))
        .navigationTitle(String(localized: "选择模型"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

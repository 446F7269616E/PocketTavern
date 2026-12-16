import SwiftUI

struct ChatConnectionButton: View {
    @Environment(AppStore.self) private var store
    let action: () -> Void

    var body: some View {
        let profile = store.selectedProfile
        let status = profile.map { store.connections.state(for: $0.id).status } ?? .unknown
        Button(action: action) {
            HStack(spacing: 6) {
                APIConnectionIndicator(status: status)
                Text(profile.map { $0.model.isEmpty ? $0.name : $0.model } ?? String(localized: "未配置 API"))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "API 连接与模型切换"))
        .accessibilityValue(profile.map { "\($0.name)，\($0.model)，\(status.title)" } ?? String(localized: "未配置 API"))
    }

}

struct ChatConnectionPopover: View {
    @Environment(AppStore.self) private var store
    @Binding var connectionTask: Task<Void, Never>?
    @State private var destination: Destination?
    @State private var consentRequest: ModelServiceRecipient?
    @State private var showingModelConsent = false
    @ScaledMetric(relativeTo: .body) private var actionHeight = 32.0

    private enum Destination: Identifiable {
        case models(APIProfile)
        case settings(APIProfile, opensAtConsent: Bool)

        var id: UUID {
            switch self {
            case let .models(profile), let .settings(profile, _): profile.id
            }
        }
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            connectionControls.fixedSize(horizontal: false, vertical: true)
            ScrollView { connectionControls }
        }
        .padding(16)
        .frame(idealWidth: 300, maxWidth: 340)
        .alert(String(localized: "允许向模型服务发送数据？"), isPresented: $showingModelConsent, presenting: consentRequest) { recipient in
            Button(String(localized: "允许并连接")) { authorizeAndConnect(recipient) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { recipient in
            Text(verbatim: recipient.displayName + "\n\n" + ModelServiceConsentSection.disclosure)
        }
        .sheet(item: $destination) { item in
            switch item {
            case let .settings(profile, opensAtConsent):
                APIProfileEditor(profile: profile, opensAtConsent: opensAtConsent)
            case let .models(profile):
                NavigationStack {
                    APIModelSelectionView(
                        models: store.connections.state(for: profile.id).models,
                        selectedModelID: store.state.profiles.first(where: { $0.id == profile.id })?.model ?? profile.model
                    ) { store.selectModel($0, profileID: profile.id) }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "取消")) { destination = nil }
                        }
                    }
                }
            }
        }
    }

    private var connectionControls: some View {
        let profile = store.selectedProfile
        let connection = profile.map { store.connections.state(for: $0.id) } ?? APIConnectionState()
        return VStack(alignment: .leading, spacing: 12) {
            Menu {
                ForEach(store.state.profiles) { candidate in
                    Button { store.selectProfile(candidate.id) } label: {
                        SelectionMenuLabel(title: candidate.name, isSelected: profile?.id == candidate.id)
                    }
                }
            } label: {
                HStack {
                    Text(profile?.name ?? String(localized: "未配置 API")).lineLimit(1).foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .frame(minHeight: 44)
            }
            .disabled(store.state.profiles.isEmpty)
            .accessibilityLabel(String(localized: "切换 API 连接，\(profile?.name ?? String(localized: "未配置 API"))"))
            if let profile {
                let mode = profile.compatibilitySettings.modelCatalog
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "当前模型")).font(.caption)
                    Text(profile.model.isEmpty ? String(localized: "未选择模型") : profile.model)
                        .font(.body.weight(.medium))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !mode.requestsCatalog {
                        APIConnectionStatusLabel(status: connection.status)
                    }
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if connection.status == .connecting {
                        connectionTask?.cancel()
                        store.connections.cancelConnection(profile.id)
                    } else { requestConnection(profile) }
                } label: {
                    HStack(spacing: 8) {
                        if connection.status == .connecting { ProgressView().tint(.white) }
                        Label(connection.status == .connecting ? String(localized: "取消连接") : mode.checkTitle,
                              systemImage: mode.requestsCatalog ? "network" : "checkmark.circle")
                    }
                    .frame(maxWidth: .infinity, minHeight: actionHeight)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityValue(connection.status.title)
                .accessibilityHint(connection.status == .connecting ? "" : mode.checkHint)
                if mode.requestsCatalog {
                    Button { destination = .models(profile) } label: {
                        Label(String(localized: "切换模型"), systemImage: "cpu")
                            .frame(maxWidth: .infinity, minHeight: actionHeight)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(connection.models.isEmpty)
                } else {
                    let needsConsent = connection.status.satisfiesConnectionCheck(for: mode)
                        && (try? ModelServiceRecipient(profile: profile)).map(ModelServiceConsent.shared.isAllowed) == false
                    Button {
                        destination = .settings(profile, opensAtConsent: needsConsent)
                    } label: {
                        Label(needsConsent ? String(localized: "设置发送授权") : String(localized: "编辑连接"),
                              systemImage: needsConsent ? "lock.shield" : "pencil")
                            .frame(maxWidth: .infinity, minHeight: actionHeight)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .disabled(store.isRecovering)
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .controlSize(.regular)
    }

    private func requestConnection(_ profile: APIProfile) {
        guard !store.isRecovering, store.selectedProfile == profile else { return }
        if profile.compatibilitySettings.modelCatalog.requestsCatalog,
           let recipient = try? ModelServiceRecipient(profile: profile), !ModelServiceConsent.shared.isAllowed(recipient) {
            consentRequest = recipient
            showingModelConsent = true
        } else { connect(profile) }
    }

    private func authorizeAndConnect(_ recipient: ModelServiceRecipient) {
        guard !store.isRecovering, let profile = store.selectedProfile,
              profile.compatibilitySettings.modelCatalog.requestsCatalog,
              (try? ModelServiceRecipient(profile: profile)) == recipient else { return }
        ModelServiceConsent.shared.setAllowed(true, for: recipient)
        connect(profile)
    }

    private func connect(_ profile: APIProfile) {
        connectionTask?.cancel()
        let key = store.apiKey(for: profile)
        connectionTask = Task { await store.connections.connect(profile: profile, apiKey: key) }
    }
}

extension AppStore {
    func selectModel(_ modelID: String, profileID: UUID) {
        guard connections.state(for: profileID).models.contains(where: { $0.id == modelID }),
              let index = state.profiles.firstIndex(where: { $0.id == profileID }),
              state.profiles[index].model != modelID else { return }
        state.profiles[index].model = modelID
        state.profiles[index].modelThinking = connections.state(for: profileID).models.first { $0.id == modelID }?.thinking
        persist()
    }
}

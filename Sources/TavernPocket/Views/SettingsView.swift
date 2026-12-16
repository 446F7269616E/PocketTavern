import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale

    var body: some View {
        Form {
            Section(String(localized: "连接与身份")) {
                NavigationLink { APIConnectionsSettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "API 连接"), systemImage: "network", tint: .blue) {
                        HStack(spacing: 6) {
                            if let profile = store.selectedProfile {
                                Text(profile.name)
                                APIConnectionIndicator(status: store.connections.state(for: profile.id).status)
                            } else {
                                Text(String(localized: "未添加"))
                            }
                        }
                    }
                }
                .accessibilityValue(connectionSummary)
                NavigationLink { PersonaLibrarySettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "人设卡"), systemImage: "person.text.rectangle", tint: .purple) {
                        Text(store.selectedPersona?.name ?? String(localized: "未使用"))
                    }
                }
            }
            Section(String(localized: "聊天体验")) {
                NavigationLink { ThemeSettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "外观与主题"), systemImage: "paintpalette", tint: .indigo)
                }
                NavigationLink { AppRuntimeSettingsView() } label: {
                    SettingsRowLabel(title: AppRuntimeSettingsView.title, systemImage: "text.bubble", tint: .teal)
                }
                NavigationLink { ChatToolsSettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "聊天快捷工具"), systemImage: "switch.2", tint: .orange)
                }
                NavigationLink { SpeechPlaybackSettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "文字转语音"), systemImage: "speaker.wave.2", tint: .pink, showsBetaBadge: true)
                }
            }
            Section(String(localized: "应用")) {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    SettingsRowLabel(title: String(localized: "应用语言"), systemImage: "globe", tint: .blue) {
                        HStack(spacing: 6) {
                            Text(locale.localizedString(forIdentifier: AppLocalization.languageTag) ?? AppLocalization.languageTag)
                            Image(systemName: "arrow.up.forward")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.plain)
                NavigationLink { RecycleBinView() } label: {
                    SettingsRowLabel(title: String(localized: "回收站"), systemImage: "trash", tint: .gray)
                }
                NavigationLink { AboutView() } label: {
                    SettingsRowLabel(title: String(localized: "关于"), systemImage: "info.circle", tint: .gray) {
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                            Text(version)
                        }
                    }
                }
            }
            Section(String(localized: "高级")) {
                NavigationLink { DeveloperSettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "开发者选项"), systemImage: "doc.badge.gearshape", tint: .gray) {
                        Text(store.isDeveloperMode ? String(localized: "已开启") : String(localized: "已关闭"))
                    }
                }
                #if !POCKET_TAVERN_APP_STORE
                if store.isDeveloperMode {
                    NavigationLink { DebugSettingsView() } label: {
                        SettingsRowLabel(title: String(localized: "调试设置"), systemImage: "ladybug", tint: .orange)
                    }
                }
                #endif
                NavigationLink { RecoverySettingsView() } label: {
                    SettingsRowLabel(title: String(localized: "数据管理"), systemImage: "externaldrive", tint: .green)
                }
            }
        }
        .formStyle(.grouped)
        .environment(\.defaultMinListRowHeight, 44)
        .navigationTitle(String(localized: "设置"))
        .navigationBarTitleDisplayMode(.large)
    }

    private var connectionSummary: String {
        guard let profile = store.selectedProfile else { return String(localized: "尚未添加 API 连接") }
        return String(localized: "\(profile.name)，\(store.connections.state(for: profile.id).status.title)")
    }
}

/// A single native row treatment keeps icons and values aligned. Accessibility
/// text sizes stack the value under its label instead of truncating either one.
private struct SettingsRowLabel<Summary: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 28
    let title: String
    let systemImage: String
    let tint: Color
    let showsBetaBadge: Bool
    private let summary: Summary

    init(title: String, systemImage: String, tint: Color, showsBetaBadge: Bool = false, @ViewBuilder summary: () -> Summary) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.showsBetaBadge = showsBetaBadge
        self.summary = summary()
    }

    init(title: String, systemImage: String, tint: Color, showsBetaBadge: Bool = false) where Summary == EmptyView {
        self.init(title: title, systemImage: systemImage, tint: tint, showsBetaBadge: showsBetaBadge) { EmptyView() }
    }

    var body: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: iconSide * 0.54, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: iconSide, height: iconSide)
                .background(tint, in: RoundedRectangle(cornerRadius: iconSide * 0.22))
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    rowTitle
                    summary.foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LabeledContent {
                    summary.foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                } label: {
                    rowTitle.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var rowTitle: some View {
        if showsBetaBadge {
            BetaFeatureLabel(title: title)
        } else {
            Text(title).foregroundStyle(.primary)
        }
    }
}

private struct BetaFeatureLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.primary)
            Text(verbatim: "Beta")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DeveloperSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { store.isDeveloperMode }, set: { store.setDeveloperMode($0) })) {
                    Label(String(localized: "开发者模式"), systemImage: "doc.badge.gearshape")
                }
            } footer: {
                Text(String(localized: "开启后允许编辑现有角色卡、预设和世界书。"))
            }
            if store.isDeveloperMode {
                Section {
                    Toggle(isOn: Binding(get: { store.isAdvancedDeveloperMode }, set: { store.setAdvancedDeveloperMode($0) })) {
                        BetaFeatureLabel(title: String(localized: "允许创建自定义内容"))
                    }
                }
                Section {
                    NavigationLink {
                        DeveloperWorldBookLibraryView()
                    } label: {
                        Label(String(localized: "世界书库"), systemImage: "books.vertical")
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { store.isGenerationLoggingEnabled }, set: { store.setGenerationLoggingEnabled($0) })) {
                    Label(ChatQuickTool.generationLogs.title, systemImage: ChatQuickTool.generationLogs.systemImage)
                }
                RuntimeLogsLink()
            }
        }
        .navigationTitle(String(localized: "开发者选项"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Keep connection management at its own navigation level, with the same shared
/// selection, editor and connection state as the chat and existing settings.
private struct APIConnectionsSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var isAddingProfile = false
    @State private var editingProfile: APIProfile?

    var body: some View {
        Form {
            connectionsSection
        }
        .navigationTitle(String(localized: "API 连接"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isAddingProfile) { APIProfileEditor().presentationDetents([.medium, .large]) }
        .sheet(item: $editingProfile) { APIProfileEditor(profile: $0).presentationDetents([.medium, .large]) }
    }

    private var connectionsSection: some View {
        Section {
            if store.state.profiles.isEmpty {
                Label(String(localized: "添加一个连接，开始聊天"), systemImage: "network")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.state.profiles) { profile in
                EditableSelectionRow(
                    title: profile.name,
                    isSelected: store.selectedProfile?.id == profile.id,
                    select: { store.selectProfile(profile.id) },
                    edit: { editingProfile = profile },
                    delete: { store.deleteProfile(profile) }
                ) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.name).foregroundStyle(Color.primary)
                        Text(profile.model.isEmpty ? profile.provider.title : profile.model)
                            .font(.caption).foregroundStyle(Color.secondary)
                        APIConnectionStatusLabel(status: store.connections.state(for: profile.id).status)
                    }
                }
            }
            Button(String(localized: "添加 API 连接"), systemImage: "plus.circle.fill") { isAddingProfile = true }
        }
    }
}

/// Persona management has its own navigation level; the Settings root stays a
/// compact set of destinations even when many personas have been imported.
private struct PersonaLibrarySettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var isImportingPersona = false
    @State private var isAddingPersona = false
    @State private var editingPersona: PlayerPersona?

    var body: some View {
        List {
            personasSection
            if store.state.personas.isEmpty {
                LibraryEmptyStateView(title: String(localized: "还没有人设卡"), systemImage: "person.text.rectangle", description: String(localized: "添加人设卡，选择你在聊天中的身份。"))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .navigationTitle(String(localized: "人设卡"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(String(localized: "导入人设卡"), systemImage: "square.and.arrow.down") { isImportingPersona = true }
                    if store.isAdvancedDeveloperMode {
                        Button(String(localized: "创建人设卡"), systemImage: "person.badge.plus") { isAddingPersona = true }
                    }
                } label: { Label(String(localized: "添加人设卡"), systemImage: "plus") }
            }
        }
        .sheet(isPresented: $isImportingPersona) { ImportView(initialKind: .personas) }
        .sheet(isPresented: $isAddingPersona) { PersonaEditor().presentationDetents([.medium, .large]) }
        .sheet(item: $editingPersona) { PersonaEditor(persona: $0).presentationDetents([.medium, .large]) }
        .onChange(of: store.isAdvancedDeveloperMode) { _, enabled in
            if !enabled { isAddingPersona = false }
        }
    }

    private var personasSection: some View {
        Section {
            Button { store.selectPersona(nil) } label: {
                SelectionRowLabel(isSelected: store.state.selectedPersonaID == nil) {
                    Text(String(localized: "不使用人设卡")).foregroundStyle(Color.primary)
                }
            }
            .selectionRowHighlight(isSelected: store.state.selectedPersonaID == nil)
            ForEach(store.state.personas) { persona in
                EditableSelectionRow(
                    title: persona.name,
                    isSelected: store.state.selectedPersonaID == persona.id,
                    select: { store.selectPersona(persona.id) },
                    edit: { editingPersona = persona },
                    deleteTitle: String(localized: "移到回收站"),
                    delete: { store.deletePersona(persona) }
                ) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(persona.name).foregroundStyle(Color.primary)
                        Text(persona.description.isEmpty ? String(localized: "未设置人设卡描述") : persona.description)
                            .font(.caption).foregroundStyle(Color.secondary).lineLimit(2)
                    }
                }
            }
        }
    }
}

private struct PersonaEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let persona: PlayerPersona?
    @State private var name: String
    @State private var description: String

    private var canSave: Bool {
        !store.isRecovering && (persona != nil || store.isAdvancedDeveloperMode)
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(persona: PlayerPersona? = nil) {
        self.persona = persona
        _name = State(initialValue: persona?.name ?? "")
        _description = State(initialValue: persona?.description ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "名字")) { TextField(String(localized: "你在聊天中的名字"), text: $name) }
                Section(String(localized: "人设卡描述")) {
                    LongTextFormField(title: Text(String(localized: "外貌、性格或身份")), text: $description)
                }
            }
            .navigationTitle(persona == nil ? String(localized: "添加人设卡") : String(localized: "管理人设卡"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) {
                        if store.savePersona(persona, name: name, description: description) { dismiss() }
                    }
                    .disabled(!canSave)
                }
            }
        }
    }
}


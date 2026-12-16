import SwiftUI

private enum AppTab: Hashable, CaseIterable {
    case chats, presets, plugins, settings
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: AppTab = .chats
    @State private var isChatSetupPresented = false

    var body: some View {
        TabView(selection: $selection) {
            Tab(String(localized: "聊天"), systemImage: "bubble.left.and.bubble.right", value: AppTab.chats) {
                CharacterListView { isChatSetupPresented = true }
            }
            Tab(String(localized: "预设"), systemImage: "slider.horizontal.3", value: AppTab.presets) {
                NavigationStack { PresetsView() }
            }
            Tab(AppEdition.allowsAuthorCode ? String(localized: "插件") : String(localized: "正则"),
                systemImage: AppEdition.allowsAuthorCode ? "puzzlepiece.extension" : "text.magnifyingglass", value: AppTab.plugins) {
                NavigationStack { PluginsView() }
            }
            Tab(String(localized: "设置"), systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .background {
            if horizontalSizeClass == .compact {
                RootTabSwipeGesture(canMove: { adjacentTab(offset: $0) != nil }, onMove: { offset in
                    if let next = adjacentTab(offset: offset) { selection = next }
                })
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
        }
        .disabled(store.isRecovering)
        .overlay {
            if let progress = store.backupProgress {
                BackupExportProgressView(progress: progress)
            }
        }
        .tint(store.theme.accent)
        .sheet(isPresented: $isChatSetupPresented) {
            ChatSetupView().tint(store.theme.accent)
        }
        .modifier(AppStatusAlert(isActive: !isChatSetupPresented))
        .onChange(of: store.isLoaded, initial: true) { _, loaded in
            if loaded, AppLaunchPreferences.takeInitialChatSetup() {
                isChatSetupPresented = !ChatSetupProgress(state: store.state).remaining.isEmpty
            }
        }
    }

    private func adjacentTab(offset: Int) -> AppTab? {
        guard let current = AppTab.allCases.firstIndex(of: selection) else { return nil }
        let target = current + (layoutDirection == .rightToLeft ? -offset : offset)
        return AppTab.allCases.indices.contains(target) ? AppTab.allCases[target] : nil
    }
}

struct AppStatusAlert: ViewModifier {
    @Environment(AppStore.self) private var store
    let isActive: Bool

    func body(content: Content) -> some View {
        let presented = Binding(get: { isActive && store.statusMessage != nil }, set: {
            if isActive && !$0 { store.statusMessage = nil }
        })
        content.alert(AppLocalization.displayName, isPresented: presented) {
            Button(String(localized: "好"), role: .cancel) { store.statusMessage = nil }
        } message: { Text(store.statusMessage ?? "") }
    }
}

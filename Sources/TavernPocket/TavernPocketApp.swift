import SwiftUI
import UIKit

@main
struct TavernPocketApp: App {
    private enum LaunchScreen {
        case welcome, home, pendingWelcomeReplay
    }

    @UIApplicationDelegateAdaptor(TavernAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var launchScreen: LaunchScreen
    private let startupError = BackupInstallation.recoverAtLaunch()
    @State private var store = AppStore()

    init() {
        let initialScreen: LaunchScreen
        if AppLaunchPreferences.needsFirstLaunchWelcome() {
            initialScreen = .welcome
        } else if AppLaunchPreferences.requestsWelcomeReplay {
            initialScreen = .pendingWelcomeReplay
        } else {
            initialScreen = .home
        }
        _launchScreen = State(initialValue: initialScreen)
    }

    var body: some Scene {
        WindowGroup {
            if let startupError {
                ContentUnavailableView(String(localized: "无法恢复应用数据"), systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text(startupError))
            } else {
                appContent
            }
        }
        .commands { ChatLibraryCommands() }
    }

    private var appContent: some View {
        launchContent
            .id(store.recoveryRevision)
            .environment(store)
            .task {
                store.load()
                if launchScreen == .pendingWelcomeReplay {
                    launchScreen = store.isDeveloperMode ? .welcome : .home
                }
                await store.recoverInterruptedGeneration()
                await store.chatDraftNotebook.reload()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    store.generationBackgroundExecution.applicationDidBecomeActive()
                    Task {
                        await store.refreshExternalResourceChanges()
                        guard scenePhase == .active else { return }
                        store.conversationSessionCache.setApplicationActive(true)
                        store.presetRuntimeSessionCache.setApplicationActive(true)
                        store.conversationScriptRuntime.setApplicationActive(true, store: store)
                        await store.recoverInterruptedGeneration()
                        await store.chatDraftNotebook.reload()
                    }
                }
                else if phase == .background {
                    store.conversationSessionCache.setApplicationActive(false)
                    store.presetRuntimeSessionCache.setApplicationActive(false)
                    store.conversationScriptRuntime.setApplicationActive(false, store: store)
                    store.chatAppearanceSerializationCache.reset()
                }
                if phase != .active {
                    Task {
                        await store.chatComposer.flushDrafts()
                        await store.chatDraftNotebook.flush()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                store.conversationSessionCache.releaseForMemoryPressure()
                store.presetRuntimeSessionCache.releaseForMemoryPressure()
                store.conversationScriptRuntime.releaseForMemoryPressure()
                store.chatAppearanceSerializationCache.reset()
            }
    }

    private var launchContent: some View {
        ZStack {
            switch launchScreen {
            case .welcome:
                NavigationStack {
                    WelcomeView {
                        AppLaunchPreferences.completeWelcome()
                        launchScreen = .home
                    }
                    .navigationTitle(String(localized: "应用介绍"))
                    .toolbar(.hidden, for: .navigationBar)
                }
                .tint(store.theme.accent)
            case .home:
                RootView()
            case .pendingWelcomeReplay:
                ProgressView()
            }
        }
    }
}

final class TavernAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // SwiftUI owns the window and its scene delegate. Reusing the session's
        // configuration can feed that delegate back into the adaptor.
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if #available(iOS 27.1, *), session.role == .windowApplication, Self.isPhoneDuo {
            configuration.delegateClass = DuoSceneDelegate.self
        }
        return configuration
    }

    private static let isPhoneDuo: Bool = {
        #if targetEnvironment(simulator)
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        #else
        var system = utsname()
        guard uname(&system) == 0 else { return false }
        let model = withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
        return model == "iPhone19,4"
    }()
}

@available(iOS 27.1, *)
final class DuoSceneDelegate: NSObject, UIWindowSceneDelegate {
    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
        .allButUpsideDown
    }
}

extension FocusedValues {
    @Entry var newChatPresentation: Binding<Bool>?
    @Entry var importChatCardPresentation: Binding<Bool>?
}

private struct ChatLibraryCommands: Commands {
    @FocusedValue(\.newChatPresentation) private var newChat
    @FocusedValue(\.importChatCardPresentation) private var importCard

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(String(localized: "新建聊天"), systemImage: "square.and.pencil") { newChat?.wrappedValue = true }
                .keyboardShortcut("n")
                .disabled(newChat == nil)
        }
        CommandGroup(after: .importExport) {
            Button(String(localized: "导入角色卡"), systemImage: "square.and.arrow.down") { importCard?.wrappedValue = true }
                .disabled(importCard == nil)
        }
    }
}

import Foundation

enum AppLaunchPreferences {
    private static let policyAcceptanceKey = "TavernPocket.hasAcceptedTermsAndPrivacyPolicy"
    private static let pendingChatSetupKey = "TavernPocket.pendingInitialChatSetup"

    static func scheduleInitialChatSetup() {
        UserDefaults.standard.set(true, forKey: pendingChatSetupKey)
    }

    static func takeInitialChatSetup() -> Bool {
        guard UserDefaults.standard.bool(forKey: pendingChatSetupKey) else { return false }
        UserDefaults.standard.removeObject(forKey: pendingChatSetupKey)
        return true
    }

    #if !POCKET_TAVERN_APP_STORE
    static let showWelcomeOnLaunchKey = "TavernPocket.Debug.showWelcomeOnLaunch"
    static let alwaysShowChatSetupKey = "TavernPocket.Debug.alwaysShowChatSetup"
    #endif

    static var requestsWelcomeReplay: Bool {
        #if POCKET_TAVERN_APP_STORE
        false
        #else
        UserDefaults.standard.bool(forKey: showWelcomeOnLaunchKey)
        #endif
    }

    static func needsFirstLaunchWelcome() -> Bool {
        !UserDefaults.standard.bool(forKey: policyAcceptanceKey)
    }

    static func completeWelcome() {
        UserDefaults.standard.set(true, forKey: policyAcceptanceKey)
    }
}

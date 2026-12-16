#if !POCKET_TAVERN_APP_STORE
import SwiftUI

struct DebugSettingsView: View {
    @AppStorage(AppLaunchPreferences.showWelcomeOnLaunchKey) private var showWelcomeOnLaunch = false
    @AppStorage(AppLaunchPreferences.alwaysShowChatSetupKey) private var alwaysShowChatSetup = false

    var body: some View {
        Form {
            Toggle(String(localized: "每次启动时显示欢迎页"), isOn: $showWelcomeOnLaunch)
            Toggle(String(localized: "始终显示聊天入门"), isOn: $alwaysShowChatSetup)
        }
        .formStyle(.grouped)
        .navigationTitle(String(localized: "调试设置"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

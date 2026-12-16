import SwiftUI

struct RecoverySettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var restoring = false
    @State private var erasing = false

    var body: some View {
        Form {
            BackupSettingsSection()
            Section {
                Button(String(localized: "恢复默认设置"), systemImage: "arrow.counterclockwise") { restoring = true }
            } footer: {
                Text(String(localized: "恢复主题、聊天与脚本运行偏好、条目开关和选择状态。保留角色卡、预设、聊天、变量、API 连接与密钥、插件文件。"))
            }
            Section {
                Button(String(localized: "删除全部数据"), systemImage: "trash", role: .destructive) { erasing = true }
            } footer: {
                Text(String(localized: "删除此 App 中的全部资料、聊天、设置、插件、背景图片与本机 API 密钥。不会删除相册图片或导入来源文件。"))
            }
            if store.isRecovering && store.backupProgress == nil { ProgressView(String(localized: "正在处理…")) }
        }
        .disabled(store.isRecovering || store.isClearingRecycleBin)
        .navigationTitle(String(localized: "数据管理"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(String(localized: "恢复默认设置？"), isPresented: $restoring, titleVisibility: .visible) {
            Button(String(localized: "恢复默认设置"), role: .destructive) { Task { await store.restoreDefaultSettings() } }
        } message: { Text(String(localized: "已导入资料和聊天会保留。")) }
        .alert(String(localized: "删除全部数据？"), isPresented: $erasing) {
            Button(String(localized: "取消"), role: .cancel) { }
            Button(String(localized: "永久删除全部数据"), role: .destructive) { Task { await store.eraseAllLocalData() } }
        } message: { Text(String(localized: "此操作会永久删除回收站内容及本机保存的 API 密钥。")) }
    }
}

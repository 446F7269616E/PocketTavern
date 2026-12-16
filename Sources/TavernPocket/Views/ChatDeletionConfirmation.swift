import SwiftUI

/// Capture only the target and confirmation text, never a live row anchor or
/// an entire message archive. The action always deletes the captured chat ID.
struct ChatDeletionRequest {
    let id: UUID
    let title: String
    let characterName: String?
    let messageCount: Int
}

struct ChatDeletionConfirmation: ViewModifier {
    @Binding var request: ChatDeletionRequest?
    let onDelete: (UUID) -> Void

    func body(content: Content) -> some View {
        content.alert(String(localized: "将聊天移到回收站？"), isPresented: isPresented, presenting: request) { item in
            Button(String(localized: "取消"), role: .cancel) { request = nil }
            Button(String(localized: "移到回收站"), role: .destructive) {
                request = nil
                onDelete(item.id)
            }
        } message: { item in
            Text(String(localized: "“\(item.title)”及其 \(item.messageCount) 条消息和聊天变量将移到回收站。") +
                 (item.characterName.map { String(localized: "角色卡“\($0)”会保留。") } ?? ""))
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { request != nil }, set: { if !$0 { request = nil } })
    }
}

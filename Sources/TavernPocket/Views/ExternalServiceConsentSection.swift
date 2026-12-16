import SwiftUI

struct ExternalServiceConsentSection: View {
    let url: URL?
    let purpose: ExternalServicePurpose
    @State private var allowed = false

    private var recipient: String? { ExternalServiceConsent.recipient(for: url) }

    var body: some View {
        Section {
            if let recipient {
                LabeledContent(String(localized: "内容接收方")) {
                    Text(verbatim: recipient).textSelection(.enabled)
                }
                Text(String(localized: "远程试听和朗读会将所选正文、语音参数及你配置的密钥直接发送至此服务。"))
                Text(String(localized: "服务提供者可能保存或使用收到的数据，具体取决于其隐私政策。请先查阅该服务的政策，再决定是否允许。开发者不接收这些请求。"))
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle(String(localized: "允许向此服务发送内容"), isOn: Binding(
                    get: { allowed },
                    set: { value in
                        allowed = value
                        ExternalServiceConsent.setAllowed(value, url: url, purpose: purpose)
                    }
                ))
            }
            Link(String(localized: "隐私政策"), destination: AppProjectLinks.productDocument("Privacy"))
        } header: {
            Text(String(localized: "第三方服务与数据共享"))
        }
        .onAppear { reload() }
        .onChange(of: recipient) { reload() }
    }

    private func reload() {
        allowed = ExternalServiceConsent.isAllowed(url: url, purpose: purpose)
    }
}

struct ModelServiceConsentSection: View {
    let recipient: ModelServiceRecipient
    @Binding var isAllowed: Bool

    static var disclosure: String {
        String(localized: "获取模型目录和生成回复时会发送必要的认证信息。生成时还会发送模型、提示词和已选上下文，其中可能包含聊天记录、角色、人设卡、世界书及变量。已启用脚本也可能发起生成。")
    }

    private var disclosureWithPrivacyLink: AttributedString {
        var text = AttributedString(Self.disclosure + " ")
        var policy = AttributedString(String(localized: "隐私政策"))
        policy.link = AppProjectLinks.productDocument("Privacy")
        text.append(policy)
        return text
    }

    var body: some View {
        Section {
            LabeledContent(String(localized: "内容接收方")) {
                Text(verbatim: recipient.displayName).textSelection(.enabled)
            }
            Toggle(String(localized: "允许向此模型服务发送数据"), isOn: $isAllowed)
        } header: {
            Text(String(localized: "第三方服务与数据共享"))
        } footer: {
            Text(disclosureWithPrivacyLink)
        }
    }
}

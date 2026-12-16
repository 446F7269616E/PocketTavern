import SwiftUI

/// Product information and repository documents share the existing Settings stack.
struct AboutView: View {
    @State private var showsConsentReset = false

    private var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (version?.nonEmpty, build?.nonEmpty) {
        case let (version?, build?): return "\(version) (\(build))"
        case let (version?, nil): return version
        case let (nil, build?): return build
        case (nil, nil): return "—"
        }
    }

    var body: some View {
        Form {
            Section(String(localized: "应用信息")) {
                Text(verbatim: AppLocalization.displayName)
                    .font(.title2.bold())
                    .padding(.vertical, 4)
                LabeledContent(String(localized: "版本")) {
                    Text(verbatim: versionDescription)
                        .foregroundStyle(.secondary)
                }
                NavigationLink {
                    WelcomeView()
                        .navigationTitle(String(localized: "应用介绍"))
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label(String(localized: "应用介绍"), systemImage: "info.circle")
                }
            }
            Section(String(localized: "帮助与反馈")) {
                documentLink(.help)
                Link(destination: AppProjectLinks.issues) {
                    Label(String(localized: "问题反馈与功能建议"), systemImage: "bubble.left.and.bubble.right")
                }
                Link(destination: AppProjectLinks.contact) {
                    Label(String(localized: "联系开发者"), systemImage: "envelope")
                }
            }
            Section {
                Link(destination: AppProjectLinks.repository) {
                    Label(String(localized: "项目仓库"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: AppProjectLinks.documentation) {
                    Label(String(localized: "项目文档"), systemImage: "books.vertical")
                }
                documentLink(.compatibility)
                if let source = AppProjectLinks.correspondingSource {
                    Link(destination: source) {
                        Label(String(localized: "此版本对应源码"), systemImage: "shippingbox")
                    }
                }
            } header: {
                Text(String(localized: "GitHub"))
            } footer: {
                Text(AppProjectLinks.accessDescription)
            }
            Section(String(localized: "隐私与数据")) {
                documentLink(.privacy)
                documentLink(.dataStorage)
                Button(String(localized: "重置远程语音发送授权")) { showsConsentReset = true }
            }
            Section(String(localized: "条款与许可")) {
                documentLink(.terms)
                NavigationLink {
                    AppLicenseDocumentView(document: .project)
                } label: {
                    Label(String(localized: "项目许可证说明"), systemImage: "doc.badge.gearshape")
                }
                NavigationLink {
                    AppLicenseDocumentView(document: .thirdParty)
                } label: {
                    Label(String(localized: "第三方许可通知"), systemImage: "doc.plaintext")
                }
            }
        }
        .confirmationDialog(String(localized: "重置远程语音发送授权？"), isPresented: $showsConsentReset, titleVisibility: .visible) {
            Button(String(localized: "重置授权"), role: .destructive) { ExternalServiceConsent.reset() }
        } message: {
            Text(String(localized: "后续远程语音请求需重新在文字转语音设置中授权。已发出的请求及服务商保存的数据不受影响。"))
        }
        .navigationTitle(String(localized: "关于 \(AppLocalization.displayName)"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func documentLink(_ document: AppDocument) -> some View {
        Link(destination: document.url) {
            Label(document.title, systemImage: document.systemImage)
        }
    }
}

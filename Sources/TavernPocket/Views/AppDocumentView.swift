import SwiftUI

enum AppDocument: String, Identifiable {
    case terms = "Terms", privacy = "Privacy", help = "Help", dataStorage = "DataStorage", compatibility = "Compatibility"

    var id: String { rawValue }

    var url: URL { AppProjectLinks.productDocument(rawValue) }

    var title: String {
        switch self {
        case .terms: String(localized: "使用条款")
        case .privacy: String(localized: "隐私政策")
        case .help: String(localized: "帮助与支持")
        case .dataStorage: String(localized: "数据存储说明")
        case .compatibility: String(localized: "兼容性说明")
        }
    }

    var systemImage: String {
        switch self {
        case .terms: "doc.text"
        case .privacy: "hand.raised"
        case .help: "questionmark.circle"
        case .dataStorage: "externaldrive"
        case .compatibility: "puzzlepiece.extension"
        }
    }
}

enum AppLicenseDocument: String {
    case project = "LICENSE"
    case thirdParty = "THIRD_PARTY_NOTICES.txt"
    case sillyTavern = "SillyTavern-AGPL-3.0.txt"

    var title: String {
        switch self {
        case .project: String(localized: "项目许可证说明")
        case .thirdParty: String(localized: "第三方许可通知")
        case .sillyTavern: "SillyTavern — AGPL-3.0"
        }
    }

    var onlineURL: URL {
        switch self {
        case .project: AppProjectLinks.licensing
        case .thirdParty: AppProjectLinks.thirdPartyNotices
        case .sillyTavern: AppProjectLinks.sillyTavernReferenceLicense
        }
    }
}

struct AppLicenseDocumentView: View {
    let document: AppLicenseDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let url = Bundle.main.url(forResource: document.rawValue, withExtension: nil),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else {
                    Link(document.title, destination: document.onlineURL)
                }
                if document == .thirdParty {
                    NavigationLink(AppLicenseDocument.sillyTavern.title) {
                        AppLicenseDocumentView(document: .sillyTavern)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

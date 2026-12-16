import Foundation

/// The bundle is the single language authority for native UI and app-owned JS.
/// iOS restarts the app when its per-app language changes; no persisted override
/// or author-content translation is needed.
nonisolated enum AppLocalization {
    static let displayName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (AppEdition.allowsAuthorCode ? "Pocket Tavern +" : "Pocket Tavern")

    static var languageTag: String {
        Bundle.main.preferredLocalizations.first ?? Bundle.main.developmentLocalization ?? "zh-Hans"
    }

    static var isSimplifiedChinese: Bool {
        Locale.Language(identifier: languageTag).maximalIdentifier.hasPrefix("zh-Hans")
    }

    static let javaScriptCatalogue: String? = {
        guard let url = Bundle.main.url(forResource: "TavernLocalization.js", withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    static var javaScriptBootstrap: String {
        let data = try? JSONSerialization.data(withJSONObject: languageTag, options: .fragmentsAllowed)
        let literal = data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"zh-Hans\""
        return "globalThis.__tpUILanguage = \(literal);"
    }
}

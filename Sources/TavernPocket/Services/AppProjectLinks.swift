import Foundation

/// Repository identity and document locations are shared by all product links.
/// Keep the default branch in sync with the repository when moving documentation.
nonisolated enum AppProjectLinks {
    static let repository = URL(string: "https://github.com/446F7269616E/PocketTavern")!
    static let sillyTavernRepository = URL(string: "https://github.com/SillyTavern/SillyTavern")!
    static let defaultBranch = "main"
    static let contact = URL(string: "mailto:doriandev2026@outlook.com")!

    static var issues: URL { repository.appending(path: "issues") }
    static var documentation: URL { file("docs/README.md") }
    static var licensing: URL { file("LICENSE") }
    static var thirdPartyNotices: URL { file("Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt") }
    static var sillyTavernReferenceLicense: URL { file("LICENSES/SillyTavern-AGPL-3.0.txt") }

    static var correspondingSource: URL? {
        guard let revision = Bundle.main.object(forInfoDictionaryKey: "PocketTavernSourceRevision") as? String,
              revision.utf8.count == 40, revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return repository.appending(path: "tree/\(revision)")
    }

    static var accessDescription: String {
        String(localized: "文档在 GitHub 上打开，需要联网。")
    }

    static func productDocument(_ name: String) -> URL {
        let language = AppLocalization.languageTag.lowercased().hasPrefix("zh") ? "zh-Hans" : "en"
        return file("docs/\(language)/\(name).md")
    }

    private static func file(_ path: String) -> URL {
        repository.appending(path: "blob/\(defaultBranch)/\(path)")
    }
}

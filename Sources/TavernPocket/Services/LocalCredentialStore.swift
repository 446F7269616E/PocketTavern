import Foundation

/// Secrets stay inside the app container, separate from state and exports.
/// The entire Private directory is removed by Delete All Data.
nonisolated struct LocalCredentialStore {
    enum Key {
        case chat(UUID)
        case speech

        fileprivate var filename: String {
            switch self {
            case let .chat(id): "api-key-\(id.uuidString)"
            case .speech: "speech-api-key"
            }
        }
    }

    private static let maximumKeyBytes = 8_192

    func value(for key: Key) throws -> String? {
        let url = try keyURL(for: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maximumKeyBytes else { throw CredentialError.invalidData }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maximumKeyBytes, let value = String(data: data, encoding: .utf8),
              !value.contains("\r"), !value.contains("\n") else { throw CredentialError.invalidData }
        return value
    }

    /// nil or an empty value removes only the selected credential.
    func save(_ value: String?, for key: Key) throws {
        let url = try keyURL(for: key)
        let manager = FileManager.default
        guard let value, !value.isEmpty else {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            return
        }
        guard value.utf8.count <= Self.maximumKeyBytes,
              !value.contains("\r"), !value.contains("\n") else { throw CredentialError.invalidKey }
        var directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        try directory.setResourceValues(excluded)
        try Data(value.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var storedURL = url
        try storedURL.setResourceValues(excluded)
    }

    private func keyURL(for key: Key) throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("TavernPocket", isDirectory: true)
            .appendingPathComponent("Private", isDirectory: true)
            .appendingPathComponent(key.filename)
    }

    private enum CredentialError: LocalizedError {
        case invalidData
        case invalidKey

        var errorDescription: String? {
            switch self {
            case .invalidData: String(localized: "无法读取本机保存的 API 密钥。")
            case .invalidKey: String(localized: "API 密钥不能包含换行，且不能超过 8 KB。")
            }
        }
    }
}

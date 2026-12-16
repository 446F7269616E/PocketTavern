import Foundation

/// Preserves the existing speech credential location through the shared store.
nonisolated struct SpeechCredentialStore {
    func value() throws -> String? {
        try LocalCredentialStore().value(for: .speech)
    }

    func save(_ key: String?) throws {
        try LocalCredentialStore().save(key, for: .speech)
    }
}

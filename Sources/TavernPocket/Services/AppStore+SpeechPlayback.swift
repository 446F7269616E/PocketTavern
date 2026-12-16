import Foundation

extension AppStore {
    var speechPlaybackConfiguration: SpeechPlaybackConfiguration { state.speechPlayback ?? .init() }

    func speechPlaybackAPIKey() throws -> String {
        try SpeechCredentialStore().value() ?? ""
    }

    /// nil keeps the current secret; an explicitly empty string removes it.
    func saveSpeechPlaybackConfiguration(_ configuration: SpeechPlaybackConfiguration, apiKey: String? = nil) throws {
        guard !isRecovering else { throw CancellationError() }
        var configuration = configuration
        configuration.endpoint = configuration.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.voice = configuration.voice.trimmingCharacters(in: .whitespacesAndNewlines)
        try configuration.validateSystemSettings()
        if configuration.mode == .customAPI { _ = try configuration.validatedEndpoint() }
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key, key.contains("\r") || key.contains("\n") || key.utf8.count > 8_192 { throw SpeechPlaybackConfigurationError.invalidKey }
        let credentials = SpeechCredentialStore()
        let previousKey = key == nil ? nil : try credentials.value()
        let previous = state.speechPlayback
        do {
            if let key { try credentials.save(key) }
            state.speechPlayback = configuration
            try persistContentEdits()
        }
        catch {
            state.speechPlayback = previous
            if key != nil {
                do {
                    try credentials.save(previousKey)
                } catch { throw SpeechPlaybackConfigurationError.rollbackFailed }
            }
            throw error
        }
    }
}

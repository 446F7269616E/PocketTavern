import Foundation

/// OpenAI-compatible speech synthesis with string model/voice, speed and MP3.
/// No directory probe, fallback vendor, persistent cache or redirect forwarding.
nonisolated enum SpeechSynthesisClient {
    private static let maximumAudioBytes = 24 * 1_024 * 1_024

    static func synthesize(text: String, configuration: SpeechPlaybackConfiguration, apiKey: String) async throws -> Data {
        try Task.checkCancellation()
        try SpeechPlaybackConfiguration.validateInput(text)
        let endpoint = try configuration.validatedEndpoint()
        try ExternalServiceConsent.require(url: endpoint, purpose: .speech)
        guard !apiKey.contains("\r"), !apiKey.contains("\n"), apiKey.utf8.count <= 8_192 else {
            throw SpeechPlaybackConfigurationError.invalidKey
        }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": configuration.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "input": text,
            "voice": configuration.voice.trimmingCharacters(in: .whitespacesAndNewlines),
            "response_format": "mp3",
            "speed": configuration.speed
        ])
        let data = try await receive(request)
        guard hasMP3Header(data) else { throw SynthesisError.invalidAudio }
        return data
    }

    private static func receive(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.timeoutIntervalForRequest = 60
        settings.timeoutIntervalForResource = 120
        let session = URLSession(configuration: settings, delegate: SpeechSynthesisRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw SynthesisError.invalidAudio }
            // Provider error bodies can contain the submitted text or credentials.
            guard (200..<300).contains(http.statusCode) else { throw SynthesisError.http(http.statusCode) }
            guard response.expectedContentLength <= Int64(maximumAudioBytes) else { throw SynthesisError.tooLarge }
            let type = response.mimeType?.lowercased() ?? ""
            guard type.isEmpty || ["audio/mpeg", "audio/mp3", "audio/x-mpeg", "application/octet-stream"].contains(type) else {
                throw SynthesisError.invalidAudio
            }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < maximumAudioBytes else { throw SynthesisError.tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } onCancel: { bytes.task.cancel() }
    }

    private static func hasMP3Header(_ data: Data) -> Bool {
        let header = Array(data.prefix(10))
        if header.count >= 10, Array(header.prefix(3)) == [0x49, 0x44, 0x33] {
            return (2...4).contains(Int(header[3])) && header[4] != 0xff
                && header[6...9].allSatisfy { $0 & 0x80 == 0 }
        }
        guard header.count >= 4 else { return false }
        // Require a plausible MPEG Layer III frame, excluding AAC ADTS and
        // reserved version/bitrate/sample-rate markers with the same sync bits.
        return header[0] == 0xff && header[1] & 0xe0 == 0xe0
            && (header[1] >> 3) & 0x03 != 0x01 && (header[1] >> 1) & 0x03 == 0x01
            && header[2] >> 4 != 0x0f && (header[2] >> 2) & 0x03 != 0x03
    }
}

nonisolated private final class SpeechSynthesisRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated private enum SynthesisError: LocalizedError {
    case invalidAudio, tooLarge, http(Int)
    var errorDescription: String? {
        switch self {
        case .invalidAudio: String(localized: "接口未返回可播放的 MP3 音频，请检查地址、模型和格式支持。")
        case .tooLarge: String(localized: "接口返回的音频超过 24 MB，请减少单次朗读内容。")
        case .http(let status): String(localized: "朗读接口请求失败（HTTP \(status)），请检查地址、密钥和服务状态。")
        }
    }
}

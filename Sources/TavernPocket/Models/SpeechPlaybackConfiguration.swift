import Foundation

nonisolated enum SpeechPlaybackMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, customAPI
    var id: String { rawValue }
    var title: String { self == .system ? String(localized: "系统本机朗读") : String(localized: "OpenAI 兼容语音") }
}

/// Endpoint/model/voice are user supplied. No vendor or chat API is selected
/// implicitly; credentials are stored separately in the App's private local store.
nonisolated struct SpeechPlaybackConfiguration: Codable, Equatable, Sendable {
    var mode: SpeechPlaybackMode = .system
    var systemVoiceIdentifier = ""
    var systemRate = 0.5
    var endpoint = ""
    var model = ""
    var voice = ""
    var speed = 1.0
    static let maximumInputCharacterCount = 4_096

    init() {}
    private enum CodingKeys: String, CodingKey { case mode, systemVoiceIdentifier, systemRate, endpoint, model, voice, speed }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = SpeechPlaybackMode(rawValue: try values.decodeIfPresent(String.self, forKey: .mode) ?? "") ?? .system
        systemVoiceIdentifier = try values.decodeIfPresent(String.self, forKey: .systemVoiceIdentifier) ?? ""
        systemRate = try values.decodeIfPresent(Double.self, forKey: .systemRate) ?? 0.5
        endpoint = try values.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        voice = try values.decodeIfPresent(String.self, forKey: .voice) ?? ""
        speed = try values.decodeIfPresent(Double.self, forKey: .speed) ?? 1
    }

    func validateSystemSettings() throws {
        guard systemRate.isFinite, (0.25...0.65).contains(systemRate) else { throw SpeechPlaybackConfigurationError.invalidRate }
    }

    func validatedEndpoint() throws -> URL {
        let base = try validatedAPIBaseURL()
        for value in [model, voice] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.utf8.count <= 256, !value.contains("\r"), !value.contains("\n") else {
                throw SpeechPlaybackConfigurationError.invalidModelOrVoice
            }
        }
        guard speed.isFinite, (0.25...4).contains(speed) else { throw SpeechPlaybackConfigurationError.invalidRate }
        return base.appendingPathComponent("audio/speech")
    }

    /// The app counts Unicode scalar values consistently in its input UI and
    /// requests. Providers may apply additional model-specific input limits.
    static func inputCharacterCount(_ text: String) -> Int { text.unicodeScalars.count }

    static func validateInput(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SpeechPlaybackConfigurationError.emptyInput
        }
        guard inputCharacterCount(text) <= maximumInputCharacterCount else {
            throw SpeechPlaybackConfigurationError.inputTooLong
        }
    }

    private func validatedAPIBaseURL() throws -> URL {
        guard var parts = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw SpeechPlaybackConfigurationError.invalidEndpoint
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        var path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var hadResource = false
        // Accept an API base or full synthesis URL. The models suffix remains
        // readable for configurations saved by earlier versions of the app.
        for resource in ["audio/speech", "models"] {
            if path == resource { path = ""; hadResource = true; break }
            if path.hasSuffix("/" + resource) {
                path = String(path.dropLast(resource.count + 1))
                hadResource = true
                break
            }
        }
        if path.isEmpty && !hadResource { path = "v1" }
        parts.path = "/" + path
        guard let url = parts.url else { throw SpeechPlaybackConfigurationError.invalidEndpoint }
        return url
    }
}

nonisolated enum SpeechPlaybackConfigurationError: LocalizedError {
    case invalidEndpoint, invalidModelOrVoice, invalidRate, invalidKey, emptyInput, inputTooLong, rollbackFailed
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: String(localized: "请输入有效的 HTTPS API 根地址或 audio/speech 地址，地址中不能包含账号、密码、查询参数或片段。")
        case .invalidModelOrVoice: String(localized: "请填写服务提供的有效模型和音色名称。")
        case .invalidRate: String(localized: "朗读速度超出允许范围。")
        case .invalidKey: String(localized: "API 密钥不能包含换行，且不能超过 8 KB。")
        case .emptyInput: String(localized: "请输入要合成的文字。")
        case .inputTooLong: String(localized: "单次合成最多支持 4096 个字符。")
        case .rollbackFailed: String(localized: "保存失败，密钥恢复未完成，请重新检查朗读接口配置。")
        }
    }
}

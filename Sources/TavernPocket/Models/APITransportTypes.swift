import Foundation

nonisolated enum APIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAICompatible
    case anthropic
    case gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAICompatible: String(localized: "OpenAI 兼容")
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        }
    }

    var endpointPlaceholder: String {
        switch self {
        case .openAICompatible: "https://api.openai.com/v1/chat/completions"
        case .anthropic: "https://api.anthropic.com/v1/messages"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        }
    }
}


nonisolated enum APIClientError: LocalizedError {
    case invalidEndpoint
    case missingAPIKey
    case missingModel
    case invalidResponse
    case emptyResponse
    case invalidConfiguration(String)
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: String(localized: "请填写完整的 http 或 https API 根地址，且不要包含账号、密码、查询参数或片段。")
        case .missingAPIKey: String(localized: "请先在连接设置中填写 API 密钥。")
        case .missingModel: String(localized: "请先选择模型，或手动填写服务提供的模型 ID。")
        case .invalidResponse: String(localized: "服务返回了无法读取的响应。")
        case .emptyResponse: String(localized: "模型服务已结束回复，但没有返回正文或可显示的思考内容。请检查模型、预设或服务状态。")
        case let .invalidConfiguration(message): message
        case let .server(status, message): String(localized: "API 请求失败（\(status)）：\(message)")
        }
    }
}


nonisolated enum APIErrorRedaction {
    static func message(_ message: String, request: URLRequest) -> String {
        let value = removingCredentials(from: message, request: request)
        return value.isEmpty ? String(localized: "服务未提供错误详情。") : String(value.prefix(400))
    }

    static func removingCredentials(from message: String, request: URLRequest) -> String {
        // Named credential headers use the same secure key store. Treat all
        // non-public header values as secret so reflected gateway errors cannot
        // disclose a credential merely because its header name is unfamiliar.
        let publicHeaders: Set<String> = ["accept", "content-type", "cache-control", "anthropic-version", "host", "user-agent", "content-length"]
        let headers = (request.allHTTPHeaderFields ?? [:]).filter { !publicHeaders.contains($0.key.lowercased()) }.map(\.value)
        let secrets = headers + headers.filter { $0.hasPrefix("Bearer ") }.map { String($0.dropFirst(7)) }
        return secrets.filter { !$0.isEmpty }.reduce(message) { $0.replacingOccurrences(of: $1, with: String(localized: "[已隐藏]")) }
    }
}

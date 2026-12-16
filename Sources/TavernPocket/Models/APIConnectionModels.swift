import Foundation

nonisolated enum APIAuthenticationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case providerDefault, bearer, apiKeyHeader, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .providerDefault: String(localized: "协议默认认证")
        case .bearer: "Bearer"
        case .apiKeyHeader: String(localized: "指定密钥请求头")
        case .none: String(localized: "无需认证")
        }
    }
}

nonisolated enum APIModelCatalogMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, manual
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "获取模型目录")
        case .manual: String(localized: "手动配置模型")
        }
    }

    var requestsCatalog: Bool { self == .automatic }

    var checkTitle: String {
        requestsCatalog ? String(localized: "连接") : String(localized: "检查手动配置")
    }

    var checkHint: String {
        requestsCatalog ? String(localized: "访问 API 并获取模型列表") : String(localized: "在本机检查地址、认证配置和模型 ID")
    }
}

nonisolated enum APIOutputTokenField: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, maxTokens, maxCompletionTokens, omit
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "协议默认")
        case .maxTokens: "max_tokens"
        case .maxCompletionTokens: "max_completion_tokens"
        case .omit: String(localized: "不发送输出上限字段")
        }
    }
}

nonisolated enum APIPromptProcessing: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, merge, semiStrict, strict, singleUser
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: String(localized: "保持消息原样")
        case .merge: String(localized: "合并相邻同角色消息")
        case .semiStrict: String(localized: "单一系统消息并合并角色")
        case .strict: String(localized: "严格交替并以用户消息开始")
        case .singleUser: String(localized: "合并为单条用户消息")
        }
    }
}

nonisolated enum APIGeminiThinkingParameter: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, budget, level
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "不推测思考参数格式")
        case .budget: "thinkingBudget"
        case .level: "thinkingLevel"
        }
    }
}

/// Optional per-connection adaptations. Absent settings preserve prior requests;
/// endpoint/model names are never used to invent an unknown server's abilities.
nonisolated struct APICompatibilitySettings: Codable, Equatable, Sendable {
    var authentication: APIAuthenticationMode = .providerDefault
    var apiKeyHeaderName = "x-api-key"
    var modelCatalog: APIModelCatalogMode = .automatic
    var outputTokenField: APIOutputTokenField = .automatic
    var promptProcessing: APIPromptProcessing = .none
    var omitSamplingParameters = false
    var geminiThinkingParameter: APIGeminiThinkingParameter = .automatic

    init() { }
    private enum CodingKeys: String, CodingKey {
        case authentication, apiKeyHeaderName, modelCatalog, outputTokenField, promptProcessing, omitSamplingParameters, geminiThinkingParameter
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        authentication = try values.decodeIfPresent(APIAuthenticationMode.self, forKey: .authentication) ?? .providerDefault
        apiKeyHeaderName = try values.decodeIfPresent(String.self, forKey: .apiKeyHeaderName) ?? "x-api-key"
        modelCatalog = try values.decodeIfPresent(APIModelCatalogMode.self, forKey: .modelCatalog) ?? .automatic
        outputTokenField = try values.decodeIfPresent(APIOutputTokenField.self, forKey: .outputTokenField) ?? .automatic
        promptProcessing = try values.decodeIfPresent(APIPromptProcessing.self, forKey: .promptProcessing) ?? .none
        omitSamplingParameters = try values.decodeIfPresent(Bool.self, forKey: .omitSamplingParameters) ?? false
        geminiThinkingParameter = try values.decodeIfPresent(APIGeminiThinkingParameter.self, forKey: .geminiThinkingParameter) ?? .automatic
    }
}

extension APIProfile {
    nonisolated var compatibilitySettings: APICompatibilitySettings { compatibility ?? APICompatibilitySettings() }
    nonisolated var requiresAPIKey: Bool { compatibilitySettings.authentication != .none }

    nonisolated func hasConnectionInputs(apiKey: String) -> Bool {
        !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!requiresAPIKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (compatibilitySettings.modelCatalog.requestsCatalog || !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Only authentication/catalog changes invalidate connection evidence.
    nonisolated func hasSameConnectionConfiguration(as other: APIProfile) -> Bool {
        provider == other.provider && (try? APIEndpoint(profile: self).baseURL) == (try? APIEndpoint(profile: other).baseURL)
            && compatibilitySettings.authentication == other.compatibilitySettings.authentication
            && (compatibilitySettings.authentication != .apiKeyHeader
                || compatibilitySettings.apiKeyHeaderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    == other.compatibilitySettings.apiKeyHeaderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            && compatibilitySettings.modelCatalog == other.compatibilitySettings.modelCatalog
    }

    nonisolated func applyAuthentication(to request: inout URLRequest, apiKey: String) throws {
        let settings = compatibilitySettings
        if provider == .anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        guard settings.authentication != .none else { return }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw APIClientError.missingAPIKey }
        guard !key.contains("\r"), !key.contains("\n") else {
            throw APIClientError.invalidConfiguration(String(localized: "API 密钥不能包含换行。"))
        }
        switch settings.authentication {
        case .providerDefault:
            switch provider {
            case .openAICompatible: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            }
        case .bearer: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .apiKeyHeader:
            let name = settings.apiKeyHeaderName.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
            let reserved: Set<String> = ["host", "content-length", "content-type", "accept", "cookie", "set-cookie",
                                          "connection", "transfer-encoding", "upgrade", "te", "trailer",
                                          "proxy-authorization", "anthropic-version", "cache-control", "user-agent"]
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(tokens.contains), !reserved.contains(name.lowercased()) else {
                throw APIClientError.invalidConfiguration(String(localized: "密钥请求头名称无效或与协议保留字段冲突。"))
            }
            request.setValue(key, forHTTPHeaderField: name)
        case .none: break
        }
    }
}

enum APIServicePreset: String, CaseIterable, Identifiable {
    case gpt, claude, deepseek, gemini, glm, kimi, qwen, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gpt: "GPT · OpenAI"
        case .claude: "Claude · Anthropic"
        case .deepseek: "DeepSeek"
        case .gemini: "Gemini · Google"
        case .glm: String(localized: "GLM · 智谱")
        case .kimi: String(localized: "Kimi · 月之暗面")
        case .qwen: String(localized: "Qwen · 通义千问")
        case .custom: String(localized: "自定义")
        }
    }
    var provider: APIProvider {
        switch self { case .claude: .anthropic; case .gemini: .gemini; default: .openAICompatible }
    }
    var endpoint: String {
        switch self {
        case .gpt: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com/v1"
        case .deepseek: "https://api.deepseek.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .glm: "https://open.bigmodel.cn/api/paas/v4"
        case .kimi: "https://api.moonshot.cn/v1"
        case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .custom: ""
        }
    }
    static func matching(_ profile: APIProfile) -> Self {
        guard let endpoint = try? APIEndpoint(profile: profile) else { return .custom }
        return allCases.first { service in
            guard service != .custom, service.provider == profile.provider else { return false }
            var candidate = profile
            candidate.endpoint = service.endpoint
            return (try? APIEndpoint(profile: candidate).baseURL) == endpoint.baseURL
        } ?? .custom
    }
}

nonisolated struct APIModel: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var thinking: APIModelThinkingCapability?
}

enum APIConnectionStatus: Equatable {
    case unknown, connecting, catalogAvailable, catalogEmpty, catalogUnsupported, manualConfigured, available, failed(String)
    var title: String {
        switch self {
        case .unknown: String(localized: "未连接")
        case .connecting: String(localized: "连接中…")
        case .catalogAvailable: String(localized: "模型目录可访问")
        case .catalogEmpty: String(localized: "服务未返回模型")
        case .catalogUnsupported: String(localized: "模型目录不可访问")
        case .manualConfigured: String(localized: "手动配置已就绪")
        case .available: String(localized: "最近推理成功")
        case let .failed(message): String(localized: "请求失败：\(message)")
        }
    }

    /// A successful catalog response verifies the connection, including an empty
    /// catalog. Model inference permissions remain a separate status detail.
    var isConnected: Bool {
        switch self {
        case .catalogAvailable, .catalogEmpty, .available: true
        case .unknown, .connecting, .catalogUnsupported, .manualConfigured, .failed: false
        }
    }

    func satisfiesConnectionCheck(for mode: APIModelCatalogMode) -> Bool {
        isConnected || (mode == .manual && self == .manualConfigured)
    }

    var detail: String? {
        switch self {
        case .catalogEmpty: String(localized: "地址已响应，但没有返回可选择的模型。可检查权限，或按服务文档手动填写模型 ID。")
        case .catalogUnsupported: String(localized: "服务未提供可访问的模型目录，请检查 API 根地址和服务协议后重新连接。")
        case .manualConfigured: String(localized: "已按手动模式检查本机配置，尚未验证模型推理；发送后由服务确认。")
        default: nil
        }
    }
}

struct APIConnectionState {
    var status: APIConnectionStatus = .unknown
    var models: [APIModel] = []
    var checkedAt: Date?
    var modelsUpdatedAt: Date?
    // Verification belongs to the current process and configuration. Request
    // failures do not erase it unless credentials were explicitly rejected.
    var permitsGenerationRetry = false
    var retryValidationUpdatedAt: Date?
    var validationStartedAt: Date?
    var authenticationRejectedAt: Date?
}

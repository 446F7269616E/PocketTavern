import Foundation

/// Model catalog and other short requests never use the system credential store.
nonisolated private enum APIRequestTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: ServiceRecipientRedirectPolicy(), delegateQueue: nil)
    }()
}

nonisolated struct APIClient {
    /// Script callers retain the original single-response, body-only contract.
    func generate(
        profile: APIProfile,
        apiKey: String,
        messages: [APIChatMessage],
        generation: GenerationParameters?
    ) async throws -> String {
        let request = try generationRequest(profile: profile, apiKey: apiKey, messages: messages, generation: generation, streaming: false)
        let data = try await perform(request, recipient: ModelServiceRecipient(profile: profile))
        let result = try responseSnapshot(data: data, provider: profile.provider, request: request)
        guard !result.text.isEmpty else { throw APIClientError.invalidResponse }
        return result.text
    }

    /// Shared encoding keeps streamed chat and script generation on the same
    /// endpoint/authentication/parameter contract without retrying a request.
    func generationRequest(
        profile: APIProfile, apiKey: String, messages: [APIChatMessage],
        generation: GenerationParameters?, streaming: Bool
    ) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw APIClientError.missingModel }
        let endpoint = try APIEndpoint(profile: profile)
        let compatibility = profile.compatibilitySettings
        let requestMessages = try processedMessages(messages, profile: profile)
        guard generation?.hasInvalidStopSequences != true else {
            throw APIClientError.invalidConfiguration(String(localized: "停止字符串须为字符串或仅包含字符串的数组。"))
        }
        let stopSequences = try validatedStopSequences(generation?.stopSequences, provider: profile.provider)
        let omitsSampling = compatibility.omitSamplingParameters
        let temperature = omitsSampling ? nil : generation?.temperature
        let topP = omitsSampling ? nil : generation?.topP
        let frequencyPenalty = omitsSampling ? nil : generation?.frequencyPenalty
        let presencePenalty = omitsSampling ? nil : generation?.presencePenalty
        let seed = omitsSampling || generation?.seed == -1 ? nil : generation?.seed
        let topK: Int?
        if profile.provider == .openAICompatible || omitsSampling
            || (profile.provider == .gemini && profile.modelThinking?.modelID == model
                && profile.modelThinking?.supportsTopK == false) { topK = nil }
        else { topK = try validatedTopK(generation?.topK) }
        let encoder = JSONEncoder()
        let body: Data
        let url: URL
        switch profile.provider {
        case .openAICompatible:
            url = endpoint.url(for: "chat/completions")
            let thinking = try compatibleThinking(profile: profile, generation: generation, host: endpoint.baseURL.host ?? "")
            let usesCompletionLimit: Bool
            switch compatibility.outputTokenField {
            case .automatic: usesCompletionLimit = endpoint.baseURL.host?.lowercased() == "api.openai.com"
            case .maxTokens, .omit: usesCompletionLimit = false
            case .maxCompletionTokens: usesCompletionLimit = true
            }
            let outputLimit = compatibility.outputTokenField == .omit ? nil : generation?.maxTokens
            body = try encoder.encode(OpenAIRequest(
                model: model,
                messages: requestMessages.map { OpenAIMessage(role: $0.role.rawValue, content: $0.content) },
                temperature: temperature,
                topP: topP,
                maxTokens: usesCompletionLimit ? nil : outputLimit,
                maxCompletionTokens: usesCompletionLimit ? outputLimit : nil,
                frequencyPenalty: frequencyPenalty,
                presencePenalty: presencePenalty,
                seed: seed,
                stop: stopSequences,
                stream: streaming,
                thinking: thinking.thinking,
                enableThinking: thinking.enabled,
                reasoningEffort: thinking.effort,
                reasoning: thinking.reasoning
            ))
        case .anthropic:
            url = endpoint.url(for: "messages")
            let hasPresetReasoning = generation?.reasoningEffort != nil || generation?.requestThoughts != nil
            let mode = hasPresetReasoning ? .automatic : profile.reasoning?.mode ?? APIReasoningMode.automatic
            let effort = try normalizedReasoningEffort(generation?.reasoningEffort)
            let capability = profile.modelThinking.flatMap { $0.modelID == model ? $0 : nil }
            let maxTokens = generation?.maxTokens ?? 4096
            let thinkingSamplingCompatible = (temperature == nil || temperature == 1)
                && topK == nil && (topP.map { (0.95...1).contains($0) } ?? true)
            var thinking: JSONValue?
            var outputConfig: JSONValue?
            if hasPresetReasoning {
                if generation?.requestThoughts == false || effort == "none" {
                    thinking = .object(["type": .string("disabled")])
                } else if generation?.reasoningEffort != nil, effort == nil {
                    // The preset's explicit Auto leaves the model default in
                    // force; it cannot become this app's fallback token budget.
                    thinking = nil
                } else if effort != nil || generation?.requestThoughts == true {
                    if let capability, !capability.supportsAdaptive && !capability.supportsBudget {
                        throw APIClientError.invalidConfiguration(String(localized: "模型目录未声明支持可配置思考，无法应用此预设的思考设置。"))
                    }
                    if capability?.supportsAdaptive == true {
                        thinking = .object(["type": .string("adaptive"), "display": .string("summarized")])
                        if let effort {
                            outputConfig = .object(["effort": .string(effort == "minimal" ? "low" : effort)])
                        }
                    } else {
                        let budget = try anthropicThinkingBudget(effort: effort, maxTokens: maxTokens, streaming: streaming)
                        thinking = .object(["type": .string("enabled"), "budget_tokens": .number(Double(budget)), "display": .string("summarized")])
                    }
                }
            } else {
                switch mode {
                case .automatic:
                    // Automatic reasoning cannot change a preset's output ceiling
                    // or discard its explicit nondefault sampling controls.
                    if thinkingSamplingCompatible, let capability {
                        if capability.supportsAdaptive {
                            thinking = .object(["type": .string("adaptive"), "display": .string("summarized")])
                        } else if capability.supportsBudget, maxTokens > 1024 {
                            thinking = .object(["type": .string("enabled"), "budget_tokens": .number(1024), "display": .string("summarized")])
                        }
                    }
                case .disabled: thinking = .object(["type": .string("disabled")])
                case .adaptive: thinking = .object(["type": .string("adaptive"), "display": .string("summarized")])
                case .enabled:
                    let budget = profile.reasoning?.budgetTokens ?? 1024
                    guard budget >= 1024, budget < maxTokens else {
                        throw APIClientError.invalidConfiguration(String(localized: "Claude 思考预算须至少为 1024，且小于预设的最大输出 token 数（当前为 \(maxTokens)）。"))
                    }
                    thinking = .object(["type": .string("enabled"), "budget_tokens": .number(Double(budget)), "display": .string("summarized")])
                }
            }
            let input = try protocolInput(requestMessages, useSystemPrompt: generation?.anthropicUseSystemPrompt ?? true)
            // Thinking keeps the provider's default temperature/top-k, while
            // the fixed API version accepts top-p in the narrower 0.95...1 range.
            let usesThinking = ["enabled", "adaptive"].contains(thinking?["type"]?.stringValue ?? "")
            guard !usesThinking || thinkingSamplingCompatible else {
                throw APIClientError.invalidConfiguration(String(localized: "Claude 思考模式不能使用非默认 temperature 或 top_k，top_p 须在 0.95 到 1 之间。请调整预设或思考设置。"))
            }
            body = try encoder.encode(AnthropicRequest(
                model: model,
                system: input.system,
                messages: input.messages.map {
                    AnthropicMessage(role: $0.role == .assistant ? "assistant" : "user", content: $0.content)
                },
                maxTokens: maxTokens,
                temperature: usesThinking ? nil : temperature,
                topP: topP,
                topK: usesThinking ? nil : topK,
                stopSequences: stopSequences,
                stream: streaming,
                thinking: thinking,
                outputConfig: outputConfig
            ))
        case .gemini:
            let modelID = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
            guard !modelID.isEmpty else { throw APIClientError.missingModel }
            let resource = "models/\(modelID):\(streaming ? "streamGenerateContent" : "generateContent")"
            guard var components = URLComponents(url: endpoint.url(for: resource), resolvingAgainstBaseURL: false) else {
                throw APIClientError.invalidEndpoint
            }
            if streaming { components.queryItems = [.init(name: "alt", value: "sse")] }
            guard let resolvedURL = components.url else { throw APIClientError.invalidEndpoint }
            url = resolvedURL
            let thinkingConfig = try geminiThinking(profile: profile, generation: generation, model: model)
            let input = try protocolInput(requestMessages, useSystemPrompt: generation?.geminiUseSystemPrompt ?? true)
            body = try encoder.encode(GeminiRequest(
                systemInstruction: input.system.map { GeminiContent(parts: [GeminiPart(text: $0)]) },
                contents: input.messages.map {
                    GeminiContent(role: $0.role == .assistant ? "model" : "user", parts: [GeminiPart(text: $0.content)])
                },
                generationConfig: GeminiGenerationConfig(
                    temperature: temperature, topP: topP, topK: topK,
                    maxOutputTokens: generation?.maxTokens, stopSequences: stopSequences, seed: seed,
                    frequencyPenalty: frequencyPenalty, presencePenalty: presencePenalty,
                    thinkingConfig: thinkingConfig
                )
            ))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15 * 60)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        try profile.applyAuthentication(to: &request, apiKey: key)
        return request
    }

    /// Only leading system messages can become a provider-wide instruction.
    /// Later system injections retain their position and use the provider's
    /// user role; the older Claude API and Gemini have no in-chat system role.
    /// An omitted switch keeps this app's existing enabled default.
    private func protocolInput(_ messages: [APIChatMessage], useSystemPrompt: Bool)
        throws -> (system: String?, messages: ArraySlice<APIChatMessage>) {
        let leadingCount = useSystemPrompt ? messages.prefix { $0.role == .system }.count : 0
        let system = messages.prefix(leadingCount).map(\.content).joined(separator: "\n\n")
        let conversation = messages.dropFirst(leadingCount)
        guard conversation.contains(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw APIClientError.invalidConfiguration(String(localized: "当前协议需要至少一条非空对话消息，不能只发送独立系统提示词。"))
        }
        return (system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : system, conversation)
    }

    /// These converters are opt-in connection settings. The default preserves
    /// every role and boundary until the selected provider's required mapping.
    private func processedMessages(_ messages: [APIChatMessage], profile: APIProfile) throws -> [APIChatMessage] {
        guard messages.contains(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw APIClientError.invalidConfiguration(String(localized: "生成请求需要至少一条非空消息。"))
        }
        switch profile.compatibilitySettings.promptProcessing {
        case .none: return messages
        case .singleUser:
            return [.init(role: .user, content: messages.map(\.content).joined(separator: "\n\n"))]
        case .merge: return mergingConsecutiveRoles(messages)
        case .semiStrict, .strict:
            let leadingCount = messages.prefix { $0.role == .system }.count
            var mapped = messages.enumerated().map { index, message in
                APIChatMessage(role: message.role == .system && index >= leadingCount ? .user : message.role,
                               content: message.content)
            }
            if profile.compatibilitySettings.promptProcessing == .strict,
               let firstDialogue = mapped.firstIndex(where: { $0.role != .system }),
               mapped[firstDialogue].role == .assistant {
                // ST's documented strict-mode placeholder is used only after
                // the user explicitly selects this converter.
                mapped.insert(.init(role: .user, content: "[Start a new chat]"), at: firstDialogue)
            }
            return mergingConsecutiveRoles(mapped)
        }
    }

    private func mergingConsecutiveRoles(_ messages: [APIChatMessage]) -> [APIChatMessage] {
        var merged: [APIChatMessage] = []
        var currentRole: ChatMessage.Role?
        var parts: [String] = []
        for message in messages {
            if let currentRole, currentRole != message.role {
                merged.append(.init(role: currentRole, content: parts.joined(separator: "\n\n")))
                parts.removeAll(keepingCapacity: true)
            }
            currentRole = message.role
            parts.append(message.content)
        }
        if let currentRole { merged.append(.init(role: currentRole, content: parts.joined(separator: "\n\n"))) }
        return merged
    }

    private func anthropicThinkingBudget(effort: String?, maxTokens: Int, streaming: Bool) throws -> Int {
        guard maxTokens > 1024 else {
            throw APIClientError.invalidConfiguration(String(localized: "当前输出上限不足以容纳 Claude 思考预算，请提高预设上限或保留 Auto。"))
        }
        let ratio: Double
        switch effort {
        case nil, "minimal": ratio = 0
        case "low": ratio = 0.15
        case "medium": ratio = 0.25
        case "high": ratio = 0.5
        case "max": ratio = 0.95
        default:
            throw APIClientError.invalidConfiguration(String(localized: "此思考强度无法映射到 Claude 固定预算模式。"))
        }
        let budget = max(1024, Int(Double(maxTokens) * ratio))
        return streaming ? budget : min(budget, 21_333)
    }

    private func geminiThinking(profile: APIProfile, generation: GenerationParameters?, model: String) throws -> JSONValue? {
        let hasPresetChoice = generation?.reasoningEffort != nil || generation?.requestThoughts != nil
        let mode = hasPresetChoice ? .automatic : profile.reasoning?.mode ?? APIReasoningMode.automatic
        let effort = try normalizedReasoningEffort(generation?.reasoningEffort)
        let capability = profile.modelThinking.flatMap { $0.modelID == model ? $0 : nil }
        let requested = generation?.requestThoughts ?? (mode == .automatic ? nil : mode != .disabled)
        if capability?.supportsThinking == false {
            guard requested != true, effort == nil || effort == "none" else {
                throw APIClientError.invalidConfiguration(String(localized: "模型目录声明不支持思考，无法应用此预设的思考设置。"))
            }
            return nil
        }
        var fields: [String: JSONValue] = [:]
        if let requested { fields["includeThoughts"] = .bool(requested) }
        else if capability?.supportsThinking == true { fields["includeThoughts"] = .bool(true) }
        if let effort {
            switch profile.compatibilitySettings.geminiThinkingParameter {
            case .automatic:
                throw APIClientError.invalidConfiguration(String(localized: "Gemini 思考强度需要明确选择预算或等级参数格式，不能根据模型名称猜测。"))
            case .level:
                guard effort != "none" else {
                    throw APIClientError.invalidConfiguration(String(localized: "Gemini 等级格式不支持 none，请使用 min 或选择预算格式。"))
                }
                fields["thinkingLevel"] = .string((effort == "max" ? "high" : effort).uppercased())
            case .budget:
                if effort == "none" || effort == "minimal" { fields["thinkingBudget"] = .number(0) }
                else {
                    guard let output = generation?.maxTokens, output > 0 else {
                        throw APIClientError.invalidConfiguration(String(localized: "Gemini 预算格式需要预设提供大于 0 的输出上限。"))
                    }
                    let ratio: Double
                    switch effort {
                    case "low": ratio = 0.15
                    case "medium": ratio = 0.25
                    case "high": ratio = 0.5
                    case "xhigh", "max": ratio = 1
                    default: ratio = 0
                    }
                    guard let budget = Int(exactly: (Double(output) * ratio).rounded(.down)) else {
                        throw APIClientError.invalidConfiguration(String(localized: "Gemini 思考预算超出可表示的范围。"))
                    }
                    fields["thinkingBudget"] = .number(Double(budget))
                }
            }
        }
        return fields.isEmpty ? nil : .object(fields)
    }

    private func validatedStopSequences(_ sequences: [String]?, provider: APIProvider) throws -> [String]? {
        guard let sequences else { return nil }
        guard !sequences.contains(where: \.isEmpty) else {
            throw APIClientError.invalidConfiguration(String(localized: "停止字符串不能包含空字符串。"))
        }
        let maximum: Int? = switch provider {
        case .openAICompatible: 4
        case .gemini: 5
        case .anthropic: nil
        }
        if let maximum, sequences.count > maximum {
            throw APIClientError.invalidConfiguration(String(localized: "当前服务协议最多支持 \(maximum) 个停止字符串，预设包含 \(sequences.count) 个；请精简后重试。"))
        }
        return sequences
    }

    private func validatedTopK(_ value: Int?) throws -> Int? {
        guard let value else { return nil }
        // Imported presets use 0/-1 to leave top-k sampling disabled. Preserve
        // that choice without replacing it with a lower-priority raw alias.
        guard value >= -1 else {
            throw APIClientError.invalidConfiguration(String(localized: "top_k 须为正整数，或使用 0/-1 表示不设置。"))
        }
        return value > 0 ? value : nil
    }

    private func compatibleThinking(profile: APIProfile, generation: GenerationParameters?, host: String)
        throws -> (thinking: JSONValue?, enabled: Bool?, effort: String?, reasoning: JSONValue?) {
        let host = host.lowercased()
        let hasPresetChoice = generation?.reasoningEffort != nil || generation?.requestThoughts != nil
        let mode = hasPresetChoice ? .automatic : profile.reasoning?.mode ?? APIReasoningMode.automatic
        let effort = try normalizedReasoningEffort(generation?.reasoningEffort)
        let requested = generation?.requestThoughts ?? (mode == .automatic ? nil : mode != .disabled)
        let thinkingTypeHosts: Set<String> = ["api.deepseek.com", "api.z.ai", "open.bigmodel.cn",
                                              "api.moonshot.ai", "api.moonshot.cn"]
        if thinkingTypeHosts.contains(host) {
            // Shared presets retain settings for several providers. The
            // documented binary-only integrations consume their own switch,
            // not an effort intended for another service.
            let providerEffort = host == "api.deepseek.com" ? effort : nil
            let enabled = providerEffort == "none" ? false : requested
            let thinking = enabled.map { JSONValue.object(["type": .string($0 ? "enabled" : "disabled")]) }
            return (thinking, nil, enabled == false ? nil : providerEffort, nil)
        }
        let dashScopeHosts: Set<String> = ["dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com", "dashscope-us.aliyuncs.com", "cn-hongkong.dashscope.aliyuncs.com"]
        if dashScopeHosts.contains(host) || host.hasSuffix(".maas.aliyuncs.com") {
            return (nil, requested, nil, nil)
        }
        if host == "openrouter.ai" {
            var reasoning: [String: JSONValue] = [:]
            if let requested { reasoning["exclude"] = .bool(!requested) }
            if (requested == false && effort == "minimal") || effort == "none" || mode == .disabled {
                reasoning["enabled"] = .bool(false)
            } else if let effort {
                reasoning["effort"] = .string(effort)
            } else if requested == true {
                reasoning["enabled"] = .bool(true)
            }
            return (nil, nil, nil, reasoning.isEmpty ? nil : .object(reasoning))
        }
        if let effort { return (nil, nil, effort, nil) }
        if host == "api.openai.com" {
            // Enabling reasoning leaves its model-specific default unchanged;
            // an explicit disable asks the service to validate "none".
            return (nil, nil, mode == .disabled ? "none" : nil, nil)
        }
        guard mode == .automatic else {
            throw APIClientError.invalidConfiguration(String(localized: "自定义服务未声明思考参数格式，请在预设中明确设置 reasoning_effort，或保留模型默认。"))
        }
        // A visibility preference alone does not establish an unknown custom
        // gateway's thinking dialect. Only an explicit effort opts into that
        // standard OpenAI-compatible request field.
        return (nil, nil, nil, nil)
    }

    private func normalizedReasoningEffort(_ value: String?) throws -> String? {
        guard let value else { return nil }
        let effort = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["auto", "min", "minimal", "none", "low", "medium", "high", "xhigh", "max"].contains(effort) else {
            throw APIClientError.invalidConfiguration(String(localized: "预设的 reasoning_effort 值不受支持。"))
        }
        return effort == "auto" ? nil : effort == "min" ? "minimal" : effort
    }

    func perform(_ request: URLRequest, recipient: ModelServiceRecipient, previewID: UUID? = nil) async throws -> Data {
        try Task.checkCancellation()
        let delegate = try await ModelServiceConsent.shared.transportDelegate(for: request.url, recipient: recipient, previewID: previewID)
        try Task.checkCancellation()
        let (data, response) = try await APIRequestTransport.session.data(for: request, delegate: delegate)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw responseError(data: data, status: http.statusCode, request: request) }
        return data
    }

    func responseError(data: Data, status: Int, request: URLRequest) -> APIClientError {
        let raw = try? JSONValue.decode(data: data)
        let message = raw?.value(at: ["error", "message"])?.stringValue
            ?? raw?["error"]?.stringValue
            ?? raw?["message"]?.stringValue
            ?? String(decoding: data, as: UTF8.self)
        return .server(status: status, message: redactedMessage(message, request: request))
    }

    func redactedMessage(_ message: String, request: URLRequest) -> String {
        APIErrorRedaction.message(message, request: request)
    }
}

nonisolated private struct OpenAIRequest: Encodable {
    let model: String
    let messages: [OpenAIMessage]
    let temperature: Double?
    let topP: Double?
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let seed: Int?
    let stop: [String]?
    let stream: Bool
    let thinking: JSONValue?
    let enableThinking: Bool?
    let reasoningEffort: String?
    let reasoning: JSONValue?

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, stream, thinking, seed, stop, reasoning
        case topP = "top_p", maxTokens = "max_tokens", maxCompletionTokens = "max_completion_tokens"
        case frequencyPenalty = "frequency_penalty", presencePenalty = "presence_penalty"
        case enableThinking = "enable_thinking", reasoningEffort = "reasoning_effort"
    }
}

nonisolated private struct OpenAIMessage: Encodable { let role: String; let content: String }
nonisolated private struct AnthropicRequest: Encodable {
    let model: String
    let system: String?
    let messages: [AnthropicMessage]
    let maxTokens: Int
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let stopSequences: [String]?
    let stream: Bool
    let thinking: JSONValue?
    let outputConfig: JSONValue?
    enum CodingKeys: String, CodingKey {
        case model, system, messages, temperature, stream, thinking
        case outputConfig = "output_config"
        case maxTokens = "max_tokens", topP = "top_p", topK = "top_k", stopSequences = "stop_sequences"
    }
}
nonisolated private struct AnthropicMessage: Encodable { let role: String; let content: String }
nonisolated private struct GeminiRequest: Encodable { let systemInstruction: GeminiContent?; let contents: [GeminiContent]; let generationConfig: GeminiGenerationConfig }
nonisolated private struct GeminiContent: Encodable { var role: String? = nil; let parts: [GeminiPart] }
nonisolated private struct GeminiPart: Encodable { let text: String }
nonisolated private struct GeminiGenerationConfig: Encodable {
    let temperature: Double?
    let topP: Double?
    let topK: Int?
    let maxOutputTokens: Int?
    let stopSequences: [String]?
    let seed: Int?
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let thinkingConfig: JSONValue?
}

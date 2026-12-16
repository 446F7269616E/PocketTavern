import Foundation

/// A complete snapshot of the provider's output received so far. Reasoning is
/// only the separate text the provider exposes, never inferred from the answer.
nonisolated struct APIStreamUpdate: Sendable, Equatable {
    let output: GenerationTextBuffer
    let thought: GenerationTextBuffer
    var isComplete: Bool
    var responseModel: String?

    var text: String { output.fullText }
    var reasoning: String { thought.fullText }

    init(output: GenerationTextBuffer, thought: GenerationTextBuffer, isComplete: Bool, responseModel: String? = nil) {
        self.output = output
        self.thought = thought
        self.isComplete = isComplete
        self.responseModel = responseModel
    }

    init(text: String, reasoning: String, isComplete: Bool, responseModel: String? = nil) {
        var output = GenerationTextBuffer()
        var thought = GenerationTextBuffer()
        output.append(text)
        thought.append(reasoning)
        self.init(output: output, thought: thought, isComplete: isComplete, responseModel: responseModel)
    }
}

extension GenerationTextBuffer {
    /// Append-only buffers identify replacements explicitly. Only inspect the
    /// chunks added since the previous snapshot and its bounded mutable tail.
    func appendedText(since previous: GenerationTextBuffer) -> String? {
        guard id == previous.id, replacementRevision == previous.replacementRevision,
              revision >= previous.revision, chunks.count >= previous.chunks.count,
              utf16Count >= previous.utf16Count else { return nil }
        guard revision != previous.revision else { return "" }
        let suffix = chunks.dropFirst(previous.chunks.count).map(\.text).joined() + tail
        let offset = previous.tail.utf16.count
        guard offset <= suffix.utf16.count else { return nil }
        return (suffix as NSString).substring(from: offset)
    }
}

nonisolated enum APIStreamingError: LocalizedError, Sendable {
    case interrupted
    case firstContentTimeout
    case invalidEvent
    case responseTooLarge
    case unsupportedToolCall
    case truncated
    case contextLimitExceeded
    case unrecognizedFinishReason(String)
    case blocked(String)
    case serverMessage(String)

    /// Protocol EOF, malformed events and provider errors describe this response.
    /// They do not prove that the underlying connection has been lost. Explicit
    /// URLSession transport failures and HTTP authentication are handled apart.
    var invalidatesConnection: Bool {
        switch self {
        case .unsupportedToolCall, .truncated, .contextLimitExceeded, .unrecognizedFinishReason, .blocked,
             .interrupted, .firstContentTimeout, .invalidEvent, .responseTooLarge, .serverMessage: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .firstContentTimeout: String(localized: "模型服务在 120 秒内未返回正文或思考内容，请检查 API 地址、服务协议和网络后重试。")
        case .interrupted: String(localized: "服务未返回完整的回复结束标记，已保留收到的内容。")
        case .invalidEvent: String(localized: "服务返回了无法读取的流式事件，已保留收到的内容。")
        case .responseTooLarge: String(localized: "服务返回的单条事件或响应过大，已停止接收并保留收到的内容。")
        case .unsupportedToolCall: String(localized: "模型请求了工具调用，当前聊天尚未接入工具执行。已保留收到的内容。")
        case .truncated: String(localized: "模型达到输出长度上限，回复尚未完整结束。已保留收到的内容。")
        case .contextLimitExceeded: String(localized: "模型达到上下文长度上限，回复尚未完整结束。已保留收到的内容。")
        case let .unrecognizedFinishReason(reason): String(localized: "服务返回了未识别的回复结束原因：\(reason)。已保留收到的内容。")
        case let .blocked(reason): String(localized: "服务停止了本次回复：\(reason)")
        case let .serverMessage(message): String(localized: "流式请求失败：\(message)")
        }
    }
}

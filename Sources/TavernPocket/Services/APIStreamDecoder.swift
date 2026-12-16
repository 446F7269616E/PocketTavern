import Foundation

/// The network consumer and deterministic fixtures share this byte decoder.
/// Transport chunks have no semantic meaning; UTF-8 is decoded only after SSE
/// framing completes a line. NDJSON is accepted only when the response declares
/// its media type; an ordinary JSON response stays a single-response fallback.
nonisolated struct APIStreamDecoder {
    private var framing = SSEDecoder()
    private let parser: APIStreamParser
    private var mode = APIStreamBodyMode.undecided
    private var prelude: [UInt8] = []
    private var jsonBody = Data()
    private var jsonLines = APIJSONLineDecoder()
    private(set) var isTerminal = false
    private var terminalFailure: APIStreamingError?
    private var hasUnsupportedToolCall = false

    init(provider: APIProvider, request: URLRequest, contentType: String? = nil) {
        parser = APIStreamParser(provider: provider, request: request)
        let mediaType = contentType?.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased()
        if mediaType == "application/x-ndjson" || mediaType == "application/ndjson" { mode = .ndjson }
    }

    mutating func consume(_ byte: UInt8) throws -> APIStreamFragment? {
        guard !isTerminal else { return nil }
        switch mode {
        case .undecided:
            prelude.append(byte)
            guard prelude.count <= 64 * 1_024 else { throw APIStreamingError.invalidEvent }
            guard !APIStreamBodyMode.isWhitespace(byte) else { return nil }
            guard let kind = APIStreamBodyMode.detect(prelude) else { return nil }
            mode = kind
            if kind == .json { jsonBody.append(contentsOf: prelude) }
            else { for initial in prelude { _ = try framing.consume(initial) } }
            prelude.removeAll(keepingCapacity: false)
            return nil
        case .json:
            guard jsonBody.count < 16 * 1_024 * 1_024 else { throw APIStreamingError.responseTooLarge }
            jsonBody.append(byte)
            return nil
        case .sse:
            guard let event = try framing.consume(byte) else { return nil }
            return settle(try parser.event(event))
        case .ndjson:
            guard let line = try jsonLines.consume(byte) else { return nil }
            return settle(try parser.event(SSEEvent(name: "message", data: line)))
        }
    }

    mutating func finish() throws -> APIStreamFragment {
        guard !isTerminal else { return .init(isComplete: terminalFailure == nil, failure: terminalFailure) }
        if mode == .ndjson, let lastLine = try jsonLines.finish() {
            var fragment = try parser.event(SSEEvent(name: "message", data: lastLine))
            if !fragment.isComplete && fragment.failure == nil { fragment.failure = .interrupted }
            return settle(fragment)
        }
        guard mode == .json else { throw APIStreamingError.interrupted }
        let raw: JSONValue
        do { raw = try JSONValue.decode(data: jsonBody) }
        catch { throw APIStreamingError.invalidEvent }
        let fragment = settle(try parser.response(raw))
        jsonBody.removeAll(keepingCapacity: false)
        return fragment
    }

    private mutating func settle(_ fragment: APIStreamFragment) -> APIStreamFragment {
        var fragment = fragment
        hasUnsupportedToolCall = hasUnsupportedToolCall || fragment.hasUnsupportedToolCall
        // Tool arguments are not answer text, but seeing their first delta is
        // not the end of this response. Keep later answer/thinking blocks and
        // settle the unsupported feature at the provider's real terminal event.
        // A declared truncation/filter/context failure retains its own reason.
        if hasUnsupportedToolCall, fragment.isComplete, fragment.failure == nil {
            fragment.failure = .unsupportedToolCall
        }
        isTerminal = fragment.isComplete || fragment.failure != nil
        terminalFailure = fragment.failure
        return fragment
    }
}

nonisolated enum APIStreamBodyMode: Equatable {
    case undecided, json, sse, ndjson

    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 9 || byte == 10 || byte == 13 || byte == 32
    }

    static func detect(_ prefix: [UInt8]) -> Self? {
        let bom: [UInt8] = [0xef, 0xbb, 0xbf]
        if prefix.count < bom.count, Array(bom.prefix(prefix.count)) == prefix { return nil }
        var index = prefix.starts(with: bom) ? bom.count : 0
        while index < prefix.count, isWhitespace(prefix[index]) { index += 1 }
        guard index < prefix.count else { return nil }
        return prefix[index] == 123 || prefix[index] == 91 ? .json : .sse
    }
}

/// Explicitly declared NDJSON uses one UTF-8 JSON record per LF/CRLF line.
/// Empty keepalive lines are ignored. A valid final record without a newline
/// is retained at EOF, but still needs the provider's terminal marker.
nonisolated private struct APIJSONLineDecoder {
    private var line: [UInt8] = []
    private var isFirstLine = true
    private static let maximumRecordBytes = 8 * 1_024 * 1_024

    mutating func consume(_ byte: UInt8) throws -> String? {
        if byte == 10 { return try takeLine() }
        guard line.count < Self.maximumRecordBytes else { throw APIStreamingError.responseTooLarge }
        line.append(byte)
        return nil
    }

    mutating func finish() throws -> String? { try takeLine() }

    private mutating func takeLine() throws -> String? {
        defer { line.removeAll(keepingCapacity: true); isFirstLine = false }
        if line.last == 13 { line.removeLast() }
        if isFirstLine, line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        guard let value = String(bytes: line, encoding: .utf8) else { throw APIStreamingError.invalidEvent }
        return value.trimmingCharacters(in: .whitespaces).isEmpty ? nil : value
    }
}

nonisolated struct APIStreamFragment {
    var text = ""
    var reasoning = ""
    var isComplete = false
    var failure: APIStreamingError?
    var responseModel: String?
    var hasUnsupportedToolCall = false
}

/// Maps only provider-declared answer/reasoning fields. Tool calls and encrypted
/// signatures cannot be converted into an assistant answer by this text client.
nonisolated struct APIStreamParser {
    private enum Frame {
        case event, batchElement, singleResponse
    }

    let provider: APIProvider
    let request: URLRequest

    func event(_ event: SSEEvent) throws -> APIStreamFragment {
        if ["ping", "keepalive"].contains(event.name) { return .init() }
        let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" { return APIStreamFragment(isComplete: true) }
        guard !payload.isEmpty else {
            if event.name == "error" { throw APIStreamingError.serverMessage(String(localized: "服务未提供错误详情。")) }
            return .init()
        }
        let raw: JSONValue
        do { raw = try JSONValue.decode(data: Data(event.data.utf8)) }
        catch {
            if event.name == "error" { throw APIStreamingError.serverMessage(redacted(event.data)) }
            throw APIStreamingError.invalidEvent
        }
        if raw["type"]?.stringValue == "ping", declaredError(raw, eventName: event.name) == nil { return .init() }
        return try providerFragment(raw, frame: .event, eventName: event.name)
    }

    func response(_ raw: JSONValue) throws -> APIStreamFragment {
        var result: APIStreamFragment
        if let rows = raw.arrayValue {
            guard !rows.isEmpty else { throw APIStreamingError.invalidEvent }
            result = APIStreamFragment()
            for row in rows {
                let fragment: APIStreamFragment
                do { fragment = try providerFragment(row, frame: .batchElement) }
                catch let failure as APIStreamingError { result.failure = failure; break }
                catch { result.failure = .invalidEvent; break }
                result.text += fragment.text
                result.reasoning += fragment.reasoning
                result.hasUnsupportedToolCall = result.hasUnsupportedToolCall || fragment.hasUnsupportedToolCall
                if let model = fragment.responseModel { result.responseModel = model }
                if fragment.isComplete || fragment.failure != nil {
                    result.isComplete = fragment.isComplete
                    result.failure = fragment.failure
                    break
                }
            }
        } else { result = try providerFragment(raw, frame: .singleResponse) }
        if result.hasUnsupportedToolCall, result.isComplete, result.failure == nil {
            result.failure = .unsupportedToolCall
        }
        if !result.isComplete, result.failure == nil { result.failure = .interrupted }
        return result
    }

    private func providerFragment(_ raw: JSONValue, frame: Frame, eventName: String? = nil) throws -> APIStreamFragment {
        let failure = declaredError(raw, eventName: eventName)
        var result: APIStreamFragment
        do {
            switch provider {
            case .openAICompatible: result = try openAI(raw, frame: frame)
            case .anthropic:
                let type = raw["type"]?.stringValue
                let batchedEvent = frame == .batchElement && type != nil && type != "message" && raw["content"] == nil
                if frame == .event || batchedEvent {
                    result = anthropicEvent(raw, eventName: eventName ?? "message")
                } else {
                    guard let parts = raw["content"]?.arrayValue else { throw APIStreamingError.invalidEvent }
                    result = anthropicParts(parts)
                    if let reason = raw["stop_reason"]?.stringValue, !reason.isEmpty {
                        let terminal = anthropicTermination(reason)
                        result.isComplete = terminal.isComplete
                        if let failure = terminal.failure { result.failure = failure }
                    }
                }
            case .gemini: result = try gemini(raw)
            }
        } catch {
            // Error-only envelopes need no choices/content. When a gateway
            // does include partial output, keep it before returning its error.
            guard failure != nil else { throw error }
            result = .init()
        }
        if let failure { applyDeclaredFailure(failure, to: &result) }
        result.responseModel = responseModel(raw)
        return result
    }

    private func responseModel(_ raw: JSONValue) -> String? {
        let value: String?
        switch provider {
        case .openAICompatible: value = raw["model"]?.stringValue ?? raw["response"]?["model"]?.stringValue
        case .anthropic: value = raw["model"]?.stringValue ?? raw["message"]?["model"]?.stringValue
        case .gemini: value = raw["modelVersion"]?.stringValue
        }
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return String(redacted(value).prefix(512))
    }

    private func openAI(_ raw: JSONValue, frame: Frame) throws -> APIStreamFragment {
        guard let choices = raw["choices"]?.arrayValue else { throw APIStreamingError.invalidEvent }
        // A usage-only trailing chunk has no choices. It adds no answer text.
        guard let choice = primaryCandidate(in: choices) else {
            if frame != .singleResponse { return .init() }
            throw APIStreamingError.invalidEvent
        }
        let fields = frame == .event ? ["delta", "message"] : ["message", "delta"]
        let body = fields.lazy.compactMap { key -> JSONValue? in
            guard choice[key]?.objectValue != nil else { return nil }
            return choice[key]
        }.first
        let content = compatibleContent(body?["content"])
        var result = APIStreamFragment(
            text: content.text,
            reasoning: compatibleReasoning(body, contentReasoning: content.reasoning)
        )
        if let refusal = body?["refusal"]?.stringValue, !refusal.isEmpty { result.text += refusal }
        if let reason = choice["finish_reason"]?.stringValue, !reason.isEmpty {
            switch reason {
            case "stop": result.isComplete = true
            case "tool_calls", "function_call": result.failure = .unsupportedToolCall
            case "length": result.failure = .truncated
            case "content_filter": result.failure = .blocked("content_filter")
            case "error": result.failure = .serverMessage(String(localized: "模型未能完成回复。"))
            default: result.failure = .unrecognizedFinishReason(redacted(reason))
            }
        }
        if body?["tool_calls"]?.arrayValue?.isEmpty == false || body?["function_call"]?.objectValue != nil {
            result.hasUnsupportedToolCall = true
        }
        if let failure = declaredError(choice) { applyDeclaredFailure(failure, to: &result) }
        return result
    }

    private func anthropicEvent(_ raw: JSONValue, eventName: String) -> APIStreamFragment {
        switch raw["type"]?.stringValue ?? eventName {
        case "message_start": return anthropicParts(raw["message"]?["content"]?.arrayValue ?? [])
        case "content_block_start": return anthropicParts(raw["content_block"].map { [$0] } ?? [])
        case "content_block_delta":
            let delta = raw["delta"]
            switch delta?["type"]?.stringValue {
            case "text_delta": return .init(text: delta?["text"]?.stringValue ?? "")
            case "thinking_delta": return .init(reasoning: delta?["thinking"]?.stringValue ?? "")
            case "input_json_delta": return .init(hasUnsupportedToolCall: true)
            default: return .init()
            }
        case "message_delta":
            guard let reason = raw["delta"]?["stop_reason"]?.stringValue, !reason.isEmpty else { return .init() }
            let terminal = anthropicTermination(reason)
            return .init(failure: terminal.failure)
        case "message_stop": return .init(isComplete: true)
        default: return .init()
        }
    }

    private func anthropicParts(_ parts: [JSONValue]) -> APIStreamFragment {
        var result = APIStreamFragment()
        for part in parts {
            switch part["type"]?.stringValue {
            case "text": result.text += part["text"]?.stringValue ?? ""
            case "thinking": result.reasoning += part["thinking"]?.stringValue ?? ""
            case "tool_use", "server_tool_use": result.hasUnsupportedToolCall = true
            default: break
            }
        }
        return result
    }

    private func anthropicTermination(_ reason: String) -> APIStreamFragment {
        switch reason {
        case "end_turn", "stop_sequence": .init(isComplete: true)
        case "tool_use", "pause_turn": .init(failure: .unsupportedToolCall)
        case "max_tokens": .init(failure: .truncated)
        case "model_context_window_exceeded": .init(failure: .contextLimitExceeded)
        case "refusal": .init(failure: .blocked("refusal"))
        default: .init(failure: .unrecognizedFinishReason(redacted(reason)))
        }
    }

    private func gemini(_ raw: JSONValue) throws -> APIStreamFragment {
        if let blocked = raw["promptFeedback"]?["blockReason"]?.stringValue, !blocked.isEmpty, blocked != "BLOCK_REASON_UNSPECIFIED" {
            return .init(failure: .blocked(redacted(blocked)))
        }
        guard let candidates = raw["candidates"]?.arrayValue else {
            // Some services send usage-only SSE chunks before the terminator.
            if raw["usageMetadata"] != nil { return .init() }
            throw APIStreamingError.invalidEvent
        }
        guard let candidate = primaryCandidate(in: candidates) else {
            return .init()
        }
        var result = APIStreamFragment()
        for part in candidate["content"]?["parts"]?.arrayValue ?? [] {
            if part["thought"]?.boolValue == true { result.reasoning += part["text"]?.stringValue ?? "" }
            else { result.text += part["text"]?.stringValue ?? "" }
            if part["functionCall"]?.objectValue != nil { result.hasUnsupportedToolCall = true }
        }
        if let reason = candidate["finishReason"]?.stringValue, !reason.isEmpty, reason != "FINISH_REASON_UNSPECIFIED" {
            switch reason {
            case "STOP": result.isComplete = true
            case "MAX_TOKENS": result.failure = .truncated
            case "SAFETY", "RECITATION", "LANGUAGE", "OTHER", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": result.failure = .blocked(redacted(reason))
            case "MALFORMED_FUNCTION_CALL", "UNEXPECTED_TOOL_CALL": result.failure = .unsupportedToolCall
            default: result.failure = .unrecognizedFinishReason(redacted(reason))
            }
        }
        return result
    }

    /// Each stream chunk can contain only a subset of candidates. A chunk for
    /// index 1 must not append to, or terminate, the displayed index-0 answer.
    /// Older compatible services may omit indices for their one candidate.
    private func primaryCandidate(in candidates: [JSONValue]) -> JSONValue? {
        candidates.first(where: { $0["index"]?.intValue == 0 })
            ?? candidates.first(where: { $0["index"] == nil || $0["index"] == .null })
    }

    private func text(_ value: JSONValue?) -> String {
        if let string = value?.stringValue { return string }
        return value?.arrayValue?.compactMap { $0["text"]?.stringValue ?? $0["text"]?["value"]?.stringValue }.joined() ?? ""
    }

    private func compatibleContent(_ value: JSONValue?) -> (text: String, reasoning: String) {
        if let string = value?.stringValue { return (string, "") }
        var output = "", reasoning = ""
        for part in value?.arrayValue ?? [] {
            if part["type"]?.stringValue == "thinking" {
                reasoning += text(part["thinking"])
            } else {
                output += part["text"]?.stringValue ?? part["text"]?["value"]?.stringValue ?? ""
            }
        }
        return (output, reasoning)
    }

    private func compatibleReasoning(_ body: JSONValue?, contentReasoning: String) -> String {
        // Gateways can expose the same trace through several aliases. Select
        // one representation per delta rather than duplicating mirrored text.
        for key in ["reasoning_content", "reasoning"] {
            let value = text(body?[key])
            if !value.isEmpty { return value }
        }
        var details = ""
        for part in body?["reasoning_details"]?.arrayValue ?? [] {
            switch part["type"]?.stringValue {
            case "reasoning.text": details += part["text"]?.stringValue ?? ""
            case "reasoning.summary": details += part["summary"]?.stringValue ?? ""
            default: break // Encrypted data and signatures are not display text.
            }
        }
        return details.isEmpty ? contentReasoning : details
    }

    private func declaredError(_ raw: JSONValue, eventName: String? = nil) -> APIStreamingError? {
        guard eventName == "error" || raw["type"]?.stringValue == "error"
                || (raw["error"] != nil && raw["error"] != .null) else { return nil }
        let error = raw["error"]
        let type = error?["metadata"]?["error_type"]?.stringValue ?? error?["error_type"]?.stringValue
            ?? error?["code"]?.stringValue ?? error?["type"]?.stringValue
        switch type {
        case "context_length_exceeded": return .contextLimitExceeded
        case "max_tokens_exceeded": return .truncated
        default:
            let message = error?["message"]?.stringValue ?? error?.stringValue ?? raw["message"]?.stringValue
                ?? String(localized: "服务返回错误事件。")
            return .serverMessage(redacted(message))
        }
    }

    private func applyDeclaredFailure(_ failure: APIStreamingError, to result: inout APIStreamFragment) {
        switch result.failure {
        case nil, .serverMessage?, .unrecognizedFinishReason?: result.failure = failure
        default: break // Keep the selected candidate's explicit terminal cause.
        }
    }

    private func redacted(_ message: String) -> String { APIErrorRedaction.message(message, request: request) }
}

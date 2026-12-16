import Foundation
import XCTest
#if canImport(TavernPocketCore)
@testable import TavernPocketCore
#else
@testable import TavernPocket
#endif

final class StreamingTests: XCTestCase {
    private let request = URLRequest(url: URL(string: "https://fixture.invalid/v1/chat")!)

    private func event(_ text: String, thought: String? = nil, finish: String? = nil) throws -> String {
        var delta: [String: Any] = ["content": text]
        if let thought { delta["reasoning_content"] = thought }
        var choice: [String: Any] = ["index": 0, "delta": delta]
        if let finish { choice["finish_reason"] = finish }
        let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]], options: [.sortedKeys])
        return "data: \(String(decoding: data, as: UTF8.self))\n\n"
    }

    private func decode(_ source: String, provider: APIProvider = .openAICompatible, block: Int = 1) throws -> (String, String) {
        var decoder = APIStreamDecoder(provider: provider, request: request)
        var output = "", thought = ""
        let bytes = Array(source.utf8)
        for offset in stride(from: 0, to: bytes.count, by: block) {
            for byte in bytes[offset..<min(bytes.count, offset + block)] {
                if let part = try decoder.consume(byte) {
                    output += part.text; thought += part.reasoning
                    if let error = part.failure { throw error }
                }
            }
        }
        if !decoder.isTerminal {
            let part = try decoder.finish()
            output += part.text; thought += part.reasoning
            if let error = part.failure { throw error }
        }
        return (output, thought)
    }

    func testUTF8AndMergedEventsAtEveryTransportBoundary() throws {
        let text = "中文👩🏽‍💻e\u{301}🇨🇳\n**Markdown**"
        let fragments = text.unicodeScalars.map(String.init)
        let wire = try fragments.map { try event($0) }.joined() + "data: [DONE]\n\n"
        for block in [1, 2, 3, 7, 64, wire.utf8.count] {
            XCTAssertEqual(try decode(wire, block: block).0, text)
        }
    }

    func testSSEBOMCommentsCRLFMultilineAndEmptyData() throws {
        var decoder = SSEDecoder(), events: [SSEEvent] = []
        let wire = "\u{feff}: comment\r\nevent: custom\rdata: 中文\r\ndata: emoji😀\r\n\r\ndata:\n\n"
        for byte in wire.utf8 { if let value = try decoder.consume(byte) { events.append(value) } }
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].name, "custom")
        XCTAssertEqual(events[0].data, "中文\nemoji😀")
        XCTAssertEqual(events[1].data, "")
    }

    func testSSEMultilineJSONAndReasoning() throws {
        let wire = "data: {\"choices\": [\n" + "data: {\"delta\":{\"content\":\"正文\",\"reasoning_content\":\"思考\"},\"index\":0}]}\n\n" + "data: [DONE]\n\n"
        let result = try decode(wire)
        XCTAssertEqual(result.0, "正文"); XCTAssertEqual(result.1, "思考")
    }

    func testStrictEOFAndUnterminatedEventRetainAcceptedPrefix() throws {
        var decoder = APIStreamDecoder(provider: .openAICompatible, request: request)
        var accepted = ""
        let wire = try event("已接收") + "data: {\"choices\":[]}" // no blank line or terminal
        for byte in wire.utf8 { if let part = try decoder.consume(byte) { accepted += part.text } }
        XCTAssertEqual(accepted, "已接收")
        XCTAssertThrowsError(try decoder.finish()) { error in
            guard case APIStreamingError.interrupted = error else { return XCTFail("\(error)") }
        }
    }

    func testTerminalAndLateBytesCannotDuplicateOutput() throws {
        let wire = try event("一次", finish: "stop") + event("迟到") + "data: [DONE]\n\n"
        XCTAssertEqual(try decode(wire).0, "一次")
    }

    func testProviderErrorAndTruncationRetainTheirTextFragment() throws {
        var decoder = APIStreamDecoder(provider: .openAICompatible, request: request)
        var accepted = ""; var failure: APIStreamingError?
        for byte in try event("最后一段", finish: "length").utf8 {
            if let part = try decoder.consume(byte) { accepted += part.text; failure = part.failure }
        }
        XCTAssertEqual(accepted, "最后一段")
        guard case .truncated = failure else { return XCTFail("Missing truncation") }
        XCTAssertThrowsError(try decode("event: error\ndata: {\"error\":{\"message\":\"fixture failed\"}}\n\n"))
    }

    func testAnthropicThinkingTextAndTerminal() throws {
        let wire = """
        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"思考"}}

        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"答案😀"}}

        event: message_stop
        data: {"type":"message_stop"}


        """
        let result = try decode(wire, provider: .anthropic)
        XCTAssertEqual(result.0, "答案😀"); XCTAssertEqual(result.1, "思考")
    }

    func testGeminiAndNonStreamingJSONFallback() throws {
        let json = "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"思考\",\"thought\":true},{\"text\":\"答案\"}]},\"finishReason\":\"STOP\"}]}"
        XCTAssertEqual(try decode("data: \(json)\n\n", provider: .gemini).0, "答案")
        let result = try decode("\u{feff} \n" + json, provider: .gemini)
        XCTAssertEqual(result.0, "答案"); XCTAssertEqual(result.1, "思考")
    }

    func testBufferedOpenAIChunksIgnoreOtherCandidatesAndKeepTerminalText() throws {
        let batch = """
        [{"choices":[{"index":0,"delta":{"reasoning_content":"thought","content":"A"}}]},
         {"choices":[{"index":1,"delta":{"content":"other"},"finish_reason":"stop"}]},
         {"choices":[],"usage":{"completion_tokens":1}},
         {"choices":[{"index":0,"delta":{"content":"B"},"finish_reason":"length"}]}]
        """
        let parser = APIStreamParser(provider: .openAICompatible, request: request)
        let result = try parser.response(JSONValue.decode(data: Data(batch.utf8)))
        XCTAssertEqual(result.text, "AB")
        XCTAssertEqual(result.reasoning, "thought")
        guard case .truncated = result.failure else { return XCTFail("Missing truncation") }
    }

    func testBufferedAnthropicEventsRequireMessageStop() throws {
        let delta = #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"answer"}}"#
        XCTAssertThrowsError(try decode("[\(delta)]", provider: .anthropic))
        let batch = "[\(delta),{\"type\":\"message_stop\"}]"
        XCTAssertEqual(try decode(batch, provider: .anthropic).0, "answer")
    }

    func testFrozenReceiverRejectsLateNetworkAndKeepsUnpublishedBatch() {
        let received = GenerationReceivedText()
        _ = received.append(text: "未发布中文", reasoning: "思考")
        let frozen = received.freeze()
        XCTAssertNil(received.append(text: "迟到", reasoning: "迟到"))
        XCTAssertEqual(frozen.text, "未发布中文")
        XCTAssertEqual(received.snapshot().text, frozen.text)
        XCTAssertEqual(received.snapshot().reasoning, "思考")
    }

    func testIndependentRequestBuffersAndReplacementIdentity() {
        let old = GenerationReceivedText(), next = GenerationReceivedText()
        _ = old.append(text: "old", reasoning: "")
        _ = old.freeze()
        _ = next.append(text: "new", reasoning: "")
        XCTAssertNil(old.append(text: "pollution", reasoning: ""))
        XCTAssertEqual(next.snapshot().text, "new")
        var buffer = next.snapshot().output
        let id = buffer.id
        buffer.replace(with: "替换")
        XCTAssertEqual(buffer.id, id); XCTAssertEqual(buffer.fullText, "替换")
        XCTAssertEqual(buffer.replacementRevision, 1)
    }

    func testBufferPreservesUnicodeAcrossSealedChunks() {
        let text = String(repeating: "中👩🏽‍💻e\u{301}", count: 1300)
        var buffer = GenerationTextBuffer()
        for scalar in text.unicodeScalars { buffer.append(String(scalar)) }
        XCTAssertEqual(buffer.fullText, text)
        XCTAssertEqual(buffer.utf16Count, text.utf16.count)
        XCTAssertFalse(buffer.chunks.isEmpty)
    }

    func testErrorRedactionNeverPublishesAPISecret() {
        var request = request
        request.setValue("Bearer fixture-secret", forHTTPHeaderField: "Authorization")
        let message = APIErrorRedaction.message("Bearer fixture-secret / fixture-secret", request: request)
        XCTAssertFalse(message.contains("fixture-secret"))
    }
}

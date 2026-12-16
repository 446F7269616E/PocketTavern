import Foundation
import JavaScriptCore

nonisolated struct GenerationRegexText: Sendable {
    let output: String
    let thought: String
}

/// One operation owns one serial regex context. Live work consumes the latest
/// cumulative raw snapshot after a bounded delay, never a queue of every token.
/// Source and display always start from raw input; derived replacements are not
/// fed back into the next pass, including non-idempotent author rules.
actor GenerationRegexProcessor {
    private let rules: [JSONValue]
    private let macros: [String: String]
    private let log: ChatGenerationLog?
    private var context: JSContext?
    private var attemptedContext = false
    private var lastPresentation: ContinuousClock.Instant?
    private let clock = ContinuousClock()
    private var output = GenerationTextBuffer()
    private var thought = GenerationTextBuffer()
    private var previousOutput = ""
    private var previousThought = ""
    private var previousRawOutput: GenerationTextBuffer?
    private var previousRawThought: GenerationTextBuffer?

    init(rules: [JSONValue], macros: [String: String], log: ChatGenerationLog? = nil) {
        self.rules = rules
        self.macros = macros
        self.log = log
    }

    func presentation(receivedText: GenerationReceivedText) async throws -> APIStreamUpdate {
        try Task.checkCancellation()
        if let lastPresentation {
            let latest = receivedText.snapshot()
            let length = latest.output.utf16Count + latest.thought.utf16Count
            let delay: Duration = length > 128_000 ? .milliseconds(240)
                : length > 32_000 ? .milliseconds(160) : .milliseconds(80)
            try await Task.sleep(until: lastPresentation.advanced(by: delay), clock: .continuous)
        }
        try Task.checkCancellation()
        let raw = receivedText.snapshot()
        if previousRawOutput != raw.output {
            let source = transform(raw.output.fullText, placement: 2, isDisplay: false)
            try Task.checkCancellation()
            let displayedOutput = transform(source, placement: 2, isDisplay: true)
            try Task.checkCancellation()
            Self.update(&output, previous: &previousOutput, to: displayedOutput)
            previousRawOutput = raw.output
        }
        if previousRawThought != raw.thought {
            let source = transform(raw.thought.fullText, placement: 6, isDisplay: false)
            try Task.checkCancellation()
            let displayedThought = transform(source, placement: 6, isDisplay: true)
            try Task.checkCancellation()
            Self.update(&thought, previous: &previousThought, to: displayedThought)
            previousRawThought = raw.thought
        }
        lastPresentation = clock.now
        return APIStreamUpdate(output: output, thought: thought, isComplete: false, responseModel: raw.responseModel)
    }

    /// Finalization intentionally survives cancellation of the network consumer.
    /// The frozen snapshot is processed once before the matching operation commits.
    func sourceText(from raw: APIStreamUpdate) -> GenerationRegexText {
        GenerationRegexText(output: transform(raw.output.fullText, placement: 2, isDisplay: false, phase: "source"),
                            thought: transform(raw.thought.fullText, placement: 6, isDisplay: false, phase: "source"))
    }

    /// Prompt rules share this operation's private realm, never the UI's JSC.
    func promptText(_ text: String, placement: Int, depth: Int?, messageID: UUID? = nil) -> String {
        transform(text, placement: placement, isDisplay: false, isPrompt: true, depth: depth, phase: "prompt", messageID: messageID)
    }

    // A world entry has no chat Source write. Apply both eligible rule types
    // in scope order at insertion while leaving the imported entry untouched.
    func worldInfoText(_ text: String, depth: Int?) -> String {
        transform(text, placement: 5, isDisplay: false, isPrompt: true, depth: depth, includeSource: true, phase: "world_info")
    }

    nonisolated private static func update(_ buffer: inout GenerationTextBuffer, previous: inout String, to text: String) {
        guard previous != text else { return }
        if text.utf16.starts(with: previous.utf16) {
            buffer.append((text as NSString).substring(from: previous.utf16.count))
        } else { buffer.replace(with: text) }
        previous = text
    }

    private func transform(_ text: String, placement: Int, isDisplay: Bool, isPrompt: Bool = false, depth: Int? = nil,
                           includeSource: Bool = false, phase: String? = nil, messageID: UUID? = nil) -> String {
        guard !text.isEmpty, !rules.isEmpty, let context = preparedContext() else { return text }
        context.exception = nil
        let inspecting = log?.isRecording == true && phase != nil
        let value = context.objectForKeyedSubscript("__tpGenerationTransform")?
            .call(withArguments: [text, placement, isDisplay, isPrompt, depth.map { NSNumber(value: $0) } ?? NSNull(), includeSource, inspecting])
        guard context.exception == nil else { return text }
        if let log, inspecting, let phase {
            let result = JSRegexInspection.read(value, fallback: text)
            log.recordRegex(result, rules: rules, placement: placement, depth: depth, phase: phase, messageID: messageID)
            return result.output
        }
        return value?.toString() ?? text
    }

    private func preparedContext() -> JSContext? {
        if attemptedContext { return context }
        attemptedContext = true
        guard !rules.isEmpty, let candidate = JSContext(),
              let url = Bundle.main.url(forResource: "TavernRegexEngine.js", withExtension: nil),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let rulesData = try? JSONEncoder().encode(JSONValue.array(rules)),
              let macrosData = try? JSONEncoder().encode(JSONValue.object(macros.mapValues(JSONValue.string))) else { return nil }
        candidate.evaluateScript(source)
        candidate.setObject(String(decoding: rulesData, as: UTF8.self), forKeyedSubscript: "__tpRulesJSON" as NSString)
        candidate.setObject(String(decoding: macrosData, as: UTF8.self), forKeyedSubscript: "__tpMacrosJSON" as NSString)
        candidate.evaluateScript("""
        const __tpGenerationRules = JSON.parse(__tpRulesJSON);
        const __tpGenerationMacros = JSON.parse(__tpMacrosJSON);
        function __tpGenerationTransform(text, placement, isDisplay, isPrompt, depth, includeSource, inspecting) {
          const evaluate = inspecting ? __tpRegexEngine.inspect : __tpRegexEngine.transform;
          return evaluate(text, __tpGenerationRules, {
            placement, isPrompt, isMarkdown: isDisplay, includeSource,
            depth: isDisplay ? 0 : depth, macros: __tpGenerationMacros
          });
        }
        """)
        candidate.setObject(nil, forKeyedSubscript: "__tpRulesJSON" as NSString)
        candidate.setObject(nil, forKeyedSubscript: "__tpMacrosJSON" as NSString)
        guard candidate.exception == nil else { return nil }
        context = candidate
        return candidate
    }
}

/// A Stop tap and a network terminal event may reach the main actor together.
/// Both await the same finalizer, so only one transaction can archive the reply.
@MainActor final class GenerationFinalization {
    var task: Task<Void, Never>?
}

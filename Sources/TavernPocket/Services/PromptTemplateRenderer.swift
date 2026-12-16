import Foundation
import JavaScriptCore

nonisolated struct PromptTemplateInput: Sendable {
    let text: String
    var worldbook: String? = nil
    var messageIndex: Int? = nil
}

nonisolated enum PromptTemplateError: LocalizedError, Sendable {
    case unavailable
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "提示模板运行环境不可用。")
        case let .invalid(detail): String(localized: "提示模板处理失败：\(detail)")
        }
    }
}

/// One prompt request owns one realm, serialized away from the UI actor. Author
/// globals never cross requests/chats; exact-source compiled functions are reused
/// within this request. Only immutable library source strings are shared.
actor PromptTemplateRenderer {
    private var context: JSContext?
    private nonisolated static let sources: [String: String] = {
        var names = ["lodash-4.17.21.min", "yaml-2.9.1.min", "TavernPromptTemplates"]
        if AppEdition.allowsAuthorCode { names += ["ejs-utils-3.1.10", "ejs-3.1.10"] }
        return names.reduce(into: [:]) { result, name in
            guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return }
            result[name] = source
        }
    }()

    func render(_ inputs: [PromptTemplateInput], variables: JSONValue, books: JSONValue,
                primaryWorldbook: String?, allowsTemplates: Bool = true) async throws -> [String] {
        try Task.checkCancellation()
        guard inputs.contains(where: { $0.text.contains("<%") || $0.text.lowercased().contains("_variable") && $0.text.contains("::") }) else { return inputs.map(\.text) }
        if AppEdition.allowsAuthorCode, !allowsTemplates, inputs.contains(where: { $0.text.contains("<%") }) {
            throw PromptTemplateError.invalid(String(localized: "此提示包含模板代码，请先启用脚本运行。"))
        }
        let payload: JSONValue = .object([
            "inputs": .array(inputs.map { .object(["text": .string($0.text),
                "worldbook": $0.worldbook.map(JSONValue.string) ?? .null,
                "messageIndex": $0.messageIndex.map { .number(Double($0)) } ?? .null]) }),
            "variables": variables, "books": books,
            "allowsTemplates": .bool(AppEdition.allowsAuthorCode && allowsTemplates),
            "staticOnly": .bool(!AppEdition.allowsAuthorCode),
            "primaryWorldbook": primaryWorldbook.map(JSONValue.string) ?? .null
        ])
        guard let data = try? JSONEncoder().encode(payload), data.count <= 16 * 1024 * 1024,
              let json = String(data: data, encoding: .utf8) else {
            throw PromptTemplateError.invalid(String(localized: "模板输入超过支持范围。"))
        }
        let context = try preparedContext()
        let engine = context.objectForKeyedSubscript("__tpPromptTemplates")
        let completion = PromptTemplateCompletion()
        let result: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                completion.setTimer(Task.detached {
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                    completion.finish(.failure(PromptTemplateError.invalid("Template completion timed out")))
                })
                let succeed: @convention(block) (String) -> Void = { completion.finish(.success($0)) }
                let fail: @convention(block) (String) -> Void = { completion.finish(.failure(PromptTemplateError.invalid(String($0.prefix(600))))) }
                context.exception = nil
                engine?.invokeMethod("render", withArguments: [json, succeed, fail])
                if context.exception != nil { completion.finish(.failure(PromptTemplateError.unavailable)) }
            }
        } onCancel: { completion.finish(.failure(CancellationError())) }
        try Task.checkCancellation()
        guard let data = result.data(using: .utf8), let values = try? JSONDecoder().decode([String].self, from: data),
              values.count == inputs.count else { throw PromptTemplateError.unavailable }
        return values
    }

    private func preparedContext() throws -> JSContext {
        if let context { return context }
        func source(_ name: String) throws -> String {
            guard let value = Self.sources[name] else { throw PromptTemplateError.unavailable }
            return value
        }
        guard let candidate = JSContext() else { throw PromptTemplateError.unavailable }
        // Browser-distributed YAML attaches its namespace here; this alias does
        // not provide a DOM or browser networking surface.
        candidate.evaluateScript("globalThis.window = globalThis;")
        #if !POCKET_TAVERN_APP_STORE
        let utility = try source("ejs-utils-3.1.10")
        let engine = try source("ejs-3.1.10")
        // Exact upstream CommonJS sources use only these modules for compilation.
        // Disk loading and includes are deliberately unavailable in this host.
        candidate.evaluateScript("""
        (function() {
          const utility = {exports:{}};
          (function(module,exports) { \(utility)\n })(utility,utility.exports);
          const engine = {exports:{}};
          const require = name => {
            if (name === './utils') return utility.exports;
            if (name === '../package.json') return {version:'3.1.10'};
            if (name === 'fs') return {readFileSync(){throw Error('File access is unavailable');}};
            if (name === 'path') return {basename:value=>String(value).split('/').pop(),extname:()=>'',dirname:()=>'',resolve:()=>{throw Error('File access is unavailable');}};
            throw Error('Unsupported EJS module');
          };
          (function(module,exports,require) { \(engine)\n })(engine,engine.exports,require);
          globalThis.ejs = engine.exports;
        })();
        """)
        #endif
        guard candidate.exception == nil else { throw PromptTemplateError.unavailable }
        candidate.evaluateScript(try source("lodash-4.17.21.min"))
        candidate.evaluateScript(try source("yaml-2.9.1.min"))
        candidate.evaluateScript(try source("TavernPromptTemplates"))
        guard candidate.exception == nil, candidate.objectForKeyedSubscript("__tpPromptTemplates")?.isObject == true else {
            throw PromptTemplateError.unavailable
        }
        context = candidate
        return candidate
    }
}

/// JS Promise callbacks, cancellation and the completion deadline race safely.
/// The deadline bounds pending async work, not synchronous author JavaScript.
nonisolated private final class PromptTemplateCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, any Error>?
    private var outcome: Result<String, any Error>?
    private var timer: Task<Void, Never>?

    func install(_ continuation: CheckedContinuation<String, any Error>) {
        lock.lock()
        let outcome = outcome
        if outcome == nil { self.continuation = continuation }
        lock.unlock()
        if let outcome { continuation.resume(with: outcome) }
    }

    func setTimer(_ timer: Task<Void, Never>) {
        lock.lock()
        let completed = outcome != nil
        if !completed { self.timer = timer }
        lock.unlock()
        if completed { timer.cancel() }
    }

    func finish(_ result: Result<String, any Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let continuation = continuation, timer = timer
        self.continuation = nil; self.timer = nil
        lock.unlock()
        timer?.cancel()
        continuation?.resume(with: result)
    }
}

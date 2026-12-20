import Foundation

nonisolated struct ComposerScriptAction: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let scriptID: String
        let name: String
    }
    var id: ID { ID(scriptID: scriptID, name: name) }
    let scriptID: String
    let scriptName: String
    let name: String
}

/// The resolved text of a script injection, with no WebKit objects or callbacks.
nonisolated struct ScriptPromptInjection: Sendable {
    enum Position: String, Sendable {
        case inChat = "in_chat"
        case none
    }

    static let maximumCount = 128
    static let maximumTextSize = 512 * 1024
    let id: String
    let position: Position
    let depth: Int
    let role: ChatMessage.Role
    let content: String
    let shouldScan: Bool
}

nonisolated enum ScriptErrorSummary {
    static func message(_ error: Error) -> String {
        let native = error as NSError
        if let detail = native.userInfo["WKJavaScriptExceptionMessage"] as? String, !detail.isEmpty {
            return message(detail)
        }
        return message(error.localizedDescription)
    }

    static func message(_ value: String) -> String {
        let line = value.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safe = line
            .replacingOccurrences(of: #"(?i)\b(?:bearer\s+[A-Za-z0-9._-]+|sk-[A-Za-z0-9_-]+)"#,
                                  with: String(localized: "[已隐藏密钥]"), options: .regularExpression)
            .replacingOccurrences(of: #"https?://[^\s]+"#, with: String(localized: "[外部资源地址]"), options: .regularExpression)
        return String(safe.prefix(280))
    }
}

/// An author notification is evidence about the executed handler, not proof
/// that any variable was changed. The native feedback renders a bounded copy.
nonisolated struct ScriptActionNotification: Equatable, Sendable {
    nonisolated enum Level: String, Equatable, Sendable {
        case error, warning, info, success
    }

    let level: Level
    let text: String
    let title: String?

    init(level: Level, text: String, title: String? = nil) {
        self.level = level
        self.text = text
        self.title = title
    }
}

/// Issued after real asynchronous handlers and adapted writes settle. A zero
/// handler count is a separate outcome and never becomes a successful action.
nonisolated struct ScriptActionExecutionResult: Sendable {
    let requestID: UUID
    var handled: Int
    var notifications: [ScriptActionNotification]
    var failures: [String]

    init(requestID: UUID, handled: Int = 0, notifications: [ScriptActionNotification] = [], failures: [String] = []) {
        self.requestID = requestID
        self.handled = handled
        self.notifications = notifications
        self.failures = failures
    }

    init(receipt: JSONValue, requestID: UUID, documentID: String) throws {
        guard receipt["requestID"]?.stringValue == requestID.uuidString,
              receipt["documentID"]?.stringValue == documentID,
              let handled = receipt["handled"]?.intValue, (0...10_000).contains(handled),
              let notices = receipt["notifications"]?.arrayValue, notices.count <= 32,
              let failures = receipt["failures"]?.arrayValue, failures.count <= 32,
              failures.allSatisfy({ $0.stringValue != nil }) else {
            throw ScriptActionReceiptError.invalid
        }
        let notifications = try notices.map { item -> ScriptActionNotification in
            guard let level = item["level"]?.stringValue.flatMap(ScriptActionNotification.Level.init(rawValue:)),
                  let text = item["text"]?.stringValue,
                  item["title"] == nil || item["title"]?.stringValue != nil else {
                throw ScriptActionReceiptError.invalid
            }
            return .init(level: level, text: String(text.prefix(2_048)),
                         title: item["title"]?.stringValue.map { String($0.prefix(256)) })
        }
        self.init(requestID: requestID, handled: handled, notifications: notifications,
                  failures: failures.compactMap { $0.stringValue.map { String($0.prefix(2_048)) } })
    }
}

nonisolated private enum ScriptActionReceiptError: LocalizedError {
    case invalid
    var errorDescription: String? { String(localized: "脚本按钮回执无效，请重新打开运行界面。") }
}

nonisolated struct ScriptActionFeedback: Sendable {
    nonisolated enum Outcome: Equatable, Sendable { case completed, warning, failed, noHandler }
    let name: String
    let outcome: Outcome
    let variablesChanged: Bool?
    let details: [String]

    var isFailure: Bool { outcome == .failed || outcome == .noHandler }
    var variableSummary: String? {
        guard outcome == .failed || outcome == .warning, let variablesChanged else { return nil }
        return variablesChanged ? String(localized: "检测到已保存变量变化") : String(localized: "未检测到已保存变量变化")
    }
    var message: String { ([name] + [variableSummary].compactMap { $0 } + details).joined(separator: "\n") }
    var title: String {
        switch outcome {
        case .completed: variablesChanged == true
            ? String(localized: "执行完成，检测到已保存变量变化")
            : String(localized: "执行完成")
        case .warning: String(localized: "执行结束，请注意脚本提示")
        case .failed: String(localized: "脚本操作未完成")
        case .noHandler: String(localized: "按钮尚未就绪")
        }
    }

    init(name: String, result: ScriptActionExecutionResult, variablesChanged: Bool) {
        self.name = name
        let errors = result.notifications.filter { $0.level == .error }
        let warnings = result.notifications.filter { $0.level == .warning }
        if !result.failures.isEmpty || !errors.isEmpty { outcome = .failed }
        else if result.handled == 0 { outcome = .noHandler }
        else if !warnings.isEmpty { outcome = .warning }
        else { outcome = .completed }
        self.variablesChanged = result.handled > 0 ? variablesChanged : nil
        let notices = errors + warnings + result.notifications.filter { $0.level != .error && $0.level != .warning }
        var messages = result.failures + notices.map { notice in
            [notice.title, notice.text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "：")
        }
        if outcome == .noHandler {
            messages.insert(String(localized: "此按钮尚未就绪，脚本可能仍在加载或已停用。"), at: 0)
        }
        details = Self.boundedDetails(messages)
    }

    init(name: String, error: Error, variablesChanged: Bool?) {
        self.name = name
        outcome = .failed
        self.variablesChanged = variablesChanged
        details = Self.boundedDetails([ScriptErrorSummary.message(error)])
    }

    private static func boundedDetails(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.compactMap { value in
            let message = ScriptErrorSummary.message(value)
            return !message.isEmpty && seen.insert(message).inserted ? message : nil
        }.prefix(3).map { $0 }
    }
}

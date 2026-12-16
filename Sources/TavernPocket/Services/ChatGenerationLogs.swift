import Foundation
import Observation

nonisolated struct ChatLogMessageTarget: Encodable, Equatable, Sendable {
    let messageID: UUID
    let variantID: UUID?
    let role: ChatMessage.Role

    init(messageID: UUID, variantID: UUID?, role: ChatMessage.Role) {
        self.messageID = messageID
        self.variantID = variantID
        self.role = role
    }

    @MainActor init(_ message: ChatMessage) {
        self.init(messageID: message.id, variantID: message.activeVariantID, role: message.role)
    }
}

nonisolated enum ChatLogStage: String, Encodable, Sendable {
    case input, prompt, request, response, modelOutput, reasoning, archive, regex, display, script, plugin, error

    var title: String {
        switch self {
        case .input: String(localized: "原始输入")
        case .prompt: String(localized: "组装后的提示词")
        case .request: String(localized: "实际请求正文")
        case .response: String(localized: "实际响应正文")
        case .modelOutput: String(localized: "模型原始回复")
        case .reasoning: String(localized: "模型原始思考")
        case .archive: String(localized: "写入聊天")
        case .regex: String(localized: "正则处理")
        case .display: String(localized: "仅显示处理")
        case .script: String(localized: "脚本处理")
        case .plugin: String(localized: "插件处理")
        case .error: String(localized: "请求错误")
        }
    }
}

nonisolated struct ChatLogEntry: Encodable, Identifiable, Sendable {
    let id = UUID()
    let stage: ChatLogStage
    let name: String
    let content: String
}

nonisolated enum ChatLogOrigin: String, Encodable, Sendable {
    case send, regenerate, swipe, helper, helperRaw

    init(generationType: String) {
        switch generationType {
        case "regenerate": self = .regenerate
        case "swipe": self = .swipe
        default: self = .send
        }
    }

    var title: String {
        switch self {
        case .send: String(localized: "发送")
        case .regenerate: String(localized: "重新生成")
        case .swipe: String(localized: "生成新版本")
        case .helper: "Tavern Helper · generate"
        case .helperRaw: "Tavern Helper · generateRaw"
        }
    }
}

/// One capture is shared by actors that already own work for this generation.
/// Other transports and script runtimes have no implicit logging subscription.
nonisolated final class ChatGenerationLog: @unchecked Sendable, Identifiable {
    let id: UUID
    let conversationID: UUID
    let origin: ChatLogOrigin
    let createdAt = Date.now
    let model: String

    struct Snapshot: Encodable, Sendable {
        var targets: [ChatLogMessageTarget]
        var entries: [ChatLogEntry] = []
        var completion: MessageGenerationState?
        var bytes = 0
    }

    private let lock = NSLock()
    private var capture: Snapshot?
    private var redactionTerms: [String]

    init(id: UUID, conversationID: UUID, origin: ChatLogOrigin, model: String,
         targets: [ChatLogMessageTarget], credential: String) {
        let redactionTerms = Self.credentialRepresentations(credential)
        self.id = id
        self.conversationID = conversationID
        self.origin = origin
        self.model = Self.redact(model, using: redactionTerms)
        capture = Snapshot(targets: targets)
        self.redactionTerms = redactionTerms
    }

    var isRecording: Bool { lock.withLock { capture != nil } }
    var summary: (targets: [ChatLogMessageTarget], complete: Bool, bytes: Int)? {
        lock.withLock { capture.map { ($0.targets, $0.completion != nil, $0.bytes) } }
    }

    func snapshot() -> Snapshot? { lock.withLock { capture } }

    func addTarget(_ target: ChatLogMessageTarget) {
        lock.withLock {
            guard capture?.targets.contains(target) == false else { return }
            capture?.targets.append(target)
        }
    }

    func record(_ stage: ChatLogStage, name: String = "", content: @autoclosure () -> String) {
        guard let terms = lock.withLock({ capture == nil ? nil : redactionTerms }) else { return }
        let value = Self.redact(content(), using: terms)
        let label = Self.redact(name, using: terms)
        let byteCount = value.utf8.count + label.utf8.count + 96
        lock.withLock {
            if stage == .display,
               capture?.entries.last(where: { $0.stage == .display && $0.name == label })?.content == value { return }
            capture?.bytes += byteCount
            capture?.entries.append(.init(stage: stage, name: label, content: value))
        }
    }

    func complete(_ state: MessageGenerationState) { lock.withLock { capture?.completion = state } }
    func erase() {
        lock.withLock {
            capture = nil
            redactionTerms = []
        }
    }

    private static func credentialRepresentations(_ credential: String) -> [String] {
        let key = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return [] }
        var values: Set<String> = [key]
        for options: JSONEncoder.OutputFormatting in [[], [.withoutEscapingSlashes]] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = options
            if let encoded = try? encoder.encode(key) {
                values.insert(String(String(decoding: encoded, as: UTF8.self).dropFirst().dropLast()))
            }
        }
        if let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { values.insert(encoded) }
        return values.sorted { $0.utf8.count > $1.utf8.count }
    }

    private static func redact(_ text: String, using terms: [String]) -> String {
        terms.reduce(text) { result, term in result.replacingOccurrences(of: term, with: "[REDACTED]") }
    }

    func recordPrompts(_ messages: [APIChatMessage]) {
        record(.prompt, content: JSONValue.array(messages.map {
            .object(["role": .string($0.role.rawValue), "content": .string($0.content)])
        }).prettyPrintedString())
    }

    nonisolated static func worldInfoObserver(for log: ChatGenerationLog?) -> (@Sendable (JSONValue) -> Void)? {
        guard let log else { return nil }
        return { entries in
            log.record(.prompt, name: String(localized: "本轮匹配的世界书条目"), content: entries.prettyPrintedString())
        }
    }

    func recordReceived(_ update: APIStreamUpdate) {
        guard isRecording else { return }
        if !update.output.isEmpty { record(.modelOutput, name: update.responseModel ?? model, content: update.text) }
        if !update.thought.isEmpty { record(.reasoning, content: update.reasoning) }
    }

    func recordInjections(_ injections: [ScriptPromptInjection]) {
        guard !injections.isEmpty else { return }
        record(.script, name: String(localized: "本轮提示词注入"), content: JSONValue.array(injections.map {
            .object([
                "id": .string($0.id), "content": .string($0.content), "depth": .number(Double($0.depth)),
                "position": .string($0.position.rawValue), "role": .string($0.role.rawValue), "scan": .bool($0.shouldScan)
            ])
        }).prettyPrintedString())
    }

    func recordRegex(_ value: JSRegexInspection, rules: [JSONValue], stage: ChatLogStage = .regex,
                     placement: Int, depth: Int?, phase: String, messageID: UUID? = nil) {
        guard isRecording else { return }
        guard !value.steps.isEmpty else { return }
        record(stage, name: "\(phase) · \(placement)\(depth.map { " · depth \($0)" } ?? "")",
               content: JSONValue.object([
                "message_id": messageID.map { .string($0.uuidString) } ?? .null,
                "rules": .array(value.steps.compactMap { step in
                    guard let index = step["ruleIndex"]?.intValue, rules.indices.contains(index) else { return nil }
                    var fields = step.objectValue ?? [:]
                    fields["rule"] = rules[index]
                    return .object(fields)
                })
               ]).prettyPrintedString())
    }
}

nonisolated struct JSRegexInspection: Sendable {
    let output: String
    let steps: [JSONValue]
}

@MainActor @Observable final class ChatGenerationLogArchive {
    private struct RuntimeScope: Hashable {
        let conversationID: UUID
        let documentID: String?
    }

    private(set) var revision = 0
    @ObservationIgnored private var records: [ChatGenerationLog] = []
    @ObservationIgnored private var activeRuntime: [RuntimeScope: (log: ChatGenerationLog, token: UUID)] = [:]
    private static let maxRecords = 24
    private static let maxCompletedBytes = 32 * 1_024 * 1_024

    func begin(id: UUID = UUID(), conversationID: UUID, origin: ChatLogOrigin, model: String, credential: String,
               targets: [ChatLogMessageTarget] = []) -> ChatGenerationLog {
        let log = ChatGenerationLog(id: id, conversationID: conversationID, origin: origin,
                                    model: model, targets: targets, credential: credential)
        records.append(log)
        revision &+= 1
        return log
    }

    func finish(_ log: ChatGenerationLog?, state: MessageGenerationState) {
        guard let log, log.isRecording else { return }
        log.complete(state)
        pruneCompleted()
        revision &+= 1
    }

    func records(in conversationID: UUID) -> [ChatGenerationLog] {
        _ = revision
        return records.reversed().filter { $0.conversationID == conversationID }
    }

    func displayLog(in conversationID: UUID, for message: ChatMessage) -> ChatGenerationLog? {
        let target = ChatLogMessageTarget(message)
        switch message.role {
        case .assistant:
            return records.last { log in
                log.conversationID == conversationID && log.id == target.variantID
                    && log.summary?.targets.contains(target) == true
            }
        case .user:
            return records.first { log in
                log.conversationID == conversationID && log.origin == .send
                    && log.summary?.targets.contains(target) == true
            }
        case .system: return nil
        }
    }

    func startRuntime(log: ChatGenerationLog?, conversationID: UUID, documentID: String? = nil) -> UUID? {
        let scope = RuntimeScope(conversationID: conversationID, documentID: documentID)
        guard let log, log.isRecording, log.conversationID == conversationID, activeRuntime[scope] == nil else { return nil }
        let token = UUID()
        activeRuntime[scope] = (log, token)
        return token
    }

    func endRuntime(_ token: UUID?, conversationID: UUID, documentID: String? = nil) {
        let scope = RuntimeScope(conversationID: conversationID, documentID: documentID)
        guard let token, activeRuntime[scope]?.token == token else { return }
        activeRuntime[scope] = nil
    }

    func runtimeLog(in conversationID: UUID, documentID: String? = nil) -> ChatGenerationLog? {
        activeRuntime[.init(conversationID: conversationID, documentID: documentID)]?.log
    }

    func erase(conversationIDs: Set<UUID>? = nil) {
        for log in records where conversationIDs?.contains(log.conversationID) ?? true {
            log.erase()
        }
        activeRuntime = activeRuntime.filter { conversationIDs?.contains($0.key.conversationID) == false }
        records.removeAll { conversationIDs?.contains($0.conversationID) ?? true }
        revision &+= 1
    }

    private func pruneCompleted() {
        let completed = records.compactMap { log -> (id: UUID, bytes: Int)? in
            guard let summary = log.summary, summary.complete else { return nil }
            return (log.id, summary.bytes)
        }
        var bytes = completed.reduce(0) { $0 + $1.bytes }
        var count = completed.count
        var evict = Set<UUID>()
        for record in completed.dropLast() {
            guard count > Self.maxRecords || bytes > Self.maxCompletedBytes else { break }
            evict.insert(record.id)
            count -= 1
            bytes -= record.bytes
        }
        records.removeAll { log in
            guard evict.contains(log.id) else { return false }
            log.erase()
            return true
        }
    }
}

extension AppStore {
    func beginChatGenerationLog(id: UUID = UUID(), conversationID: UUID, origin: ChatLogOrigin, model: String, credential: String,
                                targets: [ChatLogMessageTarget] = []) -> ChatGenerationLog? {
        guard isGenerationLoggingEnabled, !isRecovering else { return nil }
        return chatGenerationLogs.begin(id: id, conversationID: conversationID, origin: origin,
                                        model: model, credential: credential, targets: targets)
    }
}

extension ChatGenerationLog {
    /// Records only changed conversation data, in context even if a plug-in
    /// changed an earlier message, added a row, or selected another variant.
    @MainActor func recordConversationChanges(_ stage: ChatLogStage, name: String,
                                              from before: Conversation, to after: Conversation) {
        guard isRecording, before.messages != after.messages || before.variables != after.variables else { return }
        var previous: [UUID: Int] = [:], next: [UUID: Int] = [:]
        for (index, message) in before.messages.enumerated() { previous[message.id] = index }
        for (index, message) in after.messages.enumerated() { next[message.id] = index }
        var changes: [JSONValue] = []
        for id in (before.messages.map(\.id) + after.messages.filter { previous[$0.id] == nil }.map(\.id)) {
            let oldIndex = previous[id], newIndex = next[id]
            let old = oldIndex.map { before.messages[$0] }, new = newIndex.map { after.messages[$0] }
            guard old != new || oldIndex != newIndex else { continue }
            changes.append(.object([
                "id": .string(id.uuidString),
                "before": old.map { $0.helperValue(index: oldIndex ?? 0, name: "") } ?? .null,
                "after": new.map { $0.helperValue(index: newIndex ?? 0, name: "") } ?? .null
            ]))
        }
        var result = ["messages": JSONValue.array(changes)]
        if before.variables != after.variables {
            result["variables"] = .object(["before": .object(before.variables), "after": .object(after.variables)])
        }
        record(stage, name: name, content: JSONValue.object(result).prettyPrintedString())
    }
}

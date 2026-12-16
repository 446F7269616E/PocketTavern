import Foundation

/// Per-connection overrides. Missing settings negotiate the service's available
/// thinking capability while reasoning presentation remains enabled.
nonisolated enum APIReasoningMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, enabled, disabled, adaptive

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "模型默认")
        case .enabled: String(localized: "开启")
        case .disabled: String(localized: "关闭")
        case .adaptive: String(localized: "自适应")
        }
    }
}

nonisolated struct APIReasoningConfiguration: Codable, Equatable, Sendable {
    var mode: APIReasoningMode = .automatic
    var budgetTokens: Int = 1024

    private enum CodingKeys: String, CodingKey { case mode, budgetTokens }

    init(mode: APIReasoningMode = .automatic, budgetTokens: Int = 1024) {
        self.mode = mode
        self.budgetTokens = budgetTokens
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decodeIfPresent(APIReasoningMode.self, forKey: .mode) ?? .automatic
        budgetTokens = try values.decodeIfPresent(Int.self, forKey: .budgetTokens) ?? 1024
    }
}

nonisolated enum MessageGenerationState: String, Codable, Sendable {
    case completed, stopped, failed
}

/// Durable variables for the provisional message exposed to script readers.
/// The operation, message and variant identities survive the archive handoff;
/// the text stream itself remains outside AppState until finalization.
nonisolated struct HelperGenerationVariables: Codable, Equatable, Sendable {
    let operationID: UUID
    let conversationID: UUID
    let messageID: UUID
    let variantID: UUID
    var data: [String: JSONValue]
}

/// Capabilities supplied by the connected service, tied to the selected model.
/// Unknown capabilities stay nil rather than guessing from a model name.
nonisolated struct APIModelThinkingCapability: Codable, Equatable, Sendable {
    let modelID: String
    let supportsAdaptive: Bool
    let supportsBudget: Bool
    let supportsThinking: Bool?
    let supportsTopK: Bool?

    init?(modelID: String, model: JSONValue, isGemini: Bool = false) {
        if isGemini {
            self.modelID = modelID
            supportsAdaptive = false
            supportsBudget = false
            supportsThinking = model["thinking"]?.boolValue
            supportsTopK = model["topK"]?.doubleValue != nil
            return
        }
        guard let thinking = model.value(at: ["capabilities", "thinking"]),
              thinking["supported"]?.boolValue != nil else { return nil }
        self.modelID = modelID
        let supported = thinking["supported"]?.boolValue == true
        supportsThinking = supported
        supportsTopK = nil
        supportsAdaptive = supported && thinking.value(at: ["types", "adaptive", "supported"])?.boolValue == true
        supportsBudget = supported && thinking.value(at: ["types", "enabled", "supported"])?.boolValue == true
    }
}

/// Transient lifecycle; terminal outcomes continue to use the existing archive
/// enum, preserving stored message compatibility.
nonisolated enum GenerationPhase: String, Sendable {
    case preparing, requesting, streaming, finalizing
}

/// Server-paced output is the default. Optional typing effects never limit the
/// raw text retained for Stop, errors or final archival.
nonisolated enum StreamingOutputSpeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case followResponse, slow, fast, immediate

    var id: String { rawValue }
    var title: String {
        switch self {
        case .followResponse: String(localized: "跟随回复（实时）")
        case .slow: String(localized: "慢速逐字")
        case .fast: String(localized: "快速逐字")
        case .immediate: String(localized: "即时显示")
        }
    }

    /// Legacy enum values remain decodable, but no retained draft or older
    /// caller can re-enable an artificial typing backlog.
    var animatesReceivedText: Bool { false }

    func charactersPerSecond(pendingCount: Int) -> Double { .infinity }
}

/// Transient output stays outside AppState until completion or interruption,
/// avoiding a full archive write and browser snapshot for each network chunk.
nonisolated struct GenerationDraft: Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    let conversationID: UUID
    var outputSpeed: StreamingOutputSpeed = .followResponse
    var phase: GenerationPhase = .preparing
    var modelName: String?
    var output = GenerationTextBuffer()
    var thought = GenerationTextBuffer()

    // Flatten only when archiving, never for each stream publication or layout.
    var text: String { output.fullText }
    var reasoning: String { thought.fullText }
}

/// An operation owns one live display channel. Native text views subscribe to
/// this reference directly, independently of table/SwiftUI row reconfiguration.
/// MainActor delivery keeps text storage, sizing and stop/finalization ordered.
@MainActor final class GenerationStreamSession {
    typealias Observer = @MainActor (GenerationDraft) -> Void

    let id: UUID
    let conversationID: UUID
    private(set) var draft: GenerationDraft
    private var observers: [UUID: Observer] = [:]

    init(draft: GenerationDraft) {
        id = draft.id
        conversationID = draft.conversationID
        self.draft = draft
    }

    @discardableResult func observe(_ callback: @escaping Observer) -> UUID {
        let token = UUID()
        observers[token] = callback
        callback(draft)
        return token
    }

    func removeObserver(_ token: UUID) { observers[token] = nil }

    func publish(_ draft: GenerationDraft) {
        guard draft.id == id, draft.conversationID == conversationID, draft != self.draft else { return }
        self.draft = draft
        for token in Array(observers.keys) { observers[token]?(draft) }
    }
}

/// The transport and the Stop action share the same received text. The lock is
/// deliberately synchronous: Stop can freeze and archive every accepted fragment
/// before cancelling the consumer, including the unpublished network batch.
nonisolated final class GenerationReceivedText: @unchecked Sendable {
    nonisolated private struct Storage {
        var output = GenerationTextBuffer()
        var thought = GenerationTextBuffer()
        var responseModel: String?
        var isFrozen = false
    }

    private let lock = NSLock()
    private var storage = Storage()

    func append(text: String, reasoning: String, responseModel: String? = nil) -> (startsAnswer: Bool, length: Int)? {
        lock.withLock {
            guard !storage.isFrozen else { return nil }
            let startsAnswer = storage.output.isEmpty && !text.isEmpty
            storage.output.append(text)
            storage.thought.append(reasoning)
            if let responseModel { storage.responseModel = responseModel }
            return (startsAnswer, storage.output.utf16Count + storage.thought.utf16Count)
        }
    }

    func snapshot(isComplete: Bool = false) -> APIStreamUpdate {
        lock.withLock {
            APIStreamUpdate(output: storage.output, thought: storage.thought, isComplete: isComplete, responseModel: storage.responseModel)
        }
    }

    func freeze(isComplete: Bool = false) -> APIStreamUpdate {
        lock.withLock {
            storage.isFrozen = true
            return APIStreamUpdate(output: storage.output, thought: storage.thought, isComplete: isComplete, responseModel: storage.responseModel)
        }
    }
}

/// Published snapshots share sealed strings. Only the final, bounded tail changes
/// between batches; appending no longer copies the entire previously published text.
nonisolated struct GenerationTextBuffer: Equatable, Sendable {
    nonisolated struct Chunk: Identifiable, Sendable {
        let id: Int
        let text: String
    }

    let id = UUID()
    private(set) var chunks: [Chunk] = []
    private(set) var tail = ""
    private(set) var revision: UInt64 = 0
    private(set) var replacementRevision: UInt64 = 0
    private(set) var utf16Count = 0
    private var tailCount = 0
    private static let chunkCapacity = 1_024

    var isEmpty: Bool { utf16Count == 0 }
    var fullText: String { chunks.map(\.text).joined() + tail }

    /// Live author regex can rewrite an earlier prefix. Keep document identity,
    /// but make the replacement explicit to incremental native consumers.
    mutating func replace(with text: String) {
        chunks.removeAll(keepingCapacity: true)
        tail = ""
        tailCount = 0
        utf16Count = 0
        revision &+= 1
        replacementRevision &+= 1
        append(text)
    }

    mutating func append(_ fragment: String) {
        guard !fragment.isEmpty else { return }
        utf16Count += fragment.utf16.count
        revision &+= 1
        var remaining = fragment[...]
        while !remaining.isEmpty {
            let end = remaining.index(remaining.startIndex, offsetBy: Self.chunkCapacity - tailCount,
                                      limitedBy: remaining.endIndex) ?? remaining.endIndex
            let part = remaining[..<end]
            tail.append(contentsOf: part)
            tailCount += part.count
            remaining = remaining[end...]
            if tailCount == Self.chunkCapacity {
                chunks.append(Chunk(id: chunks.count, text: tail))
                tail = ""
                tailCount = 0
            }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.revision == rhs.revision }
}

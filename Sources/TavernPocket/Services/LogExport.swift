import Foundation

nonisolated struct RuntimeLogRecord: Identifiable, Encodable, Sendable {
    let id = UUID()
    let createdAt = Date.now
    let message: String
}

nonisolated struct GenerationLogRecord: Encodable, Sendable {
    let id: UUID
    let conversationID: UUID
    let createdAt: Date
    let model: String
    let origin: ChatLogOrigin
    let snapshot: ChatGenerationLog.Snapshot

    init?(_ log: ChatGenerationLog) {
        guard let snapshot = log.snapshot() else { return nil }
        self.snapshot = snapshot
        id = log.id
        conversationID = log.conversationID
        createdAt = log.createdAt
        model = log.model
        origin = log.origin
    }
}

nonisolated enum LogExport: Sendable {
    case runtime([RuntimeLogRecord])
    case generation([GenerationLogRecord])

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        switch self {
        case .runtime(let logs): return try encoder.encode(logs)
        case .generation(let logs): return try encoder.encode(logs)
        }
    }
}

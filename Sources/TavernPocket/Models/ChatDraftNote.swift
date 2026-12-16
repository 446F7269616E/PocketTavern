import Foundation

nonisolated struct ChatDraftNote: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var content: String
    private(set) var title: String?
    private var pinned: Bool?
    let createdAt: Date
    var updatedAt: Date
    var revision: UUID

    var isPinned: Bool { pinned == true }

    init(content: String, now: Date = .now) {
        id = UUID()
        self.content = content
        createdAt = now
        updatedAt = now
        revision = UUID()
    }

    func editing(content: String) -> ChatDraftNote {
        revising {
            $0.content = content
            $0.updatedAt = .now
        }
    }

    func renaming(to title: String) -> ChatDraftNote {
        revising {
            $0.title = title
            $0.updatedAt = .now
        }
    }

    func settingPinned(_ pinned: Bool) -> ChatDraftNote {
        revising { $0.pinned = pinned }
    }

    static func listOrder(_ left: ChatDraftNote, _ right: ChatDraftNote) -> Bool {
        if left.isPinned != right.isPinned { return left.isPinned }
        if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
        return left.id.uuidString < right.id.uuidString
    }

    private func revising(_ update: (inout ChatDraftNote) -> Void) -> ChatDraftNote {
        var result = self
        update(&result)
        result.revision = UUID()
        return result
    }
}

import Foundation

/// Allocates display names within one library without changing source identities.
/// All callers save on MainActor, so allocation and insertion are one transaction.
nonisolated enum ItemNaming {
    static var conversationBase: String { String(localized: "新聊天") }
    static var defaultConversationTitle: String { conversationTitle(number: 1) }

    /// The caller supplies titles from the same character's chat collection.
    static func newConversationTitle(existing: [String]) -> String {
        let occupied = Set(existing.map(key))
        let occupiedNumbers = Set(existing.compactMap(defaultConversationNumber))
        var number = 1
        while true {
            let candidate = conversationTitle(number: number)
            if !occupiedNumbers.contains(number), !occupied.contains(key(candidate)) { return candidate }
            number += 1
        }
    }

    static func unique(_ proposed: String, existing: [String], fallback: String,
                       numbered: Bool = false, maximumLength: Int = 120) -> String {
        let limit = max(1, maximumLength)
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String((trimmed.isEmpty ? fallback : trimmed).prefix(limit))
        let occupied = Set(existing.map(key))
        if !numbered && !occupied.contains(key(base)) { return base }
        var number = 1
        while true {
            let suffix = String(number)
            let candidate = String(base.prefix(max(0, limit - suffix.count))) + suffix
            if !occupied.contains(key(candidate)) { return candidate }
            number += 1
        }
    }

    static func isDefaultConversationTitle(_ title: String) -> Bool {
        defaultConversationNumber(title) != nil
    }

    private static func conversationTitle(number: Int) -> String {
        String(localized: "新聊天\(number)")
    }

    private static func defaultConversationNumber(_ title: String) -> Int? {
        // These saved naming formats remain recognizable after the UI language changes.
        // Existing titles are never rewritten when allocating the next display name.
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let bases = [conversationBase, "新聊天", "新对话", "New Chat", "New Conversation"]
        guard let base = bases.first(where: { title.hasPrefix($0) }) else { return nil }
        let suffix = title.dropFirst(base.count).trimmingCharacters(in: .whitespaces)
        if suffix.isEmpty { return 1 }
        guard suffix.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }),
              let number = Int(suffix), number > 0 else { return nil }
        return number
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
    }
}

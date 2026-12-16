import Foundation
import CoreGraphics

/// A presentation range only. Persistence, prompt construction, scripts, search
/// and export always retain the complete conversation.
nonisolated struct ChatTranscriptRenderWindow: Equatable {
    let visibleRange: Range<Int>
    var lowerBound: Int { visibleRange.lowerBound }
    var hiddenCount: Int { lowerBound }

    init(totalCount: Int, limit: Int, requestedCount: Int, including messageIndex: Int? = nil) {
        let total = max(0, totalCount)
        let count = limit <= 0 ? total : min(total, max(limit, requestedCount))
        let lower = messageIndex.flatMap { (0..<total).contains($0) ? min(total - count, $0) : nil } ?? (total - count)
        visibleRange = lower..<total
    }

    static func expandedCount(current: Int, limit: Int, total: Int) -> Int {
        let total = max(0, total)
        guard limit > 0 else { return total }
        let current = min(total, max(limit, current))
        return current + min(limit, total - current)
    }
}

/// Temporary zero-size and detached native hosts cannot replace a message's
/// complete HTML measurement. Only an attached viewport at its laid-out width
/// participates; content height changes remain valid after attachment.
nonisolated struct ChatMessageViewportState {
    private(set) var size: CGSize = .zero
    private(set) var isAttached = false
    private(set) var retainedHeight: CGFloat?

    mutating func attach(size: CGSize) -> Bool {
        guard Self.isValid(size) else { return false }
        let changed = !isAttached || abs(self.size.width - size.width) > 0.5
        self.size = size
        isAttached = true
        return changed
    }

    @discardableResult mutating func detach() -> Bool {
        let changed = isAttached
        isAttached = false
        return changed
    }

    func acceptsMeasurement(size: CGSize, isInWindow: Bool) -> Bool {
        isAttached && isInWindow && Self.isValid(size) && abs(self.size.width - size.width) <= 0.5
    }

    mutating func confirm(height: CGFloat) {
        guard isAttached, height.isFinite, height >= 36 else { return }
        retainedHeight = height
    }

    mutating func resetContent() { retainedHeight = nil }

    func presentationSize(in hostSize: CGSize) -> CGSize {
        CGSize(width: hostSize.width, height: retainedHeight ?? hostSize.height)
    }

    private static func isValid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
    }
}

/// The setting counts model replies only. User/system messages keep independent
/// display eligibility; regeneration reuses its reply rather than counting twice.
nonisolated struct ChatMessageExpansionWindow: Equatable {
    let assistantMessageIDs: Set<UUID>
    let nonAssistantMessageIDs: Set<UUID>
    let automaticOrderedMessageIDs: [UUID]
    let automaticMessageIDs: Set<UUID>
    let automaticExpandedMessageCount: Int
    let generationID: UUID?
    let generationMessageID: UUID?

    init(assistantMessageIDs: [UUID], nonAssistantMessageIDs: [UUID] = [],
         generationID: UUID? = nil, replacingMessageID: UUID? = nil,
         automaticExpandedMessageCount: Int = ChatMessageExpansionPolicy.defaultCount) {
        let count = ChatMessageExpansionPolicy.normalizedCount(automaticExpandedMessageCount)
        var ordered = assistantMessageIDs
        if let generationID {
            let messageID = replacingMessageID ?? generationID
            ordered.removeAll { $0 == messageID }
            ordered.append(messageID)
        }
        self.assistantMessageIDs = Set(ordered)
        self.nonAssistantMessageIDs = Set(nonAssistantMessageIDs)
        automaticOrderedMessageIDs = Array(ordered.suffix(count))
        automaticMessageIDs = Set(automaticOrderedMessageIDs)
        self.automaticExpandedMessageCount = count
        self.generationID = generationID
        generationMessageID = generationID.map { replacingMessageID ?? $0 }
    }
}

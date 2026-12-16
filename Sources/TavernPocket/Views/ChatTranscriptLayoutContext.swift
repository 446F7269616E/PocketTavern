import SwiftUI
import Observation
import UIKit

/// Keeps asynchronous HTML sizing local to one transcript. Cache writes do not
/// invalidate cells; only an approved height application changes SwiftUI state.
@MainActor @Observable final class ChatTranscriptLayoutContext {
    @ObservationIgnored let messageDocuments = ChatMessageDocumentCache()
    @ObservationIgnored var scrollOwnerID: UUID?
    @ObservationIgnored private var settledNavigationRequestID: UUID?
    var containerWidth: CGFloat = 0
    var windowHeight: CGFloat = 0
    private(set) var presentationID = UUID()
    @ObservationIgnored var isUserScrolling: (() -> Bool)?
    @ObservationIgnored var willApplyHTMLHeight: ((UUID) -> Void)?
    @ObservationIgnored var didApplyHTMLHeight: (() -> Void)?
    @ObservationIgnored var didLayoutHTMLPresentation: (() -> Void)?
    @ObservationIgnored var hasConfirmedPresentationLayout: (() -> Bool)?
    @ObservationIgnored var revealHTMLFocus: ((UIView, CGRect?) -> Void)?
    @ObservationIgnored private var cache: [HTMLHeightKey: CachedHeight] = [:]
    @ObservationIgnored private var cachedBytes = 0
    @ObservationIgnored private var sequence: UInt64 = 0
    @ObservationIgnored private var pending: [UUID: PendingHeight] = [:]
    @ObservationIgnored private var heightFlushScheduled = false
    @ObservationIgnored private var flushRevision: UInt64 = 0
    @ObservationIgnored private var isValid = true
    @ObservationIgnored private var markdownImages: [MarkdownImageKey: Image] = [:]
    @ObservationIgnored private weak var sessionCache: ConversationSessionCache?
    private var sessionLease: ConversationSessionCache.Lease?
    @ObservationIgnored private var sessionConversationID: UUID?

    var canCommitPresentation: Bool { isValid && hasConfirmedPresentationLayout?() == true }
    var hasCurrentSessionCacheLease: Bool {
        guard let sessionLease, let sessionCache else { return true }
        return sessionCache.isCurrent(sessionLease)
    }

    private struct WarmHeightSnapshot: ConversationSessionCacheArtifact {
        let entries: [HTMLHeightKey: CachedHeight]
        let sequence: UInt64
    }

    init() {
        messageDocuments.onExpansionChange = { [weak self] in self?.pruneMarkdownImages() }
    }

    func canReceiveNavigationRequest(_ requestID: UUID, ownerID: UUID) -> Bool {
        scrollOwnerID == ownerID && settledNavigationRequestID != requestID
    }

    func settleNavigationRequest(_ requestID: UUID, ownerID: UUID) {
        guard scrollOwnerID == ownerID else { return }
        settledNavigationRequestID = requestID
    }

    func updateViewport(_ size: CGSize, displayScale: CGFloat) {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
        let scale = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        let width = (size.width * scale).rounded() / scale
        let height = (size.height * scale).rounded() / scale
        if containerWidth != width { containerWidth = width }
        if windowHeight != height { windowHeight = height }
    }

    /// Restore before message views capture their initial height State. These
    /// values seed layout only; every new HTML document still reports real ready.
    func prepareSessionCache(conversationID: UUID, store: AppStore) {
        guard messageDocuments.canPrepareSessionCache else { return }
        let pool = store.conversationSessionCache
        guard sessionCache !== pool || sessionConversationID != conversationID else { return }
        guard sessionConversationID == nil else { return }
        isValid = true
        sessionCache = pool
        sessionConversationID = conversationID
        let lease = pool.lease(for: conversationID)
        sessionLease = lease
        if let snapshot = pool.value(for: lease, key: "html-heights", as: WarmHeightSnapshot.self) {
            cache = snapshot.entries.filter { $0.key.conversationID == conversationID }
            cachedBytes = cache.values.reduce(0) { $0 + $1.byteCost }
            sequence = snapshot.sequence
        }
        messageDocuments.prepareSessionCache(conversationID: conversationID, store: store)
    }

    func retainSessionArtifacts() {
        messageDocuments.retainSessionArtifacts()
        guard messageDocuments.canRetainSessionArtifacts, let sessionCache, let sessionLease,
              sessionCache.isCurrent(sessionLease) else { return }
        guard !cache.isEmpty else {
            sessionCache.discardArtifact(for: sessionLease, key: "html-heights")
            return
        }
        _ = sessionCache.retain(WarmHeightSnapshot(entries: cache, sequence: sequence), for: sessionLease,
                                key: "html-heights", byteCost: max(1, cachedBytes))
        // SwiftUI.Image has no public decoded-byte cost or HTTP freshness data.
        // Keep those live-page images local rather than adding an unbounded
        // opaque image cache to this session pool.
    }

    func parkSessionDocuments() {
        messageDocuments.parkSessionDocuments()
    }

    private struct MarkdownImageKey: Hashable {
        let conversationID: UUID
        let messageID: UUID
        let variantID: UUID?
        let url: URL
    }

    func markdownImage(context: HelperRuntimeContext, url: URL) -> Image? {
        guard let messageID = context.messageID, messageDocuments.allowsInteraction(in: context) else { return nil }
        return markdownImages[.init(conversationID: context.conversationID, messageID: messageID,
                                    variantID: context.messageVariantID, url: url)]
    }

    func retainMarkdownImage(_ image: Image, context: HelperRuntimeContext, url: URL) {
        guard isValid, let messageID = context.messageID, messageDocuments.allowsInteraction(in: context) else { return }
        markdownImages = markdownImages.filter {
            $0.key.messageID != messageID || $0.key.variantID == context.messageVariantID
        }
        markdownImages[.init(conversationID: context.conversationID, messageID: messageID,
                             variantID: context.messageVariantID, url: url)] = image
    }

    private func pruneMarkdownImages() {
        markdownImages = markdownImages.filter {
            messageDocuments.allowsInteraction(in: .init(conversationID: $0.key.conversationID, messageID: $0.key.messageID))
        }
    }

    nonisolated struct HTMLHeightKey: Hashable {
        let conversationID: UUID
        let messageID: UUID
        let variantID: UUID?
        let source: String
        let themeJSON: String
        let dynamicType: String
        let colorScheme: String
        let colorContrast: String
        let scriptsEnabled: Bool
        let renderCodeBlocks: Bool
        let externalResourcesEnabled: Bool
        let containerWidth: CGFloat
        let windowHeight: CGFloat
        var renderMarkdown = true

        // Large source/theme strings remain part of exact equality. Hash only
        // stable identity and the small layout fields used on every sizing pass.
        func hash(into hasher: inout Hasher) {
            hasher.combine(conversationID); hasher.combine(messageID); hasher.combine(variantID)
            hasher.combine(dynamicType); hasher.combine(colorScheme); hasher.combine(colorContrast)
            hasher.combine(scriptsEnabled); hasher.combine(renderCodeBlocks); hasher.combine(externalResourcesEnabled); hasher.combine(renderMarkdown)
            hasher.combine(containerWidth); hasher.combine(windowHeight)
        }

        fileprivate var byteCost: Int { source.utf8.count + themeJSON.utf8.count + 256 }

        fileprivate func hasSameContent(as other: Self) -> Bool {
            conversationID == other.conversationID && messageID == other.messageID
                && variantID == other.variantID && source == other.source && themeJSON == other.themeJSON
                && dynamicType == other.dynamicType && colorScheme == other.colorScheme
                && colorContrast == other.colorContrast && scriptsEnabled == other.scriptsEnabled
                && renderCodeBlocks == other.renderCodeBlocks && externalResourcesEnabled == other.externalResourcesEnabled
                && renderMarkdown == other.renderMarkdown
        }
    }

    /// A different width can seed the first frame, but never becomes a confirmed
    /// measurement for the new key until its own document reports a ready height.
    func cachedHeight(for key: HTMLHeightKey) -> CGFloat? {
        guard isValid else { return nil }
        let match = cache[key] != nil ? key : cache.keys
            .filter { $0.hasSameContent(as: key) }
            .max { (cache[$0]?.sequence ?? 0) < (cache[$1]?.sequence ?? 0) }
        guard let match, var entry = cache[match] else { return nil }
        sequence &+= 1
        entry.sequence = sequence
        cache[match] = entry
        return entry.height
    }

    func updateHeight(_ height: CGFloat, confirmed: Bool, key: HTMLHeightKey, ownerID: UUID,
                      needsApply: Bool = true,
                      apply: @escaping @MainActor (CGFloat) -> Void) {
        guard isValid, sessionConversationID == key.conversationID, height.isFinite, height >= 36,
              let revision = messageDocuments.heightMeasurementRevision(for: key, ownerID: ownerID) else { return }
        if confirmed { cacheHeight(height, for: key) }
        guard needsApply else {
            cancelHeightUpdate(messageID: key.messageID, ownerID: ownerID)
            if confirmed { didApplyHTMLHeight?() }
            return
        }
        // Apply the callback and height from the same measurement. A newer
        // provisional size cannot inherit an earlier confirmation.
        pending[key.messageID] = PendingHeight(ownerID: ownerID, key: key, height: height,
                                              measurementRevision: revision, apply: apply)
        scheduleHeightFlush()
    }

    func cancelHeightUpdate(messageID: UUID, ownerID: UUID) {
        guard pending[messageID]?.ownerID == ownerID else { return }
        pending[messageID] = nil
    }

    func hasPendingHeightUpdate(messageID: UUID, ownerID: UUID) -> Bool {
        guard let update = pending[messageID], update.ownerID == ownerID else { return false }
        return isCurrentHeightUpdate(update)
    }

    func hasPendingHeightUpdates(in messageIDs: Set<UUID>) -> Bool {
        pending.contains { messageIDs.contains($0.key) && isCurrentHeightUpdate($0.value) }
    }

    private func isCurrentHeightUpdate(_ update: PendingHeight) -> Bool {
        messageDocuments.heightMeasurementRevision(for: update.key, ownerID: update.ownerID) == update.measurementRevision
    }

    func detachScrollOwner(_ ownerID: UUID? = nil) {
        guard ownerID == nil || scrollOwnerID == ownerID else { return }
        scrollOwnerID = nil
        isUserScrolling = nil
        willApplyHTMLHeight = nil
        didApplyHTMLHeight = nil
        didLayoutHTMLPresentation = nil
        hasConfirmedPresentationLayout = nil
        revealHTMLFocus = nil
        // A removed scrolling host cannot leave a prepared document's ready
        // height waiting forever for its old end-dragging callback.
        flushHeightUpdates()
    }

    func flushHeightUpdates() {
        guard isValid, isUserScrolling?() != true else { return }
        let updates = pending.filter { isCurrentHeightUpdate($0.value) }
        pending.removeAll(keepingCapacity: true)
        guard !updates.isEmpty else { return }
        let revision = flushRevision
        for messageID in updates.keys {
            guard isValid, flushRevision == revision else { return }
            willApplyHTMLHeight?(messageID)
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            for update in updates.values {
                guard isValid, flushRevision == revision else { return }
                update.apply(update.height)
            }
        }
        didApplyHTMLHeight?()
    }

    func reset() {
        presentationID = UUID()
        messageDocuments.reset()
        markdownImages.removeAll()
        pending.removeAll()
        cache.removeAll()
        cachedBytes = 0
        sequence = 0
        sessionCache = nil
        sessionLease = nil
        sessionConversationID = nil
        flushRevision &+= 1
        heightFlushScheduled = false
        isValid = false
    }

    func invalidate() {
        reset()
        isValid = false
        isUserScrolling = nil
        willApplyHTMLHeight = nil
        didApplyHTMLHeight = nil
        didLayoutHTMLPresentation = nil
        hasConfirmedPresentationLayout = nil
        revealHTMLFocus = nil
    }

    private func scheduleHeightFlush() {
        guard !heightFlushScheduled else { return }
        heightFlushScheduled = true
        let revision = flushRevision
        // WebKit can report several visible documents in one main-loop turn.
        // Commit their latest heights together; dragging keeps them queued until
        // the native list explicitly flushes after the gesture.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isValid, self.flushRevision == revision else { return }
            self.heightFlushScheduled = false
            self.flushHeightUpdates()
        }
    }

    private func cacheHeight(_ height: CGFloat, for key: HTMLHeightKey) {
        // Ready replay and unchanged DOM reports must not repeatedly measure
        // UTF-8 cost, replace the entry, or churn the height-cache LRU.
        if let previous = cache[key], previous.height == height { return }
        let cost = key.byteCost
        guard cost <= 8 * 1_024 * 1_024 else { return }
        if let old = cache.removeValue(forKey: key) { cachedBytes -= old.byteCost }
        sequence &+= 1
        cache[key] = CachedHeight(height: height, sequence: sequence, byteCost: cost)
        cachedBytes += cost
        while cache.count > 128 || cachedBytes > 8 * 1_024 * 1_024 {
            guard let oldest = cache.min(by: { $0.value.sequence < $1.value.sequence }) else { break }
            cachedBytes -= oldest.value.byteCost
            cache[oldest.key] = nil
        }
    }

    private struct CachedHeight { let height: CGFloat; var sequence: UInt64; let byteCost: Int }
    private struct PendingHeight {
        let ownerID: UUID
        let key: HTMLHeightKey
        let height: CGFloat
        let measurementRevision: Int
        let apply: @MainActor (CGFloat) -> Void
    }
}

private struct ChatTranscriptLayoutContextKey: EnvironmentKey {
    nonisolated static let defaultValue: ChatTranscriptLayoutContext? = nil
}

extension EnvironmentValues {
    nonisolated var chatTranscriptLayoutContext: ChatTranscriptLayoutContext? {
        get { self[ChatTranscriptLayoutContextKey.self] }
        set { self[ChatTranscriptLayoutContextKey.self] = newValue }
    }
}

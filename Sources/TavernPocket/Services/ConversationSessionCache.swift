import Foundation
import Observation

/// Conform only immutable derived-value snapshots. A snapshot must not retain
/// a document, WebView, coordinator, task, observer, lease callback or author JS.
@MainActor protocol ConversationSessionCacheArtifact { }

/// A parked runtime has no presentation owner or native activity. Its owner
/// must explicitly tear it down when the foreground cache releases it.
@MainActor protocol ConversationSessionCacheRuntime: AnyObject {
    func releaseRetainedRuntime()
    func waitForPendingRetention() async
}

extension ConversationSessionCacheRuntime {
    func waitForPendingRetention() async { }
}

/// Per-AppStore foreground reuse, separate from archived conversation data.
@MainActor @Observable final class ConversationSessionCache {
    nonisolated struct Lease: Equatable, Sendable {
        let conversationID: UUID
        fileprivate let epoch: UUID
        fileprivate let conversationRevision: UInt64
    }

    nonisolated struct RuntimeReservation: Sendable {
        fileprivate let epoch: UUID
        fileprivate let lease: Lease
        fileprivate let key: String
        fileprivate let revision: UInt64
    }

    nonisolated struct Limits: Equatable, Sendable {
        var artifactByteLimit = 32 * 1_024 * 1_024
        var conversationLimit = ChatSessionCachePolicy.defaultCount
        var artifactsPerConversation = 4
        var resourceScopeLimit = 2
        var resourceMemoryCapacity = 16 * 1_024 * 1_024
        var idleTimeToLive: TimeInterval = .infinity
    }

    private struct Artifact {
        let typeID: ObjectIdentifier
        let value: any ConversationSessionCacheArtifact
        let byteCost: Int
    }

    private struct ConversationEntry {
        var artifacts: [String: Artifact] = [:]
        var byteCost = 0
        var lastAccess: TimeInterval
        var sequence: UInt64
    }

    private struct ResourceEntry {
        let scope: HelperResourceCacheScope
        var lastAccess: TimeInterval
        var sequence: UInt64
    }
    private final class ProvisionalResourceScope {
        weak var value: HelperResourceCacheScope?
        init(_ value: HelperResourceCacheScope) { self.value = value }
    }
    private final class ActiveRuntime {
        weak var value: (any ConversationSessionCacheRuntime)?
        init(_ value: any ConversationSessionCacheRuntime) { self.value = value }
    }

    private var limits: Limits
    private let now: @MainActor () -> TimeInterval
    private var epoch = UUID()
    private var conversationRevisions: [UUID: UInt64] = [:]
    private var conversations: [UUID: ConversationEntry] = [:]
    private var resources: [UUID: ResourceEntry] = [:]
    private var provisionalResources: [UUID: ProvisionalResourceScope] = [:]
    private var runtimes: [UUID: [String: any ConversationSessionCacheRuntime]] = [:]
    private var runtimeRetentionSequences: [UUID: [String: UInt64]] = [:]
    private var pendingRuntimes: [UUID: [String: any ConversationSessionCacheRuntime]] = [:]
    private var runtimeRevisions: [UUID: [String: UInt64]] = [:]
    private var retentionEpoch = UUID()
    private var activeRuntimes: [UUID: [String: ActiveRuntime]] = [:]
    private var recentConversations: [UUID: UInt64] = [:]
    private var tracksConversationVisits = false
    private var sequence: UInt64 = 0
    private var isSuspended = false
    private(set) var retainedArtifactBytes = 0
    var isAvailableForCaching: Bool { !isSuspended }

    init(limits: Limits = Limits(), now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.limits = Limits(artifactByteLimit: max(0, limits.artifactByteLimit),
                             conversationLimit: max(0, limits.conversationLimit),
                             artifactsPerConversation: max(0, limits.artifactsPerConversation),
                             resourceScopeLimit: max(0, limits.resourceScopeLimit),
                             resourceMemoryCapacity: max(0, limits.resourceMemoryCapacity),
                             idleTimeToLive: max(0, limits.idleTimeToLive))
        self.now = now
    }

    func lease(for conversationID: UUID) -> Lease {
        Lease(conversationID: conversationID, epoch: epoch,
              conversationRevision: conversationRevisions[conversationID] ?? 0)
    }

    func isCurrent(_ lease: Lease) -> Bool {
        lease.epoch == epoch && lease.conversationRevision == (conversationRevisions[lease.conversationID] ?? 0)
    }

    func setConversationLimit(_ count: Int) {
        let normalized = ChatSessionCachePolicy.normalizedCount(count)
        guard limits.conversationLimit != normalized else { return }
        limits.conversationLimit = normalized
        limits.resourceScopeLimit = normalized
        trimConversationVisits()
        trimArtifactsToBudget()
        trimResourceScopes()
    }

    /// Commit a successfully prepared access. Entering an unfinished page or
    /// receiving a late disappearance/resource callback cannot evict it.
    @discardableResult
    func markConversationUsed(_ lease: Lease) -> Bool {
        guard !isSuspended, isCurrent(lease) else { return false }
        tracksConversationVisits = true
        recentConversations[lease.conversationID] = nextSequence()
        trimConversationVisits()
        if let scope = provisionalResources.removeValue(forKey: lease.conversationID)?.value {
            resources[lease.conversationID] = ResourceEntry(scope: scope, lastAccess: now(), sequence: nextSequence())
            trimResourceScopes()
        }
        return recentConversations[lease.conversationID] != nil
    }

    private func trimConversationVisits() {
        while recentConversations.count > limits.conversationLimit {
            guard let oldest = recentConversations.min(by: { $0.value < $1.value }) else { break }
            recentConversations[oldest.key] = nil
            removeArtifacts(for: oldest.key)
            resources[oldest.key] = nil
            releaseRuntime(for: oldest.key)
        }
    }

    @discardableResult
    func retainRuntime(_ runtime: any ConversationSessionCacheRuntime, for lease: Lease,
                       key: String = "message-documents") -> Bool {
        guard canRetain(for: lease), recentConversations[lease.conversationID] != nil,
              !key.isEmpty, key.utf8.count <= 256 else { return false }
        var entries = runtimes[lease.conversationID] ?? [:]
        if entries[key] == nil, entries.count >= 5 {
            // Message documents own one of the five slots. A slower message
            // inspection must not lose that slot to five faster script sources.
            guard key == "message-documents", let oldest = entries.keys.min(by: {
                let lhs = runtimeRetentionSequences[lease.conversationID]?[$0] ?? 0
                let rhs = runtimeRetentionSequences[lease.conversationID]?[$1] ?? 0
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }) else { return false }
            let released = entries.removeValue(forKey: oldest)
            runtimeRetentionSequences[lease.conversationID]?[oldest] = nil
            released?.releaseRetainedRuntime()
        }
        if let previous = entries.removeValue(forKey: key), previous !== runtime { previous.releaseRetainedRuntime() }
        entries[key] = runtime
        runtimes[lease.conversationID] = entries
        runtimeRetentionSequences[lease.conversationID, default: [:]][key] = nextSequence()
        return true
    }

    func takeRuntime<Value: ConversationSessionCacheRuntime>(for lease: Lease, key: String = "message-documents",
                                                           as type: Value.Type) -> Value? {
        guard canRetain(for: lease), pendingRuntimes[lease.conversationID]?[key] == nil,
              let runtime = runtimes[lease.conversationID]?[key] as? Value else { return nil }
        runtimeRevisions[lease.conversationID, default: [:]][key, default: 0] &+= 1
        runtimes[lease.conversationID]?[key] = nil
        runtimeRetentionSequences[lease.conversationID]?[key] = nil
        if runtimes[lease.conversationID]?.isEmpty == true { runtimes[lease.conversationID] = nil }
        return runtime
    }

    func hasPendingRuntime(for lease: Lease, key: String = "message-documents") -> Bool {
        canRetain(for: lease) && pendingRuntimes[lease.conversationID]?[key] != nil
    }

    func waitForPendingRuntime(for lease: Lease, key: String = "message-documents") async {
        guard canRetain(for: lease), let runtime = pendingRuntimes[lease.conversationID]?[key] else { return }
        await runtime.waitForPendingRetention()
    }

    func isCurrent(_ reservation: RuntimeReservation) -> Bool {
        reservation.epoch == retentionEpoch && canRetain(for: reservation.lease)
            && runtimeRevisions[reservation.lease.conversationID]?[reservation.key] == reservation.revision
    }

    func reserveRuntime(for lease: Lease, key: String = "message-documents") -> RuntimeReservation {
        if canRetain(for: lease) { runtimeRevisions[lease.conversationID, default: [:]][key, default: 0] &+= 1 }
        return RuntimeReservation(epoch: retentionEpoch, lease: lease, key: key,
            revision: runtimeRevisions[lease.conversationID]?[key] ?? 0)
    }

    func activeRuntime<Value: ConversationSessionCacheRuntime>(for lease: Lease, key: String,
                                                             as type: Value.Type) -> Value? {
        guard isCurrent(lease) else { return nil }
        return activeRuntimes[lease.conversationID]?[key]?.value as? Value
    }

    func registerActiveRuntime(_ runtime: any ConversationSessionCacheRuntime, for lease: Lease, key: String) {
        guard isCurrent(lease) else { return }
        let live = activeRuntimes[lease.conversationID, default: [:]].filter { $0.value.value != nil }
        activeRuntimes[lease.conversationID] = live
        activeRuntimes[lease.conversationID, default: [:]][key] = ActiveRuntime(runtime)
    }

    func claimActiveRuntime<Value: ConversationSessionCacheRuntime>(_ runtime: Value, for lease: Lease,
                                                                   key: String) -> Bool {
        guard isCurrent(lease), activeRuntimes[lease.conversationID]?[key]?.value === runtime else { return false }
        runtimeRevisions[lease.conversationID, default: [:]][key, default: 0] &+= 1
        if pendingRuntimes[lease.conversationID]?[key] === runtime {
            pendingRuntimes[lease.conversationID]?[key] = nil
            if pendingRuntimes[lease.conversationID]?.isEmpty == true { pendingRuntimes[lease.conversationID] = nil }
        }
        if runtimes[lease.conversationID]?[key] === runtime {
            runtimes[lease.conversationID]?[key] = nil
            runtimeRetentionSequences[lease.conversationID]?[key] = nil
            if runtimes[lease.conversationID]?.isEmpty == true { runtimes[lease.conversationID] = nil }
        }
        return true
    }

    func stageRuntime(_ runtime: any ConversationSessionCacheRuntime, reservation: RuntimeReservation) {
        guard isCurrent(reservation) else {
            runtime.releaseRetainedRuntime()
            return
        }
        if let previous = pendingRuntimes[reservation.lease.conversationID]?[reservation.key], previous !== runtime {
            previous.releaseRetainedRuntime()
        }
        pendingRuntimes[reservation.lease.conversationID, default: [:]][reservation.key] = runtime
    }

    func discardPendingRuntime(reservation: RuntimeReservation) {
        guard reservation.epoch == retentionEpoch,
              runtimeRevisions[reservation.lease.conversationID]?[reservation.key] == reservation.revision else { return }
        pendingRuntimes[reservation.lease.conversationID]?[reservation.key] = nil
        if pendingRuntimes[reservation.lease.conversationID]?.isEmpty == true {
            pendingRuntimes[reservation.lease.conversationID] = nil
        }
    }

    @discardableResult
    func retainRuntime(_ runtime: any ConversationSessionCacheRuntime, reservation: RuntimeReservation) -> Bool {
        guard reservation.epoch == retentionEpoch,
              runtimeRevisions[reservation.lease.conversationID]?[reservation.key] == reservation.revision else { return false }
        discardPendingRuntime(reservation: reservation)
        return retainRuntime(runtime, for: reservation.lease, key: reservation.key)
    }

    func hasCachedContent(conversationID: UUID) -> Bool {
        guard !isSuspended else { return false }
        return conversations[conversationID]?.artifacts.isEmpty == false
            || runtimes[conversationID]?.isEmpty == false
            || pendingRuntimes[conversationID]?.isEmpty == false
    }

    func discardArtifact(for lease: Lease, key: String) {
        guard isCurrent(lease), var entry = conversations[lease.conversationID],
              let removed = entry.artifacts.removeValue(forKey: key) else { return }
        entry.byteCost -= removed.byteCost
        retainedArtifactBytes -= removed.byteCost
        conversations[lease.conversationID] = entry.artifacts.isEmpty ? nil : entry
    }

    /// Type identity participates in lookup; an unrelated snapshot cannot be
    /// recovered by reusing another feature's string key.
    func value<Value: ConversationSessionCacheArtifact>(for lease: Lease, key: String, as type: Value.Type) -> Value? {
        guard !isSuspended, isCurrent(lease) else { return nil }
        trimExpired()
        guard var entry = conversations[lease.conversationID], let artifact = entry.artifacts[key],
              artifact.typeID == ObjectIdentifier(type), let value = artifact.value as? Value else { return nil }
        entry.lastAccess = now()
        entry.sequence = nextSequence()
        conversations[lease.conversationID] = entry
        return value
    }

    /// Cost is supplied by the typed snapshot owner, including retained source,
    /// parsed content and decoded images. These are retention budgets, not a
    /// claim about the whole process or WebKit's opaque resource memory.
    @discardableResult
    func retain<Value: ConversationSessionCacheArtifact>(_ value: Value, for lease: Lease,
                                                        key: String, byteCost: Int) -> Bool {
        guard canRetain(for: lease), limits.idleTimeToLive > 0,
              limits.conversationLimit > 0, limits.artifactsPerConversation > 0,
              byteCost >= 0, byteCost <= limits.artifactByteLimit,
              !key.isEmpty, key.utf8.count <= 128 else { return false }
        trimExpired()
        var entry = conversations[lease.conversationID]
            ?? ConversationEntry(lastAccess: now(), sequence: nextSequence())
        guard entry.artifacts[key] != nil || entry.artifacts.count < limits.artifactsPerConversation else { return false }
        let previousCost = entry.artifacts[key]?.byteCost ?? 0
        entry.artifacts[key] = Artifact(typeID: ObjectIdentifier(Value.self), value: value, byteCost: byteCost)
        entry.byteCost += byteCost - previousCost
        entry.lastAccess = now()
        entry.sequence = nextSequence()
        retainedArtifactBytes += byteCost - previousCost
        conversations[lease.conversationID] = entry
        trimArtifactsToBudget()
        return conversations[lease.conversationID]?.artifacts[key] != nil
    }

    /// A nonpersistent resource scope can outlive a page without retaining any
    /// WebView or JavaScript. It stays isolated to this conversation and store.
    /// The website store and HTTP response cache remain lazy inside the scope.
    func resourceScope(for lease: Lease) -> HelperResourceCacheScope? {
        guard !isSuspended, isCurrent(lease), limits.resourceScopeLimit > 0, limits.idleTimeToLive > 0 else { return nil }
        trimExpired()
        if var entry = resources[lease.conversationID] {
            entry.lastAccess = now()
            entry.sequence = nextSequence()
            resources[lease.conversationID] = entry
            return entry.scope
        }
        provisionalResources = provisionalResources.filter { $0.value.value != nil }
        let scope = provisionalResources[lease.conversationID]?.value
            ?? HelperResourceCacheScope(memoryCapacity: limits.resourceMemoryCapacity)
        guard !tracksConversationVisits || recentConversations[lease.conversationID] != nil else {
            provisionalResources[lease.conversationID] = ProvisionalResourceScope(scope)
            return scope
        }
        resources[lease.conversationID] = ResourceEntry(scope: scope, lastAccess: now(), sequence: nextSequence())
        trimResourceScopes()
        return scope
    }

    private func trimResourceScopes() {
        while resources.count > limits.resourceScopeLimit {
            guard let oldest = resources.min(by: { $0.value.sequence < $1.value.sequence }) else { break }
            resources[oldest.key] = nil
        }
    }

    /// Background suspension clears only idle pool ownership. Keep leases valid
    /// so a still-mounted foreground page can cache again after returning.
    func setApplicationActive(_ active: Bool) {
        isSuspended = !active
        if active { trimExpired() }
        else { removeRetainedValues() }
    }

    func releaseForMemoryPressure() { removeRetainedValues() }

    /// Deletion/recovery invalidates prior page leases as well as cached values,
    /// rejecting delayed onDisappear/measurement callbacks from the old data.
    func invalidate(conversationID: UUID) {
        conversationRevisions[conversationID, default: 0] &+= 1
        removeArtifacts(for: conversationID)
        resources[conversationID] = nil
        provisionalResources[conversationID] = nil
        recentConversations[conversationID] = nil
        activeRuntimes[conversationID] = nil
        releaseRuntime(for: conversationID)
    }

    func invalidateAll() {
        epoch = UUID()
        conversationRevisions.removeAll()
        recentConversations.removeAll()
        tracksConversationVisits = false
        activeRuntimes.removeAll()
        removeRetainedValues()
    }

    private func nextSequence() -> UInt64 {
        sequence &+= 1
        return sequence
    }

    private func canRetain(for lease: Lease) -> Bool {
        !isSuspended && isCurrent(lease)
            && (!tracksConversationVisits || recentConversations[lease.conversationID] != nil)
    }

    private func trimExpired() {
        let timestamp = now()
        for (id, entry) in conversations where timestamp - entry.lastAccess >= limits.idleTimeToLive {
            removeArtifacts(for: id)
        }
        for (id, entry) in resources where timestamp - entry.lastAccess >= limits.idleTimeToLive {
            resources[id] = nil
        }
    }

    private func trimArtifactsToBudget() {
        while conversations.count > limits.conversationLimit || retainedArtifactBytes > limits.artifactByteLimit {
            guard let oldest = conversations.min(by: { $0.value.sequence < $1.value.sequence }) else { break }
            removeArtifacts(for: oldest.key)
        }
    }

    private func removeArtifacts(for conversationID: UUID) {
        if let removed = conversations.removeValue(forKey: conversationID) { retainedArtifactBytes -= removed.byteCost }
    }

    private func removeRetainedValues() {
        retentionEpoch = UUID()
        runtimeRevisions.removeAll()
        for id in Array(runtimes.keys) { releaseRuntime(for: id) }
        for id in Array(pendingRuntimes.keys) { releaseRuntime(for: id) }
        conversations.removeAll()
        resources.removeAll()
        provisionalResources.removeAll()
        runtimeRetentionSequences.removeAll()
        retainedArtifactBytes = 0
    }

    private func releaseRuntime(for conversationID: UUID) {
        runtimeRetentionSequences[conversationID] = nil
        let released = runtimes.removeValue(forKey: conversationID)
        if let released { for runtime in released.values { runtime.releaseRetainedRuntime() } }
        let pending = pendingRuntimes.removeValue(forKey: conversationID)
        if let pending { for runtime in pending.values { runtime.releaseRetainedRuntime() } }
    }
}

import Foundation

/// Counts discovered resource operations, never bytes or a known page total.
/// A browser completion with an opaque HTTP status is not a success claim.
nonisolated struct HelperResourceLoadProgress: Equatable, Sendable {
    var pendingCount = 0
    var loadedCount = 0
    var failedCount = 0
    var stalledCount = 0
    var isDiscoveryLimited = false

    var totalCount: Int { pendingCount + loadedCount + failedCount + stalledCount }
    var completedCount: Int { loadedCount + failedCount + stalledCount }
    var isLoading: Bool { pendingCount > 0 }
    var fractionCompleted: Double? {
        totalCount > 0 ? Double(loadedCount) / Double(totalCount) : nil
    }
}

/// Document-local diagnostics. Batches have frame identity and monotonic
/// sequence numbers; they grant no data, network or execution capabilities.
@MainActor final class HelperResourceLoadTracker {
    enum State: String { case pending, loaded, failed, stalled, cleared }
    private struct Entry {
        var state: State
        let startedAt: Date
    }
    private static let maximumResources = 1_024
    private static let maximumFrames = 32
    private static let resourceTypes: Set<String> = ["script", "style", "image", "frame", "media", "object", "font", "fetch", "other"]
    private var entries: [String: Entry] = [:]
    private var frameSequences: [String: Int] = [:]
    private(set) var progress = HelperResourceLoadProgress()
    private static let stallInterval: TimeInterval = 15

    var nextStallDelay: Duration? {
        guard let first = entries.values.lazy.filter({ $0.state == .pending }).map(\.startedAt).min() else { return nil }
        return .seconds(max(0, Self.stallInterval + first.timeIntervalSinceNow))
    }

    func reset() {
        entries.removeAll(keepingCapacity: true)
        frameSequences.removeAll(keepingCapacity: true)
        progress = HelperResourceLoadProgress()
    }

    func receiveBatch(_ payload: [String: Any]) -> Bool {
        guard let frameID = payload["frameID"] as? String, !frameID.isEmpty, frameID.utf8.count <= 128,
              let sequence = payload["sequence"] as? Int, sequence >= 0,
              let states = payload["states"] as? [[String: Any]], states.count <= 32 else { return false }
        if let previous = frameSequences[frameID], sequence <= previous { return true }
        var updates: [(String, State)] = []
        updates.reserveCapacity(states.count)
        for item in states {
            guard let (id, state) = Self.validated(item), id.hasPrefix(frameID + ":") else { return false }
            updates.append(("frame:" + id, state))
        }
        guard frameSequences[frameID] != nil || frameSequences.count < Self.maximumFrames else {
            progress.isDiscoveryLimited = true
            return true
        }
        frameSequences[frameID] = sequence
        if payload["limitReached"] as? Bool == true { progress.isDiscoveryLimited = true }
        for (id, state) in updates { record(id, state: state) }
        return true
    }

    /// Preserve the older read-only status message for already loaded pages.
    func receiveLegacy(_ payload: [String: Any]) -> Bool {
        guard let (id, state) = Self.validated(payload) else { return false }
        record("legacy:" + id, state: state)
        return true
    }

    func recordNative(_ id: String, state: State) {
        guard UUID(uuidString: id) != nil else { return }
        record("native:" + id, state: state)
    }

    /// A warning is recoverable: a late browser/native completion replaces it.
    func markStalled(now: Date = Date()) {
        for (id, entry) in entries where entry.state == .pending && now.timeIntervalSince(entry.startedAt) >= Self.stallInterval {
            record(id, state: .stalled)
        }
    }

    private func record(_ id: String, state: State) {
        let old = entries[id]
        guard old?.state != state else { return }
        if let old { adjust(old.state, by: -1) }
        if state == .cleared { entries[id] = nil; return }
        guard old != nil || entries.count < Self.maximumResources else { progress.isDiscoveryLimited = true; return }
        entries[id] = Entry(state: state, startedAt: old?.startedAt ?? Date())
        adjust(state, by: 1)
    }

    private func adjust(_ state: State, by delta: Int) {
        switch state {
        case .pending: progress.pendingCount += delta
        case .loaded: progress.loadedCount += delta
        case .failed: progress.failedCount += delta
        case .stalled: progress.stalledCount += delta
        case .cleared: break
        }
    }

    private static func validated(_ payload: [String: Any]) -> (String, State)? {
        guard let id = payload["resourceID"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let rawState = payload["state"] as? String, let state = State(rawValue: rawState),
              let type = payload["resourceType"] as? String, resourceTypes.contains(type),
              let address = payload["url"] as? String, address.utf8.count <= 8_192,
              let url = URL(string: address), HelperExternalResourceConsent.isRemote(url) else { return nil }
        return (id, state == .loaded && payload["outcome"] as? String == "failure" ? .failed : state)
    }
}

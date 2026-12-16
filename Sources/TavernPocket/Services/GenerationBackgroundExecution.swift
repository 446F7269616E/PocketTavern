import Foundation
import Observation
import UIKit

nonisolated struct InterruptedGenerationCheckpoint: Codable, Sendable {
    let operationID: UUID
    let conversationID: UUID
    let replacingMessageID: UUID?
    let modelName: String
    let output: String
    let thought: String
    let variables: HelperGenerationVariables?
    let regexRules: [JSONValue]
    let regexMacros: [String: String]
    let createdAt: Date
}

@MainActor @Observable final class GenerationBackgroundExecution {
    private struct Lease {
        let expiration: @MainActor () -> Void
        var identifier: UIBackgroundTaskIdentifier = .invalid
        var expired = false
    }

    private(set) var hasPendingCheckpoint = false
    private(set) var isRestoringCheckpoint = false
    @ObservationIgnored private var operations: [UUID: Lease] = [:]
    @ObservationIgnored private var enabled = true
    @ObservationIgnored private var checkpointConversations: [UUID: UUID] = [:]
    @ObservationIgnored private var checkpointIndexIsComplete = false

    init() { refreshPendingCheckpoints() }

    func begin(operationID: UUID, enabled: Bool, expiration: @escaping @MainActor () -> Void) {
        end(operationID: operationID)
        self.enabled = enabled
        operations[operationID] = Lease(expiration: expiration)
        acquire(operationID: operationID)
    }

    func end(operationID: UUID) {
        guard let lease = operations.removeValue(forKey: operationID), lease.identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease.identifier)
    }

    func end() {
        for operationID in Array(operations.keys) { end(operationID: operationID) }
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        for operationID in Array(operations.keys) {
            if enabled { acquire(operationID: operationID) }
            else { release(operationID: operationID) }
        }
    }

    func applicationDidBecomeActive() {
        for operationID in Array(operations.keys) {
            operations[operationID]?.expired = false
            acquire(operationID: operationID)
        }
    }

    private func acquire(operationID: UUID) {
        guard enabled, let lease = operations[operationID], !lease.expired, lease.identifier == .invalid else { return }
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish model generation") { [weak self] in
            guard let self, let current = self.operations[operationID] else { return }
            self.operations[operationID]?.expired = true
            current.expiration()
            self.release(operationID: operationID)
        }
        operations[operationID]?.identifier = identifier
    }

    private func release(operationID: UUID) {
        guard let identifier = operations[operationID]?.identifier, identifier != .invalid else { return }
        operations[operationID]?.identifier = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    func saveCheckpoint(_ checkpoint: InterruptedGenerationCheckpoint) throws {
        let file = try checkpointDirectory(create: true).appendingPathComponent(checkpoint.operationID.uuidString + ".json")
        let data = try JSONEncoder().encode(checkpoint)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        checkpointConversations[checkpoint.operationID] = checkpoint.conversationID
        hasPendingCheckpoint = true
    }

    func hasPendingCheckpoint(conversationID: UUID) -> Bool {
        guard hasPendingCheckpoint else { return false }
        if !checkpointIndexIsComplete {
            do { _ = try loadCheckpoints() }
            catch { return true }
        }
        return checkpointConversations.values.contains(conversationID)
    }

    func beginCheckpointRestoration() throws -> [InterruptedGenerationCheckpoint] {
        guard !isRestoringCheckpoint else { return [] }
        let checkpoints = try loadCheckpoints()
        guard !checkpoints.isEmpty else { return [] }
        isRestoringCheckpoint = true
        return checkpoints
    }

    func endCheckpointRestoration() { isRestoringCheckpoint = false }

    func resetAfterErase() {
        end()
        checkpointConversations.removeAll()
        checkpointIndexIsComplete = true
        hasPendingCheckpoint = false
        isRestoringCheckpoint = false
    }

    func clearCheckpoint(operationID: UUID) {
        guard let directory = try? checkpointDirectory(create: false) else { return }
        let file = directory.appendingPathComponent(operationID.uuidString + ".json")
        if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
        let legacy = directory.appendingPathComponent("InterruptedGeneration.json")
        if let data = try? Data(contentsOf: legacy),
           let checkpoint = try? JSONDecoder().decode(InterruptedGenerationCheckpoint.self, from: data),
           checkpoint.operationID == operationID { try? FileManager.default.removeItem(at: legacy) }
        checkpointConversations[operationID] = nil
        checkpointIndexIsComplete = false
        refreshPendingCheckpoints()
    }

    private func refreshPendingCheckpoints() {
        do {
            hasPendingCheckpoint = !(try checkpointFiles()).isEmpty
            if !hasPendingCheckpoint {
                checkpointConversations.removeAll()
                checkpointIndexIsComplete = true
            }
        } catch {
            hasPendingCheckpoint = true
            checkpointIndexIsComplete = false
        }
    }

    private func loadCheckpoints() throws -> [InterruptedGenerationCheckpoint] {
        var records: [UUID: InterruptedGenerationCheckpoint] = [:]
        for file in try checkpointFiles() {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard data.count <= 64 * 1_024 * 1_024 else { throw CocoaError(.fileReadTooLarge) }
            let record = try JSONDecoder().decode(InterruptedGenerationCheckpoint.self, from: data)
            records[record.operationID] = record
        }
        checkpointConversations = records.mapValues(\.conversationID)
        checkpointIndexIsComplete = true
        hasPendingCheckpoint = !records.isEmpty
        return records.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.operationID.uuidString < $1.operationID.uuidString
        }
    }

    private func checkpointFiles() throws -> [URL] {
        let directory = try checkpointDirectory(create: false)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent == "InterruptedGeneration.json" || $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        return files.sorted {
            if $0 == $1 { return false }
            if $0.lastPathComponent == "InterruptedGeneration.json" { return true }
            if $1.lastPathComponent == "InterruptedGeneration.json" { return false }
            return $0.lastPathComponent < $1.lastPathComponent
        }
    }

    private func checkpointDirectory(create: Bool) throws -> URL {
        var directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: create)
            .appendingPathComponent("TavernPocket/GenerationRecovery", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        return directory
    }
}

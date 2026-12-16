import Foundation

/// Small, separate draft archive. Typing never encodes the full chat library.
actor ChatDraftPersistence {
    private var epoch: UUID
    private var canWrite = true
    private var lastSequence: UInt64 = 0

    init(epoch: UUID) { self.epoch = epoch }

    func load() throws -> [String: String] {
        do {
            return try Self.read(from: fileURL(create: false))
        } catch {
            canWrite = false
            throw error
        }
    }

    static func read(from file: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= 64 * 1_024 * 1_024 else { throw CocoaError(.fileReadTooLarge) }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    func revoke(to epoch: UUID) { self.epoch = epoch; lastSequence = 0 }
    func allowAfterErase() { canWrite = true }

    func save(_ values: [String: String], epoch: UUID, sequence: UInt64) throws {
        guard self.epoch == epoch, sequence >= lastSequence else { return }
        lastSequence = sequence
        try Task.checkCancellation()
        guard canWrite else { throw CocoaError(.fileReadCorruptFile) }
        let data = try JSONEncoder().encode(values)
        try Task.checkCancellation()
        try data.write(to: fileURL(create: true), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func fileURL(create: Bool) throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("TavernPocket", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory.appendingPathComponent("ComposerDrafts.json")
    }
}

import Foundation

@MainActor
final class PluginResourcePersistence {
    nonisolated private struct Entry: Codable, Sendable {
        var id: UUID
        var fileName: String
    }

    private var entries: [Entry] = []
    private var baseline: [UUID: InstalledPlugin] = [:]
    private var coordinatedDirectory: URL?

    static func validateBackup(_ folders: BackupFolders) throws {
        let index = folders.support.appendingPathComponent("plugins-index.json")
        let directory = folders.documents.appendingPathComponent("Plugins")
        guard FileManager.default.fileExists(atPath: index.path) else {
            if FileManager.default.fileExists(atPath: directory.path),
               try FileManager.default.contentsOfDirectory(atPath: directory.path).contains(where: { $0.hasSuffix(".json") }) {
                throw CocoaError(.fileReadCorruptFile)
            }
            return
        }
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
        var ids = Set<UUID>()
        for entry in entries {
            guard ids.insert(entry.id).inserted, entry.fileName.hasSuffix(".json"),
                  !entry.fileName.contains("/"), !entry.fileName.utf8.contains(0) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let file = directory.appendingPathComponent(entry.fileName)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let plugin = try JSONDecoder().decode(InstalledPlugin.self, from: Data(contentsOf: file))
            guard plugin.id == entry.id else { throw CocoaError(.fileReadCorruptFile) }
            if let path = plugin.snapshotFolder {
                guard path.hasPrefix("PluginSnapshots/"), path.split(separator: "/").count == 2,
                      UUID(uuidString: String(path.dropFirst("PluginSnapshots/".count))) != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
    }

    func load() throws -> [InstalledPlugin] {
        let index = try indexURL()
        if FileManager.default.fileExists(atPath: index.path) {
            entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
            let records = try readRecords()
            baseline = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            return records
        }
        let legacy = try supportDirectory().appendingPathComponent("plugins.json")
        let records = FileManager.default.fileExists(atPath: legacy.path)
            ? try JSONDecoder().decode([InstalledPlugin].self, from: Data(contentsOf: legacy)) : []
        try migrateSnapshots()
        let saved = try save(records)
        if FileManager.default.fileExists(atPath: legacy.path) { try FileManager.default.removeItem(at: legacy) }
        return saved
    }

    func currentRecords() throws -> [InstalledPlugin] {
        let records = try readRecords()
        baseline = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return records
    }

    @discardableResult
    func save(_ records: [InstalledPlugin], requiring expected: InstalledPlugin? = nil) throws -> [InstalledPlugin] {
        let directory = try resourceDirectory(create: true)
        var coordinationError: NSError?
        var result: Result<[InstalledPlugin], Error>?
        NSFileCoordinator().coordinate(writingItemAt: directory, options: .forMerging, error: &coordinationError) { root in
            coordinatedDirectory = root
            defer { coordinatedDirectory = nil }
            result = Result { try saveInside(records, requiring: expected) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private func saveInside(_ records: [InstalledPlugin], requiring expected: InstalledPlugin?) throws -> [InstalledPlugin] {
        let disk = try readRecords()
        let current = Dictionary(uniqueKeysWithValues: disk.map { ($0.id, $0) })
        if let expected, current[expected.id] != expected { throw ContentEditingError.changed }
        var merged: [InstalledPlugin] = []
        var seen = Set<UUID>()
        for record in records {
            guard seen.insert(record.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            if let previous = baseline[record.id] {
                guard let existing = current[record.id] else { continue }
                if existing != previous && record != previous && existing != record {
                    throw CocoaError(.fileWriteFileExists)
                }
                merged.append(record == previous ? existing : record)
            } else {
                // A missing indexed file is a user deletion, including one
                // observed during startup before this instance built its cache.
                if entries.contains(where: { $0.id == record.id }) && current[record.id] == nil { continue }
                merged.append(record)
            }
        }

        let directory = try resourceDirectory(create: true)
        var next: [Entry] = []
        var created: [URL] = []
        do {
            for record in merged {
                if current[record.id] == record, let entry = entries.first(where: { $0.id == record.id }) {
                    next.append(entry)
                    continue
                }
                let safeName = record.name.components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }.joined(separator: " ")
                let title = String((safeName.isEmpty ? "Plugin" : safeName).prefix(64))
                let name = "\(title)-\(record.id.uuidString)-\(UUID().uuidString.prefix(8)).json"
                let file = directory.appendingPathComponent(name)
                try coordinatedWrite(JSONEncoder().encode(record), to: file)
                created.append(file)
                next.append(Entry(id: record.id, fileName: name))
            }
            try JSONEncoder().encode(next).write(to: indexURL(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            for file in created { try? coordinatedRemove(file) }
            throw error
        }
        let retained = Set(next.map(\.fileName))
        for old in entries where !retained.contains(old.fileName) {
            try? coordinatedRemove(directory.appendingPathComponent(old.fileName))
        }
        entries = next
        baseline = Dictionary(uniqueKeysWithValues: merged.map { ($0.id, $0) })
        return merged
    }

    func reset() { entries = []; baseline = [:] }

    private func readRecords() throws -> [InstalledPlugin] {
        let directory = try resourceDirectory(create: false)
        var result: [InstalledPlugin] = []
        var ids = Set<UUID>()
        for entry in entries {
            guard entry.fileName == URL(fileURLWithPath: entry.fileName).lastPathComponent,
                  ids.insert(entry.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            let file = directory.appendingPathComponent(entry.fileName)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            if coordinatedDirectory != nil {
                let record = try JSONDecoder().decode(InstalledPlugin.self, from: Data(contentsOf: file))
                guard record.id == entry.id else { throw CocoaError(.fileReadCorruptFile) }
                result.append(record)
                continue
            }
            var coordinatedError: NSError?
            var read: Result<InstalledPlugin, Error>?
            NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinatedError) { url in
                read = Result { try JSONDecoder().decode(InstalledPlugin.self, from: Data(contentsOf: url)) }
            }
            if let coordinatedError { throw coordinatedError }
            guard let read else { throw CocoaError(.fileReadUnknown) }
            let record = try read.get()
            guard record.id == entry.id else { throw CocoaError(.fileReadCorruptFile) }
            result.append(record)
        }
        return result
    }

    private func coordinatedWrite(_ data: Data, to file: URL) throws {
        if coordinatedDirectory != nil {
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return
        }
        var coordinatedError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinatedError) { url in
            do { try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
            catch { writeError = error }
        }
        if let error = coordinatedError ?? writeError as NSError? { throw error }
    }

    private func coordinatedRemove(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        if coordinatedDirectory != nil { try FileManager.default.removeItem(at: file); return }
        var coordinatedError: NSError?
        var removeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forDeleting, error: &coordinatedError) { url in
            do { try FileManager.default.removeItem(at: url) } catch { removeError = error }
        }
        if let error = coordinatedError ?? removeError as NSError? { throw error }
    }

    private func migrateSnapshots() throws {
        let old = try supportDirectory().appendingPathComponent("PluginSnapshots", isDirectory: true)
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        let destination = try AppResourcePaths.documentsDirectory(create: true).appendingPathComponent("PluginSnapshots", isDirectory: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.moveItem(at: old, to: destination)
        } else {
            for child in try FileManager.default.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
                let target = destination.appendingPathComponent(child.lastPathComponent)
                if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.moveItem(at: child, to: target) }
            }
            try FileManager.default.removeItem(at: old)
        }
    }

    private func resourceDirectory(create: Bool) throws -> URL {
        if let coordinatedDirectory { return coordinatedDirectory }
        let directory = try AppResourcePaths.documentsDirectory(create: create).appendingPathComponent("Plugins", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    private func supportDirectory() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("TavernPocket", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func indexURL() throws -> URL { try supportDirectory().appendingPathComponent("plugins-index.json") }
}

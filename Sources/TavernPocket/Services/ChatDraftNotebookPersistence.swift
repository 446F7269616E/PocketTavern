import Foundation

actor ChatDraftNotebookPersistence {
    private static let maximumFileSize = 8 * 1_024 * 1_024

    nonisolated struct Snapshot: Sendable {
        var notes: [ChatDraftNote] = []
        var unreadableCount = 0
    }

    nonisolated enum Failure: LocalizedError {
        case changed
        case unavailable

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "草稿已在其他位置更改或删除，请返回列表刷新后重试。")
            case .unavailable: String(localized: "草稿本暂时不可用，请稍后重试。")
            }
        }
    }

    private var epoch: UUID

    init(epoch: UUID) { self.epoch = epoch }

    func revoke(to epoch: UUID) { self.epoch = epoch }

    func resolve(_ note: ChatDraftNote) throws -> ChatDraftNote {
        let file = try directoryURL(create: false).appendingPathComponent("\(note.id.uuidString).json")
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.changed }
        let current = try coordinatedRead(file) { try Self.readNote(at: $0) }
        guard current.id == note.id else { throw Failure.changed }
        return current
    }

    func load() throws -> Snapshot {
        let directory = try directoryURL(create: false)
        guard FileManager.default.fileExists(atPath: directory.path) else { return Snapshot() }
        let files: [URL] = try coordinatedRead(directory) { url in
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        }
        var snapshot = Snapshot()
        for file in files where file.pathExtension.lowercased() == "json" {
            do {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                let note = try coordinatedRead(file) { try Self.readNote(at: $0) }
                guard note.id == id else { throw CocoaError(.fileReadCorruptFile) }
                snapshot.notes.append(note)
            } catch {
                if FileManager.default.fileExists(atPath: file.path) { snapshot.unreadableCount += 1 }
            }
        }
        snapshot.notes.sort(by: ChatDraftNote.listOrder)
        return snapshot
    }

    func save(_ note: ChatDraftNote, replacing original: ChatDraftNote?, epoch: UUID) throws {
        guard self.epoch == epoch else { throw Failure.unavailable }
        try Task.checkCancellation()
        let file = try directoryURL(create: original == nil).appendingPathComponent("\(note.id.uuidString).json")
        try coordinatedWrite(file, options: original == nil ? [] : .forReplacing) { url in
            let exists = FileManager.default.fileExists(atPath: url.path)
            if let original {
                guard exists, try Self.readNote(at: url) == original else { throw Failure.changed }
            } else if exists {
                throw Failure.changed
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(note)
            guard data.count <= Self.maximumFileSize else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func delete(_ note: ChatDraftNote, epoch: UUID) throws {
        guard self.epoch == epoch else { throw Failure.unavailable }
        try Task.checkCancellation()
        let file = try directoryURL(create: false).appendingPathComponent("\(note.id.uuidString).json")
        let documents = try AppResourcePaths.documentsDirectory(create: false)
        let title = note.title ?? String(note.content.prefix(80))
        let item = RecycleBinItem(resourceID: note.id, kind: .notes, title: title)
        try coordinatedWrite(file, options: .forMoving) { url in
            guard FileManager.default.fileExists(atPath: url.path), try Self.readNote(at: url) == note else { throw Failure.changed }
            try RecycleBinFiles.store(item, at: documents) { try FileManager.default.moveItem(at: url, to: $0) }
        }
    }

    func restoreFromRecycleBin(_ item: RecycleBinItem, epoch: UUID) throws -> ChatDraftNote {
        guard self.epoch == epoch, item.kind == .notes else { throw Failure.unavailable }
        let documents = try AppResourcePaths.documentsDirectory(create: false)
        let source = try RecycleBinFiles.check(item, at: documents)
        let note = try Self.readNote(at: source)
        guard note.id == item.resourceID else { throw Failure.changed }
        let destination = try directoryURL(create: true).appendingPathComponent("\(note.id.uuidString).json")
        try coordinatedWrite(destination, options: .forReplacing) { url in
            guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure.changed }
            try FileManager.default.moveItem(at: source, to: url)
        }
        try? RecycleBinFiles.removeFolder(item, at: documents)
        return note
    }

    private func directoryURL(create: Bool) throws -> URL {
        let directory = try AppResourcePaths.documentsDirectory(create: create).appendingPathComponent("Drafts", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    static func readNote(at file: URL) throws -> ChatDraftNote {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? Int.max) <= maximumFileSize else { throw CocoaError(.fileReadCorruptFile) }
        let note = try JSONDecoder().decode(ChatDraftNote.self, from: Data(contentsOf: file))
        guard note.content.count <= 1_048_576, !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return note
    }

    private func coordinatedRead<T>(_ url: URL, action: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            result = Result { try action(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Failure.unavailable }
        return try result.get()
    }

    private func coordinatedWrite(_ url: URL, options: NSFileCoordinator.WritingOptions, action: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in
            result = Result { try action(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Failure.unavailable }
        try result.get()
    }
}

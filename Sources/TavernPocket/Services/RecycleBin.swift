import Foundation

nonisolated enum RecycledResourceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case conversations = "Chats"
    case characters = "Characters"
    case presets = "Presets"
    case worldBooks = "World Books"
    case personas = "Personas"
    case characterDrafts = "Character Drafts"
    case notes = "Drafts"
    case plugins = "Plugins"
    case background = "Backgrounds"

    var id: Self { self }

    var title: String {
        switch self {
        case .conversations: String(localized: "聊天")
        case .characters: String(localized: "角色卡")
        case .presets: String(localized: "预设")
        case .worldBooks: String(localized: "世界书")
        case .personas: String(localized: "人设卡")
        case .characterDrafts: String(localized: "角色草稿")
        case .notes: String(localized: "草稿本")
        case .plugins: String(localized: "插件")
        case .background: String(localized: "背景图片")
        }
    }
}

nonisolated struct RecycleBinItem: Codable, Identifiable, Equatable, Sendable {
    let resourceID: UUID
    let kind: RecycledResourceKind
    let title: String
    var deletedAt = Date.now
    var backgroundBlur: Double?

    var id: String { "\(kind.rawValue)/\(resourceID.uuidString)" }
    var path: String { "Recycle Bin/\(id)" }
    var infoPath: String { "\(path)/info.json" }
    var contentPath: String { "\(path)/resource.\(kind == .background ? "jpg" : "json")" }
}

nonisolated struct RecycleBinSnapshot: Sendable {
    var items: [RecycleBinItem] = []
    var bytes: Int64 = 0
}

nonisolated enum RecycleBinFiles {
    static func check(_ item: RecycleBinItem, at documents: URL) throws -> URL {
        guard try self.item(kind: item.kind, id: item.resourceID, at: documents) == item else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return documents.appendingPathComponent(item.contentPath)
    }

    static func item(kind: RecycledResourceKind, id: UUID, at documents: URL) throws -> RecycleBinItem? {
        let reference = RecycleBinItem(resourceID: id, kind: kind, title: "")
        try validateDirectories(for: reference, at: documents)
        let info = documents.appendingPathComponent(reference.infoPath)
        let content = documents.appendingPathComponent(reference.contentPath)
        guard isRegularFile(info), isRegularFile(content) else { return nil }
        let item = try JSONDecoder().decode(RecycleBinItem.self, from: Data(contentsOf: info))
        guard item.kind == kind, item.resourceID == id else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }

    static func store(_ item: RecycleBinItem, at documents: URL, writeContent: (URL) throws -> Void) throws {
        try validateDirectories(for: item, at: documents)
        let directory = documents.appendingPathComponent(item.path, isDirectory: true)
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: directory.path) {
            let content = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard content.allSatisfy({ $0 == "info.json" || $0 == "Snapshot" }) else { throw CocoaError(.fileWriteFileExists) }
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try JSONEncoder().encode(item).write(to: documents.appendingPathComponent(item.infoPath),
                                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try writeContent(documents.appendingPathComponent(item.contentPath))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func removeFolder(_ item: RecycleBinItem, at documents: URL) throws {
        try FileManager.default.removeItem(at: documents.appendingPathComponent(item.path, isDirectory: true))
    }

    static func validateDirectories(for item: RecycleBinItem, at documents: URL) throws {
        let root = documents.appendingPathComponent("Recycle Bin", isDirectory: true)
        let kind = root.appendingPathComponent(item.kind.rawValue, isDirectory: true)
        try validateDirectory(root)
        try validateDirectory(kind)
        try validateDirectory(kind.appendingPathComponent(item.resourceID.uuidString, isDirectory: true))
    }

    static func snapshot(at documents: URL) throws -> RecycleBinSnapshot {
        var snapshot = RecycleBinSnapshot()
        let root = documents.appendingPathComponent("Recycle Bin", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return snapshot }
        try validateDirectory(root)
        for kind in RecycledResourceKind.allCases {
            let folder = root.appendingPathComponent(kind.rawValue, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            try validateDirectory(folder)
            let directories = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            for directory in directories {
                guard let id = UUID(uuidString: directory.lastPathComponent),
                      let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                guard let item = try? Self.item(kind: kind, id: id, at: documents) else { continue }
                snapshot.items.append(item)
            }
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        if let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in files {
                guard let values = try? file.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                snapshot.bytes += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            }
        }
        snapshot.items.sort { $0.deletedAt != $1.deletedAt ? $0.deletedAt > $1.deletedAt : $0.id < $1.id }
        return snapshot
    }

    static func clear(at documents: URL) throws -> [UUID] {
        let directory = documents.appendingPathComponent("Recycle Bin", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let chats = directory.appendingPathComponent(RecycledResourceKind.conversations.rawValue, isDirectory: true)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: chats.path))?.compactMap(UUID.init(uuidString:)) ?? []
        try FileManager.default.removeItem(at: directory)
        return ids
    }

    private static func isRegularFile(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func validateDirectory(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
    }
}

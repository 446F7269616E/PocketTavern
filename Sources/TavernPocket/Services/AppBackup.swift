import CryptoKit
import Foundation

nonisolated struct BackupPreferences: Codable, Sendable {
    var showWelcome = false
    var showSetup = false

    @MainActor static func current() -> Self {
        #if POCKET_TAVERN_APP_STORE
        Self()
        #else
        Self(showWelcome: AppLaunchPreferences.requestsWelcomeReplay,
             showSetup: UserDefaults.standard.bool(forKey: AppLaunchPreferences.alwaysShowChatSetupKey))
        #endif
    }

    @MainActor func apply() {
        #if !POCKET_TAVERN_APP_STORE
        UserDefaults.standard.set(showWelcome, forKey: AppLaunchPreferences.showWelcomeOnLaunchKey)
        UserDefaults.standard.set(showSetup, forKey: AppLaunchPreferences.alwaysShowChatSetupKey)
        #endif
    }
}

nonisolated struct BackupFolders: Sendable {
    static let documentRoots = Set(StoredResourceKind.allCases.map(\.rawValue) +
        ["Plugins", "PluginSnapshots", "Drafts", "Backgrounds", "Recycle Bin"])

    let documents: URL
    let support: URL

    static func live() throws -> Self {
        try Self(documents: AppResourcePaths.documentsDirectory(), support: AppResourcePaths.supportDirectory())
    }

    init(documents: URL, support: URL) {
        self.documents = documents
        self.support = support
    }

    init(in root: URL) throws {
        self.init(documents: root.appendingPathComponent("Documents", isDirectory: true),
                  support: root.appendingPathComponent("Support", isDirectory: true))
        for directory in [documents, support] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}

actor AppBackup {
    private struct Entry: Codable {
        let path: String
        let size: UInt64
    }

    private struct Manifest: Codable {
        let preferences: BackupPreferences
        let files: [Entry]
    }

    struct Prepared: Sendable {
        let root: URL
        let folders: BackupFolders
        let preferences: BackupPreferences
        let writer: StatePersistence
        let loaded: LoadedAppState
        let drafts: [String: String]
    }

    private let magic = Data("PocketTavernBackup/1\n".utf8)
    private let maximumManifest = 32 * 1024 * 1024
    private let privateFiles = ["state.json", "ComposerDrafts.json", "plugins-index.json"]
    private let manager = FileManager.default

    func export(preferences: BackupPreferences, progress: Progress) throws -> URL {
        let folders = try BackupFolders.live()
        let name = "PocketTavern-\(Int(Date.now.timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).zip"
        let url = manager.temporaryDirectory.appendingPathComponent(name)
        do {
            try coordinatedRead(folders.documents) { documents in
                let source = BackupFolders(documents: documents, support: folders.support)
                let entries = try inventory(source, progress: progress)
                let header = try JSONEncoder().encode(Manifest(preferences: preferences, files: entries))
                guard header.count <= maximumManifest else { throw CocoaError(.fileReadTooLarge) }
                var prefix = magic
                withUnsafeBytes(of: UInt64(header.count).bigEndian) { prefix.append(contentsOf: $0) }
                prefix.append(header)
                let size = try entries.reduce(UInt64(prefix.count + SHA256.Digest.byteCount)) { total, entry in
                    guard entry.size <= UInt64(Int64.max) - total else { throw CocoaError(.fileReadTooLarge) }
                    return total + entry.size
                }
                let output = try createFile(url)
                defer { try? output.close() }
                try BackupZIP.write(to: output, size: size, progress: progress) { write in
                    var hash = SHA256()
                    try write(prefix)
                    hash.update(data: prefix)
                    for entry in entries {
                        if progress.isCancelled { throw CancellationError() }
                        let input = try FileHandle(forReadingFrom: resolve(entry.path, in: source))
                        defer { try? input.close() }
                        try transfer(entry.size, from: input, hash: &hash, write: write)
                        guard try input.read(upToCount: 1)?.isEmpty != false else { throw CocoaError(.fileReadCorruptFile) }
                    }
                    try write(Data(hash.finalize()))
                }
            }
            if progress.isCancelled { throw CancellationError() }
            return url
        } catch {
            try? manager.removeItem(at: url)
            throw error
        }
    }

    func prepare(_ url: URL) async throws -> Prepared {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let folders = try BackupFolders(in: root)
            let preferences = try coordinatedRead(url) { location in
                guard url.pathExtension.lowercased() == "zip" else { return try unpack(location, into: folders) }
                let member = root.appendingPathComponent("PocketTavern.ptbackup")
                defer { try? manager.removeItem(at: member) }
                try BackupZIP.extract(from: location, to: member)
                return try unpack(member, into: folders)
            }
            try Task.checkCancellation()
            let writer = StatePersistence()
            let loaded = try writer.prepareRestore(documents: folders.documents, support: folders.support)
            let drafts = try ChatDraftPersistence.read(from: folders.support.appendingPathComponent("ComposerDrafts.json"))
            try await PluginResourcePersistence.validateBackup(folders)
            _ = try RecycleBinFiles.snapshot(at: folders.documents)
            let notes = folders.documents.appendingPathComponent("Drafts")
            if manager.fileExists(atPath: notes.path) {
                for file in try manager.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil)
                    where file.pathExtension.lowercased() == "json" {
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                    guard try ChatDraftNotebookPersistence.readNote(at: file).id == id else { throw CocoaError(.fileReadCorruptFile) }
                }
            }
            return Prepared(root: root, folders: folders, preferences: preferences,
                            writer: writer, loaded: loaded, drafts: drafts)
        } catch {
            try? manager.removeItem(at: root)
            throw error
        }
    }

    private func inventory(_ source: BackupFolders, progress: Progress) throws -> [Entry] {
        var files: [Entry] = []
        func append(_ file: URL, path: String) throws {
            try Task.checkCancellation()
            if progress.isCancelled { throw CancellationError() }
            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            if values.isDirectory == true {
                for child in try manager.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    try append(child, path: path + "/" + child.lastPathComponent)
                }
            } else {
                guard values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if try BackupZIP.isLocalBackup(file) { return }
                files.append(Entry(path: path, size: UInt64(size)))
            }
        }
        for name in privateFiles {
            let url = source.support.appendingPathComponent(name)
            if name == "state.json" || manager.fileExists(atPath: url.path) { try append(url, path: name) }
        }
        for folder in BackupFolders.documentRoots {
            let url = source.documents.appendingPathComponent(folder)
            if manager.fileExists(atPath: url.path) { try append(url, path: folder) }
        }
        return files
    }

    private func resolve(_ path: String, in folders: BackupFolders) throws -> URL {
        if privateFiles.contains(path) { return folders.support.appendingPathComponent(path) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, BackupFolders.documentRoots.contains(String(parts[0])), !path.utf8.contains(0),
              !path.lowercased().hasSuffix(".ptbackup"),
              !path.contains("\\"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return folders.documents.appendingPathComponent(path)
    }

    private func unpack(_ url: URL, into folders: BackupFolders) throws -> BackupPreferences {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let corrupt = CocoaError(.fileReadCorruptFile)
        var hash = SHA256()
        func read(_ count: Int) throws -> Data {
            guard let data = try input.read(upToCount: count), data.count == count else { throw corrupt }
            hash.update(data: data)
            return data
        }
        guard try read(magic.count) == magic else { throw corrupt }
        let size = try read(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard size > 0, size <= maximumManifest else { throw corrupt }
        let manifest = try JSONDecoder().decode(Manifest.self, from: read(Int(size)))
        let offset = try input.offset()
        guard length >= offset + 32 else { throw corrupt }
        var remaining = length - offset - 32
        for entry in manifest.files {
            try Task.checkCancellation()
            guard entry.size <= remaining else { throw corrupt }
            remaining -= entry.size
            let destination = try resolve(entry.path, in: folders)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let output = try createFile(destination)
            defer { try? output.close() }
            try transfer(entry.size, from: input, hash: &hash) { try output.write(contentsOf: $0) }
        }
        guard remaining == 0, try input.read(upToCount: 32) == Data(hash.finalize()) else { throw corrupt }
        return manifest.preferences
    }

    private func createFile(_ url: URL) throws -> FileHandle {
        try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        return try FileHandle(forWritingTo: url)
    }

    private func transfer(_ size: UInt64, from input: FileHandle, hash: inout SHA256, write: (Data) throws -> Void) throws {
        var remaining = size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try input.read(upToCount: Int(min(remaining, 1024 * 1024))), !bytes.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            hash.update(data: bytes)
            try write(bytes)
            remaining -= UInt64(bytes.count)
        }
    }

    private func coordinatedRead<T>(_ url: URL, body: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { location in
            result = Result { try body(location) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}

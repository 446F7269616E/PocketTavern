import Foundation

/// A single directory rename commits both roots. Until then each moved
/// original is independently recoverable, including on the next launch.
nonisolated struct BackupInstallation: Sendable {
    private let pending: URL
    private let committed: URL
    private var manager: FileManager { .default }

    init() throws {
        let parent = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        pending = parent.appendingPathComponent("TavernPocket-Importing", isDirectory: true)
        committed = parent.appendingPathComponent("TavernPocket-Imported", isDirectory: true)
    }

    @MainActor static func recoverAtLaunch() -> String? {
        do {
            let transaction = try Self()
            if transaction.manager.fileExists(atPath: transaction.pending.path) {
                try transaction.rollback(to: BackupFolders.live())
            }
            if transaction.manager.fileExists(atPath: transaction.committed.path) {
                let info = transaction.committed.appendingPathComponent("preferences.json")
                if transaction.manager.fileExists(atPath: info.path) {
                    let preferences = try JSONDecoder().decode(BackupPreferences.self, from: Data(contentsOf: info))
                    preferences.apply()
                    ModelServiceConsent.shared.reset()
                    ExternalServiceConsent.reset()
                    PluginManager.resetExecutionApprovals()
                    StatePersistence().saveSelection(nil)
                }
                try transaction.finish()
            }
            return nil
        } catch { return error.localizedDescription }
    }

    func install(_ prepared: AppBackup.Prepared) throws {
        let live = try BackupFolders.live()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: live.documents, options: .forReplacing,
                                       writingItemAt: live.support, options: .forReplacing,
                                       error: &coordinationError) { documents, support in
            result = Result {
                let target = BackupFolders(documents: documents, support: support)
                try preserveLocalFiles(from: documents, in: prepared.folders.documents)
                try manager.createDirectory(at: pending, withIntermediateDirectories: false)
                do {
                    var directory = pending
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try directory.setResourceValues(values)
                    try JSONEncoder().encode(prepared.preferences).write(to: pending.appendingPathComponent("preferences.json"))
                    try manager.moveItem(at: documents, to: pending.appendingPathComponent("Documents"))
                    try manager.moveItem(at: support, to: pending.appendingPathComponent("Support"))
                    try manager.moveItem(at: prepared.folders.documents, to: documents)
                    try manager.moveItem(at: prepared.folders.support, to: support)
                    try manager.moveItem(at: pending, to: committed)
                } catch {
                    try rollback(to: target)
                    throw error
                }
            }
        }
        guard let result else { throw coordinationError ?? CocoaError(.fileWriteUnknown) as NSError }
        try result.get()
    }

    private func preserveLocalFiles(from documents: URL, in replacement: URL) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func copyBackups(_ folder: URL, into target: URL) throws {
            for file in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let values = try file.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { continue }
                let destination = target.appendingPathComponent(file.lastPathComponent)
                if values.isDirectory == true {
                    try copyBackups(file, into: destination)
                } else if values.isRegularFile == true, try BackupZIP.isLocalBackup(file) {
                    try manager.createDirectory(at: target, withIntermediateDirectories: true)
                    try manager.copyItem(at: file, to: destination)
                }
            }
        }
        for item in try manager.contentsOfDirectory(at: documents, includingPropertiesForKeys: Array(keys)) {
            let destination = replacement.appendingPathComponent(item.lastPathComponent)
            if BackupFolders.documentRoots.contains(item.lastPathComponent) {
                let values = try item.resourceValues(forKeys: keys)
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try copyBackups(item, into: destination)
            } else {
                try manager.copyItem(at: item, to: destination)
            }
        }
    }

    private func rollback(to live: BackupFolders) throws {
        for (name, target) in [("Documents", live.documents), ("Support", live.support)] {
            let previous = pending.appendingPathComponent(name)
            guard manager.fileExists(atPath: previous.path) else { continue }
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.moveItem(at: previous, to: target)
        }
        try manager.removeItem(at: pending)
    }

    func finish() throws {
        let info = committed.appendingPathComponent("preferences.json")
        if manager.fileExists(atPath: info.path) { try manager.removeItem(at: info) }
        try manager.removeItem(at: committed)
    }
}

extension AppBackup {
    func install(_ prepared: Prepared) throws -> BackupInstallation {
        let transaction = try BackupInstallation()
        try transaction.install(prepared)
        return transaction
    }

    func finish(_ transaction: BackupInstallation) throws {
        try transaction.finish()
    }

    func discard(_ prepared: Prepared) {
        try? FileManager.default.removeItem(at: prepared.root)
    }
}

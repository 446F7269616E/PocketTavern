import Foundation
import CryptoKit

nonisolated enum StoredResourceKind: String, Codable, CaseIterable, Sendable {
    case conversations = "Chats", characters = "Characters", presets = "Presets"
    case worldBooks = "World Books", personas = "Personas", theme = "Themes"
    case characterDrafts = "Character Drafts"
}

nonisolated struct StoredResourceID: Hashable, Codable, Sendable {
    let kind: StoredResourceKind
    let id: UUID
}

nonisolated struct RemovedResources: Sendable {
    var values: Set<StoredResourceID> = []
    var isEmpty: Bool { values.isEmpty }

    func ids(_ kind: StoredResourceKind) -> Set<UUID> {
        Set(values.lazy.filter { $0.kind == kind }.map(\.id))
    }

    @discardableResult
    func apply(to state: inout AppState) -> Set<UUID> {
        guard !isEmpty else { return [] }
        let characters = ids(.characters)
        let characterDrafts = ids(.characterDrafts)
        let presets = ids(.presets)
        let conversations = ids(.conversations).union(state.conversations.filter {
            $0.characterID.map(characters.contains) ?? false
        }.map(\.id))
        state.characters.removeAll { characters.contains($0.id) }
        state.characterDrafts.removeAll { characterDrafts.contains($0.id) }
        state.presets.removeAll { presets.contains($0.id) }
        state.worldBooks.removeAll { ids(.worldBooks).contains($0.id) }
        state.personas.removeAll { ids(.personas).contains($0.id) }
        state.conversations.removeAll { conversations.contains($0.id) }
        if state.selectedCharacterID.map(characters.contains) == true { state.selectedCharacterID = nil }
        if state.selectedPresetID.map(presets.contains) == true { state.selectedPresetID = nil }
        if state.selectedPersonaID.map(ids(.personas).contains) == true { state.selectedPersonaID = nil }
        state.selectedWorldBookIDs.subtract(ids(.worldBooks))
        if state.selectedConversationID.map(conversations.contains) == true { state.selectedConversationID = nil }
        state.pendingHelperGenerationVariables = state.pendingHelperGenerationVariables.filter { !conversations.contains($0.value.conversationID) }
        if !ids(.theme).isEmpty { state.importedTheme = nil }
        let prefixes = characters.map { "character:\($0.uuidString)" } + presets.map { "preset:\($0.uuidString)" }
        state.regexEnabledOverrides = state.regexEnabledOverrides.filter { key, _ in !prefixes.contains { key.hasPrefix($0 + ":") } }
        state.scriptEnabledOverrides = state.scriptEnabledOverrides.filter { key, _ in !prefixes.contains { key.hasPrefix($0 + ":") } }
        state.hiddenScriptIDs = state.hiddenScriptIDs.filter { key in !prefixes.contains { key.hasPrefix($0 + ":") } }
        state.helperVariables = state.helperVariables.filter { key, _ in
            !prefixes.contains { key == $0 || key.hasPrefix("script:" + $0 + ":") }
        }
        state.greetingResetCharacterIDs?.subtract(characters)
        return conversations
    }
}

nonisolated struct StatePersistenceResult: Sendable {
    var removed = RemovedResources()
    var conversationBytes: [UUID: Int64] = [:]
}

nonisolated struct LoadedAppState: Sendable {
    var state: AppState
    var storage: StatePersistenceResult
}

/// The serial writer owns its resource index and deletion tombstones. Documents
/// are authoritative; state.json contains preferences and their private index.
nonisolated final class StatePersistence: @unchecked Sendable {
    private struct Record: Codable, Sendable {
        let resource: StoredResourceID
        let path: String
        let digest: String
    }
    private struct Archive: Codable {
        let resourceFormatVersion: Int
        let transactionID: UUID
        var state: AppState
        let resources: [Record]
    }
    private struct Probe: Decodable { let resourceFormatVersion: Int? }
    private struct Document<Value: Codable>: Codable {
        let resourceFormatVersion: Int
        let value: Value
        init(_ value: Value) { resourceFormatVersion = 1; self.value = value }
    }
    private struct Journal: Codable {
        struct Entry: Codable { let path: String; let backup: String? }
        let id: UUID
        let entries: [Entry]
    }
    private struct Candidate {
        let record: Record
        let value: any Equatable & Sendable
        let data: Data?
        var resource: StoredResourceID { record.resource }
        var path: String { record.path }
    }
    private let writer = DispatchQueue(label: "PocketTavern.state-writer", qos: .userInitiated)
    private let selectionKey = "TavernPocket.selectedConversationID"
    private var records: [Record] = []
    // Owned by the serial writer. Share model storage with the last successful
    // transaction instead of retaining a second library of encoded documents.
    private var committedValues: [StoredResourceID: any Equatable & Sendable] = [:]
    private var tombstones: Set<StoredResourceID> = []
    private let themeID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    func prepareRestore(documents: URL, support: URL) throws -> LoadedAppState {
        try writer.sync {
            let url = support.appendingPathComponent("state.json")
            var archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
            guard archive.resourceFormatVersion == 1,
                  Set(archive.resources.map(\.resource)).count == archive.resources.count,
                  Set(archive.resources.map(\.path)).count == archive.resources.count,
                  Set(archive.state.profiles.map(\.id)).count == archive.state.profiles.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            archive.state.pendingHelperGenerationVariables = [:]
            archive.state.runtimeSettings?.allowExternalResources = false
            archive.state.runtimeSettings?.hasExternalResourceDecision = false
            var state = archive.state
            records = try loadDocuments(into: &state, at: documents, indexed: archive.resources)
            guard tombstones.isEmpty,
                  Set(state.characters.map(\.id)).isDisjoint(with: state.characterDrafts.map(\.id)),
                  state.conversations.allSatisfy({ Set($0.messages.map(\.id)).count == $0.messages.count }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let updated = Archive(resourceFormatVersion: 1, transactionID: UUID(), state: archive.state, resources: records)
            try JSONEncoder().encode(updated).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return LoadedAppState(state: state, storage: .init(conversationBytes: try conversationSizes(at: documents)))
        }
    }

    func load() throws -> LoadedAppState? {
        try writer.sync {
            let documents = try AppResourcePaths.documentsDirectory()
            let stateURL = try self.stateURL()
            return try coordinated(documents: documents, state: stateURL) { root, stateURL in
                try recoverTransaction(documents: root, stateURL: stateURL)
                guard FileManager.default.fileExists(atPath: stateURL.path) else {
                    var state = AppState()
                    let restored = try loadDocuments(into: &state, at: root, indexed: [])
                    guard !restored.isEmpty else { return nil }
                    records = restored
                    let result = try writeInside(state, documents: root, stateURL: stateURL)
                    return LoadedAppState(state: state, storage: result)
                }
                let data = try Data(contentsOf: stateURL)
                let probe = try JSONDecoder().decode(Probe.self, from: data)
                var state: AppState
                if let version = probe.resourceFormatVersion {
                    guard version == 1 else { throw CocoaError(.fileReadUnknown) }
                    let archive = try JSONDecoder().decode(Archive.self, from: data)
                    state = archive.state
                    records = try loadDocuments(into: &state, at: root, indexed: archive.resources)
                    if !tombstones.isEmpty { _ = try writeInside(state, documents: root, stateURL: stateURL) }
                } else {
                    state = try JSONDecoder().decode(AppState.self, from: data)
                    records = []
                    committedValues.removeAll()
                    _ = try writeInside(state, documents: root, stateURL: stateURL)
                }
                applySelection(to: &state)
                return LoadedAppState(state: state, storage: .init(conversationBytes: (try? conversationSizes(at: root)) ?? [:]))
            }
        }
    }

    func save(_ state: AppState, requiringResource resource: StoredResourceID? = nil) throws -> StatePersistenceResult {
        try writer.sync { try write(state, requiringResource: resource) }
    }

    func moveToRecycleBin(_ items: [RecycleBinItem], from previous: AppState, saving next: AppState) throws -> StatePersistenceResult {
        try writer.sync {
            try withDocuments { root, stateURL in
                let sources = try Dictionary(uniqueKeysWithValues: items.map { item in
                    (try storedID(for: item), item)
                })
                let files = try candidates(for: previous, only: Set(sources.keys))
                guard files.count == sources.count else { throw ContentEditingError.unavailable }
                let indexed = Dictionary(uniqueKeysWithValues: records.map { ($0.resource, $0) })
                var changes: [String: Data?] = [:]
                for file in files {
                    guard let item = sources[file.resource], let content = file.data else { throw ContentEditingError.unavailable }
                    try RecycleBinFiles.validateDirectories(for: item, at: root)
                    if let record = indexed[file.resource] {
                        let data = try Data(contentsOf: root.appendingPathComponent(record.path))
                        guard Self.digest(data) == record.digest else { throw ContentEditingError.changed }
                    }
                    guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(item.contentPath).path) else {
                        throw ContentEditingError.changed
                    }
                    changes[item.infoPath] = .some(try JSONEncoder().encode(item))
                    changes[item.contentPath] = .some(content)
                }
                return try writeInside(next, documents: root, stateURL: stateURL, extraChanges: changes)
            }
        }
    }

    func restoreFromRecycleBin(_ item: RecycleBinItem, to current: AppState) throws -> LoadedAppState {
        try writer.sync {
            try withDocuments { root, stateURL in
                var state = current
                if item.kind == .background {
                    return try restoreBackground(item, to: state, documents: root, stateURL: stateURL)
                }
                let resource = try storedID(for: item)
                let data = try Data(contentsOf: RecycleBinFiles.check(item, at: root))
                var restored: [RecycleBinItem] = [item]
                if resource.kind == .conversations {
                    let chat = try decodeDocument(Conversation.self, data: data)
                    if let characterID = chat.characterID,
                       !state.characters.contains(where: { $0.id == characterID }) || missingResources(at: root).contains(.init(kind: .characters, id: characterID)) {
                        guard let card = try RecycleBinFiles.item(kind: .characters, id: characterID, at: root) else {
                            throw ContentEditingError.invalid(String(localized: "找不到此聊天对应的角色卡。"))
                        }
                        let content = try Data(contentsOf: RecycleBinFiles.check(card, at: root))
                        try restoreDocument(content, resource: storedID(for: card), at: root, into: &state)
                        restored.append(card)
                    }
                }
                try restoreDocument(data, resource: resource, at: root, into: &state)
                var changes: [String: Data?] = [:]
                for item in restored {
                    changes[item.infoPath] = .some(nil)
                    changes[item.contentPath] = .some(nil)
                }
                let oldTombstones = tombstones
                tombstones.subtract(try restored.map(storedID))
                do {
                    let result = try writeInside(state, documents: root, stateURL: stateURL, extraChanges: changes)
                    for item in restored { try? RecycleBinFiles.removeFolder(item, at: root) }
                    return LoadedAppState(state: state, storage: result)
                } catch {
                    tombstones = oldTombstones
                    throw error
                }
            }
        }
    }

    func recycleBackground(_ background: ChatBackgroundSettings, saving state: AppState) throws -> StatePersistenceResult {
        try writer.sync {
            try withDocuments { root, stateURL in
                let path = "Backgrounds/\(background.imageID.uuidString).jpg"
                let source = root.appendingPathComponent(path)
                guard FileManager.default.fileExists(atPath: source.path) else {
                    return try writeInside(state, documents: root, stateURL: stateURL)
                }
                let item = RecycleBinItem(resourceID: background.imageID, kind: .background,
                                          title: String(localized: "背景图片"), backgroundBlur: background.resolvedBlur)
                try RecycleBinFiles.validateDirectories(for: item, at: root)
                guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(item.contentPath).path) else {
                    throw ContentEditingError.changed
                }
                let changes: [String: Data?] = [path: nil, item.infoPath: try JSONEncoder().encode(item),
                                                item.contentPath: try Data(contentsOf: source)]
                return try writeInside(state, documents: root, stateURL: stateURL, extraChanges: changes)
            }
        }
    }

    private func restoreBackground(_ item: RecycleBinItem, to current: AppState, documents: URL, stateURL: URL) throws -> LoadedAppState {
        guard current.chatBackground == nil else {
            throw ContentEditingError.invalid(String(localized: "请先移除当前背景图片。"))
        }
        let source = try RecycleBinFiles.check(item, at: documents)
        let path = "Backgrounds/\(item.resourceID.uuidString).jpg"
        guard !FileManager.default.fileExists(atPath: documents.appendingPathComponent(path).path) else {
            throw ContentEditingError.changed
        }
        var state = current
        state.chatBackground = .init(imageID: item.resourceID, blur: item.backgroundBlur ?? 8)
        let changes: [String: Data?] = [item.infoPath: nil, item.contentPath: nil, path: try Data(contentsOf: source)]
        let result = try writeInside(state, documents: documents, stateURL: stateURL, extraChanges: changes)
        try? RecycleBinFiles.removeFolder(item, at: documents)
        return .init(state: state, storage: result)
    }

    func recycleBinSnapshot() async throws -> RecycleBinSnapshot {
        try await recycleBinOperation { try RecycleBinFiles.snapshot(at: $0) }
    }

    func clearRecycleBin() async throws -> [UUID] {
        try await recycleBinOperation { try RecycleBinFiles.clear(at: $0) }
    }

    private func recycleBinOperation<Value: Sendable>(_ operation: @escaping @Sendable (URL) throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            writer.async {
                continuation.resume(with: Result { try self.withDocuments { root, _ in try operation(root) } })
            }
        }
    }

    private func withDocuments<Value>(_ body: (URL, URL) throws -> Value) throws -> Value {
        let documents = try AppResourcePaths.documentsDirectory()
        return try coordinated(documents: documents, state: stateURL()) { root, stateURL in
            try recoverTransaction(documents: root, stateURL: stateURL)
            return try body(root, stateURL)
        }
    }

    private func storedID(for item: RecycleBinItem) throws -> StoredResourceID {
        guard let kind = StoredResourceKind(rawValue: item.kind.rawValue) else { throw ContentEditingError.unavailable }
        return .init(kind: kind, id: item.resourceID)
    }

    func enqueueSave(_ state: AppState, completion: @escaping @Sendable (Result<StatePersistenceResult, Error>) -> Void) {
        writer.async {
            do { completion(.success(try self.write(state))) }
            catch { completion(.failure(error)) }
        }
    }

    /// Opening a chat may fill a legacy preview or apply a different preset.
    /// Patch only the queued writer's current document, never a view snapshot.
    func enqueuePreviewSave(for chat: Conversation, completion: @escaping @Sendable (Result<Int64?, Error>) -> Void) {
        writer.async {
            completion(Result {
                try self.withDocuments { root, stateURL -> Int64? in
                    let resource = StoredResourceID(kind: .conversations, id: chat.id)
                    guard !self.tombstones.contains(resource),
                          let index = self.records.firstIndex(where: { $0.resource == resource }) else { return nil }
                    let record = self.records[index]
                    let url = root.appendingPathComponent(record.path)
                    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                    let data = try Data(contentsOf: url)
                    guard Self.digest(data) == record.digest else { throw ContentEditingError.changed }
                    var stored = try self.decodeDocument(Conversation.self, data: data)
                    guard stored.id == chat.id, stored.characterID == chat.characterID,
                          stored.previewSource == chat.previewSource, stored.listPreview != chat.listPreview else { return nil }
                    stored.listPreview = chat.listPreview
                    let updated = try JSONEncoder().encode(Document(stored))
                    let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: stateURL))
                    guard archive.resourceFormatVersion == 1 else { throw CocoaError(.fileReadUnknown) }
                    var records = self.records
                    records[index] = Record(resource: resource, path: record.path, digest: Self.digest(updated))
                    let next = Archive(resourceFormatVersion: 1, transactionID: UUID(), state: archive.state, resources: records)
                    try self.commit(changes: [record.path: updated], archive: JSONEncoder().encode(next),
                                    transactionID: next.transactionID, documents: root, stateURL: stateURL)
                    self.records = records
                    self.committedValues[resource] = stored
                    return try? self.conversationSize(at: url)
                }
            })
        }
    }

    func enqueueRefresh(completion: @escaping @Sendable (Result<StatePersistenceResult, Error>) -> Void) {
        writer.async {
            do {
                let documents = try AppResourcePaths.documentsDirectory()
                let result = try self.coordinated(documents: documents, state: self.stateURL()) { root, _ in
                    self.tombstones.formUnion(self.missingResources(at: root))
                    return StatePersistenceResult(removed: .init(values: self.tombstones),
                                                  conversationBytes: (try? self.conversationSizes(at: root)) ?? [:])
                }
                completion(.success(result))
            } catch { completion(.failure(error)) }
        }
    }

    func resetAfterErasing() {
        writer.sync { records = []; committedValues = [:]; tombstones = [] }
    }

    func finishPendingWrites() async {
        await withCheckedContinuation { continuation in
            writer.async { continuation.resume() }
        }
    }

    func saveSelection(_ id: UUID?) {
        if let id { UserDefaults.standard.set(id.uuidString, forKey: selectionKey) }
        else { UserDefaults.standard.removeObject(forKey: selectionKey) }
    }

    private func applySelection(to state: inout AppState) {
        if let selection = UserDefaults.standard.string(forKey: selectionKey).flatMap(UUID.init(uuidString:)),
           let conversation = state.conversations.first(where: { $0.id == selection }) {
            state.selectedConversationID = selection
            state.selectedCharacterID = conversation.characterID
        }
    }

    private func write(_ state: AppState, requiringResource resource: StoredResourceID? = nil) throws -> StatePersistenceResult {
        let documents = try AppResourcePaths.documentsDirectory()
        return try coordinated(documents: documents, state: stateURL()) { root, stateURL in
            try recoverTransaction(documents: root, stateURL: stateURL)
            if let resource {
                guard let record = records.first(where: { $0.resource == resource }),
                      let data = try? Data(contentsOf: root.appendingPathComponent(record.path)),
                      Self.digest(data) == record.digest else { throw ContentEditingError.changed }
            }
            return try writeInside(state, documents: root, stateURL: stateURL)
        }
    }

    private func writeInside(_ proposed: AppState, documents: URL, stateURL: URL,
                             extraChanges: [String: Data?] = [:]) throws -> StatePersistenceResult {
        tombstones.formUnion(missingResources(at: documents))
        var state = proposed
        let removed = RemovedResources(values: tombstones)
        let removedChats = removed.apply(to: &state)
        tombstones.formUnion(removedChats.map { .init(kind: .conversations, id: $0) })
        let previousByID = Dictionary(records.map { ($0.resource, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = try candidates(for: state, reusing: previousByID)
        let nextRecords = candidates.map(\.record)
        var changes = extraChanges
        for candidate in candidates {
            guard let data = candidate.data else { continue }
            let previous = previousByID[candidate.resource]
            if previous?.path == candidate.path, previous?.digest == candidate.record.digest { continue }
            if let previous, FileManager.default.fileExists(atPath: documents.appendingPathComponent(previous.path).path) {
                let existing = try Data(contentsOf: documents.appendingPathComponent(previous.path))
                guard Self.digest(existing) == previous.digest else { throw CocoaError(.fileWriteFileExists) }
            }
            changes[candidate.path] = .some(data)
        }
        let nextPaths = Set(nextRecords.map(\.path))
        for old in records where !nextPaths.contains(old.path) { changes[old.path] = .some(nil) }
        var privateState = state
        privateState.conversations = []; privateState.characters = []; privateState.presets = []
        privateState.characterDrafts = []
        privateState.worldBooks = []; privateState.personas = []; privateState.importedTheme = nil
        let transactionID = UUID()
        let archive = Archive(resourceFormatVersion: 1, transactionID: transactionID, state: privateState, resources: nextRecords)
        let archiveData = try JSONEncoder().encode(archive)
        try commit(changes: changes, archive: archiveData, transactionID: transactionID, documents: documents, stateURL: stateURL)
        records = nextRecords
        committedValues = Dictionary(candidates.map { ($0.resource, $0.value) }, uniquingKeysWith: { first, _ in first })
        saveSelection(state.selectedConversationID)
        return StatePersistenceResult(removed: .init(values: tombstones), conversationBytes: (try? conversationSizes(at: documents)) ?? [:])
    }

    private func candidates(for state: AppState, only allowed: Set<StoredResourceID>? = nil,
                            reusing previous: [StoredResourceID: Record] = [:]) throws -> [Candidate] {
        var values: [Candidate] = []
        values.reserveCapacity(allowed?.count ?? previous.count)
        let encoder = JSONEncoder()
        func append<Value: Codable & Equatable & Sendable>(_ value: Value, kind: StoredResourceKind, id: UUID, name: String) throws {
            let resource = StoredResourceID(kind: kind, id: id)
            guard allowed?.contains(resource) != false else { return }
            if let record = previous[resource], let saved = committedValues[resource] as? Value, saved == value {
                values.append(.init(record: record, value: value, data: nil))
                return
            }
            let cleaned = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0) ? Character(String($0)) : "_" }.prefix(64))
            let file = "\(cleaned.isEmpty ? kind.rawValue : cleaned)--\(id.uuidString).json"
            let data = try encoder.encode(Document(value))
            let record = Record(resource: resource, path: "\(kind.rawValue)/\(file)", digest: Self.digest(data))
            values.append(.init(record: record, value: value, data: data))
        }
        for value in state.conversations { try append(value, kind: .conversations, id: value.id, name: value.title) }
        for value in state.characters { try append(value, kind: .characters, id: value.id, name: value.name) }
        for value in state.characterDrafts { try append(value, kind: .characterDrafts, id: value.id, name: value.name) }
        for value in state.presets { try append(value, kind: .presets, id: value.id, name: value.name) }
        for value in state.worldBooks { try append(value, kind: .worldBooks, id: value.id, name: value.name) }
        for value in state.personas { try append(value, kind: .personas, id: value.id, name: value.name) }
        if let theme = state.importedTheme { try append(theme, kind: .theme, id: themeID, name: "Imported Theme") }
        return values
    }

    private func decodeDocument<Value: Codable>(_ type: Value.Type, data: Data) throws -> Value {
        let document = try JSONDecoder().decode(Document<Value>.self, from: data)
        guard document.resourceFormatVersion == 1 else { throw CocoaError(.fileReadUnknown) }
        return document.value
    }

    private func restoreDocument(_ data: Data, resource: StoredResourceID, at documents: URL, into state: inout AppState) throws {
        guard !records.contains(where: { $0.resource == resource }) else { throw ContentEditingError.changed }
        let directory = documents.appendingPathComponent(resource.kind.rawValue, isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path) {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard !files.contains(where: { $0.uppercased().hasSuffix("\(resource.id.uuidString.uppercased()).JSON") }) else {
                throw ContentEditingError.changed
            }
        }
        func validated<Value: Codable & Identifiable>(_ type: Value.Type) throws -> Value where Value.ID == UUID {
            let value = try decodeDocument(type, data: data)
            guard value.id == resource.id else { throw CocoaError(.fileReadCorruptFile) }
            return value
        }
        switch resource.kind {
        case .conversations:
            var value = try validated(Conversation.self)
            guard !state.conversations.contains(where: { $0.id == value.id }) else { throw ContentEditingError.changed }
            let titles = state.conversations.filter { $0.characterID == value.characterID }.map(\.title)
            value.title = ItemNaming.unique(value.title, existing: titles, fallback: ItemNaming.conversationBase)
            state.conversations.append(value)
        case .characters, .characterDrafts:
            var value = try validated(ImportedCharacter.self)
            guard !state.characters.contains(where: { $0.id == value.id }),
                  !state.characterDrafts.contains(where: { $0.id == value.id }) else { throw ContentEditingError.changed }
            if resource.kind == .characters {
                value.name = ItemNaming.unique(value.name, existing: state.characters.map(\.name), fallback: value.name)
                state.characters.append(value)
            } else { state.characterDrafts.append(value) }
        case .presets:
            var value = try validated(ImportedPreset.self)
            guard !state.presets.contains(where: { $0.id == value.id }) else { throw ContentEditingError.changed }
            value.name = ItemNaming.unique(value.name, existing: state.presets.map(\.name), fallback: value.name)
            state.presets.append(value)
        case .worldBooks:
            var value = try validated(ImportedWorldBook.self)
            guard !state.worldBooks.contains(where: { $0.id == value.id }) else { throw ContentEditingError.changed }
            value.name = ItemNaming.unique(value.name, existing: state.worldBooks.map(\.name), fallback: value.name)
            state.worldBooks.append(value)
        case .personas:
            var value = try validated(PlayerPersona.self)
            guard !state.personas.contains(where: { $0.id == value.id }) else { throw ContentEditingError.changed }
            value.name = ItemNaming.unique(value.name, existing: state.personas.map(\.name), fallback: value.name)
            state.personas.append(value)
        case .theme: throw ContentEditingError.unavailable
        }
    }

    private func loadDocuments(into state: inout AppState, at root: URL, indexed: [Record]) throws -> [Record] {
        var paths: [StoredResourceID: String] = [:]
        for record in indexed {
            guard validPath(record.path, kind: record.resource.kind) else { throw CocoaError(.fileReadCorruptFile) }
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(record.path).path) { paths[record.resource] = record.path }
        }
        for kind in StoredResourceKind.allCases {
            let directory = root.appendingPathComponent(kind.rawValue, isDirectory: true)
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                guard file.pathExtension == "json", file.lastPathComponent.count >= 43,
                      let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36))),
                      try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let key = StoredResourceID(kind: kind, id: id)
                let path = "\(kind.rawValue)/\(file.lastPathComponent)"
                if let previous = paths[key], previous != path { throw CocoaError(.fileReadCorruptFile) }
                paths[key] = path
            }
        }
        state.conversations = []; state.characters = []; state.presets = []
        state.characterDrafts = []
        state.worldBooks = []; state.personas = []; state.importedTheme = nil
        var loaded: [Record] = []
        var decoded: [StoredResourceID: any Equatable & Sendable] = [:]
        for (resource, path) in paths.sorted(by: { $0.value < $1.value }) {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            func decode<Value: Codable & Equatable & Sendable>(_ type: Value.Type) throws -> Value {
                let value = try decodeDocument(type, data: data)
                decoded[resource] = value
                return value
            }
            func validate(_ id: UUID) throws { if id != resource.id { throw CocoaError(.fileReadCorruptFile) } }
            switch resource.kind {
            case .conversations: let value = try decode(Conversation.self); try validate(value.id); state.conversations.append(value)
            case .characters: let value = try decode(ImportedCharacter.self); try validate(value.id); state.characters.append(value)
            case .characterDrafts: let value = try decode(ImportedCharacter.self); try validate(value.id); state.characterDrafts.append(value)
            case .presets: let value = try decode(ImportedPreset.self); try validate(value.id); state.presets.append(value)
            case .worldBooks: let value = try decode(ImportedWorldBook.self); try validate(value.id); state.worldBooks.append(value)
            case .personas: let value = try decode(PlayerPersona.self); try validate(value.id); state.personas.append(value)
            case .theme: try validate(themeID); state.importedTheme = try decode(JSONValue.self)
            }
            loaded.append(.init(resource: resource, path: path, digest: Self.digest(data)))
        }
        let absent = Set(indexed.map(\.resource)).subtracting(loaded.map(\.resource))
        let removed = RemovedResources(values: absent)
        tombstones.formUnion(absent)
        let chats = removed.apply(to: &state)
        tombstones.formUnion(chats.map { .init(kind: .conversations, id: $0) })
        committedValues = decoded
        return loaded
    }

    private func missingResources(at root: URL) -> Set<StoredResourceID> {
        Set(records.filter { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0.path).path) }.map(\.resource))
    }

    private func conversationSizes(at root: URL) throws -> [UUID: Int64] {
        var sizes: [UUID: Int64] = [:]
        for record in records where record.resource.kind == .conversations {
            let url = root.appendingPathComponent(record.path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            sizes[record.resource.id] = try conversationSize(at: url)
        }
        return sizes
    }

    private func conversationSize(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }

    private func commit(changes: [String: Data?], archive: Data, transactionID: UUID, documents: URL, stateURL: URL) throws {
        guard !changes.isEmpty else { try archive.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); return }
        let transaction = try transactionDirectory()
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: true)
        var entries: [Journal.Entry] = []
        do {
            for (index, path) in changes.keys.sorted().enumerated() {
                let source = documents.appendingPathComponent(path)
                let backup = FileManager.default.fileExists(atPath: source.path) ? "\(index).backup" : nil
                if let backup { try FileManager.default.copyItem(at: source, to: transaction.appendingPathComponent(backup)) }
                entries.append(.init(path: path, backup: backup))
            }
            let journal = Journal(id: transactionID, entries: entries)
            try JSONEncoder().encode(journal).write(to: transaction.appendingPathComponent("journal.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            for path in changes.keys.sorted() {
                let destination = documents.appendingPathComponent(path)
                if let data = changes[path] ?? nil {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                } else if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            }
            try archive.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if FileManager.default.fileExists(atPath: transaction.appendingPathComponent("journal.json").path) {
                try recoverTransaction(documents: documents, stateURL: stateURL)
            } else { try? FileManager.default.removeItem(at: transaction) }
            throw error
        }
        try? FileManager.default.removeItem(at: transaction)
    }

    private func recoverTransaction(documents: URL, stateURL: URL) throws {
        let transaction = try transactionDirectory()
        let journalURL = transaction.appendingPathComponent("journal.json")
        guard FileManager.default.fileExists(atPath: transaction.path) else { return }
        guard FileManager.default.fileExists(atPath: journalURL.path) else { try FileManager.default.removeItem(at: transaction); return }
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
        let committed = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(Archive.self, from: $0) }?.transactionID == journal.id
        if !committed {
            for entry in journal.entries {
                guard !entry.path.hasPrefix("/"), !entry.path.split(separator: "/").contains("..") else { throw CocoaError(.fileReadCorruptFile) }
                let destination = documents.appendingPathComponent(entry.path)
                if let backup = entry.backup {
                    guard !backup.contains("/") else { throw CocoaError(.fileReadCorruptFile) }
                    let data = try Data(contentsOf: transaction.appendingPathComponent(backup))
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                } else if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            }
        }
        try FileManager.default.removeItem(at: transaction)
    }

    private func coordinated<Value>(documents: URL, state: URL, _ body: (URL, URL) throws -> Value) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, Error>?
        NSFileCoordinator().coordinate(writingItemAt: documents, options: .forMerging, writingItemAt: state, options: .forReplacing, error: &coordinationError) { root, stateURL in
            result = Result { try body(root, stateURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private func validPath(_ path: String, kind: StoredResourceKind) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.count == 2 && components[0] == kind.rawValue && components[1] != ".." && path.hasSuffix(".json")
    }
    private func stateURL() throws -> URL { try AppResourcePaths.supportDirectory().appendingPathComponent("state.json") }
    private func transactionDirectory() throws -> URL { try AppResourcePaths.supportDirectory().appendingPathComponent("ResourceTransaction", isDirectory: true) }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

import Foundation
import Observation

@MainActor @Observable final class ChatDraftNotebook {
    private(set) var notes: [ChatDraftNote] = []
    private(set) var isLoading = false
    private(set) var isMutating = false
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?
    @ObservationIgnored private let persistence: ChatDraftNotebookPersistence
    @ObservationIgnored private var persistenceEpoch: UUID
    private var persistencePaused = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var mutationTask: Task<Bool, Never>?

    var canEdit: Bool { hasLoaded && !isLoading && !isMutating && !persistencePaused }

    init() {
        let epoch = UUID()
        persistenceEpoch = epoch
        persistence = ChatDraftNotebookPersistence(epoch: epoch)
    }

    func reload() async {
        if let loadTask { await loadTask.value; return }
        guard !persistencePaused, !isMutating else { return }
        isLoading = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.persistence.load()
                self.notes = snapshot.notes
                self.hasLoaded = true
                self.errorMessage = snapshot.unreadableCount == 0 ? nil : String(localized: "部分草稿无法读取，已保留原文件。")
            } catch {
                self.errorMessage = String(localized: "无法读取草稿本：\(error.localizedDescription)")
            }
        }
        loadTask = task
        await task.value
        loadTask = nil
        isLoading = false
    }

    @discardableResult
    func save(content: String, replacing original: ChatDraftNote?) async -> Bool {
        guard canEdit, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, content.count <= 1_048_576 else { return false }
        let note = original?.editing(content: content) ?? ChatDraftNote(content: content)
        return await save(note, replacing: original)
    }

    func rename(_ note: ChatDraftNote, to title: String) async {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEdit, !title.isEmpty, title != note.title else { return }
        _ = await save(note.renaming(to: title), replacing: note)
    }

    func setPinned(_ pinned: Bool, for note: ChatDraftNote) async {
        guard canEdit, note.isPinned != pinned else { return }
        _ = await save(note.settingPinned(pinned), replacing: note)
    }

    private func save(_ note: ChatDraftNote, replacing original: ChatDraftNote?) async -> Bool {
        await mutate({
            try await self.persistence.save(note, replacing: original, epoch: self.persistenceEpoch)
        }, commit: {
            self.notes.removeAll { $0.id == note.id }
            self.notes.append(note)
            self.notes.sort(by: ChatDraftNote.listOrder)
        })
    }

    @discardableResult
    func delete(_ note: ChatDraftNote) async -> Bool {
        guard canEdit else { return false }
        return await mutate({
            try await self.persistence.delete(note, epoch: self.persistenceEpoch)
        }, commit: { self.notes.removeAll { $0.id == note.id } })
    }

    func restoreFromRecycleBin(_ item: RecycleBinItem) async throws {
        if !hasLoaded { await reload() }
        guard canEdit else { throw ChatDraftNotebookPersistence.Failure.unavailable }
        let restored = await mutate({
            _ = try await self.persistence.restoreFromRecycleBin(item, epoch: self.persistenceEpoch)
        }, commit: {})
        guard restored else {
            throw ContentEditingError.invalid(errorMessage ?? ChatDraftNotebookPersistence.Failure.unavailable.localizedDescription)
        }
    }

    func resolve(_ note: ChatDraftNote) async -> ChatDraftNote? {
        guard canEdit else { return nil }
        do { return try await persistence.resolve(note) }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    private func mutate(_ action: @escaping @MainActor () async throws -> Void, commit: @escaping @MainActor () -> Void) async -> Bool {
        isMutating = true
        errorMessage = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            do {
                try await action()
            } catch {
                self.errorMessage = error.localizedDescription
                return false
            }
            commit()
            do {
                let snapshot = try await self.persistence.load()
                self.notes = snapshot.notes
                self.errorMessage = snapshot.unreadableCount == 0 ? nil : String(localized: "部分草稿无法读取，已保留原文件。")
            } catch {
                self.errorMessage = String(localized: "无法读取草稿本：\(error.localizedDescription)")
            }
            return true
        }
        mutationTask = task
        let result = await task.value
        mutationTask = nil
        isMutating = false
        return result
    }

    func flush() async {
        await loadTask?.value
        _ = await mutationTask?.value
    }

    func suspendPersistence() async {
        persistencePaused = true
        await flush()
        persistenceEpoch = UUID()
        await persistence.revoke(to: persistenceEpoch)
    }

    func resumePersistence(erasing: Bool = false, save: Bool = true) async {
        if erasing { notes = []; hasLoaded = false; errorMessage = nil }
        persistencePaused = !save
        if save { await reload() }
    }
}

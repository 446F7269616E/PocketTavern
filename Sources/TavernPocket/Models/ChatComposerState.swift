import Foundation
import CoreGraphics
import Observation

/// Live input is isolated from chat snapshots. A small separate archive retains
/// per-conversation drafts without making keystrokes rewrite message histories.
@MainActor @Observable final class ChatComposerState {
    struct Submission {
        let conversationID: UUID
        let text: String
        fileprivate let revision: UUID
        fileprivate let id = UUID()
    }
    struct PresentationLease {
        fileprivate let conversationID: UUID
        fileprivate let ownerID: UUID
        fileprivate let sequence: UInt64
    }

    private(set) var activeConversationID: UUID?
    private var activeOwnerID: UUID?
    var draft: String { activeConversationID.map { text(for: $0) } ?? "" }
    private(set) var isFocused = false
    var isSending: Bool { activeConversationID.map { isSending(conversationID: $0) } ?? false }
    private var sendingConversationIDs: Set<UUID> = []
    private(set) var inputRect = CGRect.zero
    private(set) var formRect = CGRect.zero
    private(set) var sendButtonRect = CGRect.zero
    @ObservationIgnored private var onSend: ((Submission) -> Bool)?
    @ObservationIgnored private var dispatchingConversationIDs: Set<UUID> = []
    @ObservationIgnored private var pendingSubmissions: [UUID: UUID] = [:]
    @ObservationIgnored private var generatingConversationIDs: Set<UUID> = []
    @ObservationIgnored private var presentationSequence: UInt64 = 0
    @ObservationIgnored private var latestPresentationSequence: UInt64 = 0
    @ObservationIgnored private var listeners: [UUID: () -> Void] = [:]
    @ObservationIgnored private var revision = 0
    @ObservationIgnored var onPersistenceError: ((String) -> Void)?
    private var drafts: [String: String] = [:]
    @ObservationIgnored private var draftRevisions: [UUID: UUID] = [:]
    @ObservationIgnored private var editedDraftIDs: Set<String> = []
    @ObservationIgnored private var hasLoadedDrafts = false
    @ObservationIgnored private var persistencePaused = false
    @ObservationIgnored private var persistenceEpoch: UUID
    @ObservationIgnored private let persistence: ChatDraftPersistence
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var saveSequence: UInt64 = 0

    init() {
        let epoch = UUID()
        persistenceEpoch = epoch
        let archive = ChatDraftPersistence(epoch: epoch)
        persistence = archive
        loadTask = Task { @MainActor [weak self] in
            do {
                let saved = try await archive.load()
                guard let self, !Task.isCancelled else { return }
                for (id, text) in saved where !self.editedDraftIDs.contains(id) {
                    self.drafts[id] = text
                    if let conversationID = UUID(uuidString: id) { self.draftRevisions[conversationID] = UUID() }
                }
                self.hasLoadedDrafts = true
                self.publish()
                if !self.editedDraftIDs.isEmpty { self.scheduleSave() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.hasLoadedDrafts = true
                self.onPersistenceError?(String(localized: "无法读取输入草稿，已保留原文件：\(error.localizedDescription)"))
            }
        }
    }

    func presentationLease(conversationID: UUID, ownerID: UUID) -> PresentationLease {
        presentationSequence &+= 1
        return PresentationLease(conversationID: conversationID, ownerID: ownerID, sequence: presentationSequence)
    }

    func activate(conversationID: UUID, ownerID: UUID, lease: PresentationLease,
                  onSend: @escaping (Submission) -> Bool) {
        guard lease.conversationID == conversationID, lease.ownerID == ownerID,
              lease.sequence >= latestPresentationSequence else { return }
        latestPresentationSequence = lease.sequence
        self.onSend = onSend
        let ownerChanged = activeOwnerID != ownerID
        let conversationChanged = activeConversationID != conversationID
        activeOwnerID = ownerID
        guard ownerChanged || conversationChanged else { return }
        activeConversationID = conversationID
        // A replacement input for the same chat owns new native geometry and
        // focus. Only a refresh of the existing owner may preserve those values.
        isFocused = false
        inputRect = .zero; formRect = .zero; sendButtonRect = .zero
        publish()
    }

    func isActive(conversationID: UUID, ownerID: UUID) -> Bool {
        activeConversationID == conversationID && activeOwnerID == ownerID
    }

    func deactivate(conversationID: UUID, ownerID: UUID? = nil) {
        guard activeConversationID == conversationID,
              ownerID == nil || activeOwnerID == ownerID else { return }
        Task { @MainActor [weak self] in await self?.flushDrafts() }
        activeConversationID = nil; activeOwnerID = nil; onSend = nil
        isFocused = false
        inputRect = .zero; formRect = .zero; sendButtonRect = .zero
        publish()
    }

    func text(for conversationID: UUID) -> String {
        drafts[conversationID.uuidString] ?? ""
    }

    func setDraft(_ value: String, conversationID: UUID, ownerID: UUID) {
        guard isActive(conversationID: conversationID, ownerID: ownerID) else { return }
        updateDraft(value, conversationID: conversationID)
    }

    func setDraft(_ value: String) {
        guard let activeConversationID else { return }
        updateDraft(value, conversationID: activeConversationID)
    }

    private func updateDraft(_ value: String, conversationID: UUID) {
        let value = String(value.prefix(1_048_576))
        guard text(for: conversationID) != value else { return }
        drafts[conversationID.uuidString] = value.isEmpty ? nil : value
        draftRevisions[conversationID] = UUID()
        editedDraftIDs.insert(conversationID.uuidString)
        scheduleSave()
        publish()
    }

    func removeDraft(conversationID: UUID) {
        drafts[conversationID.uuidString] = nil
        draftRevisions[conversationID] = UUID()
        editedDraftIDs.insert(conversationID.uuidString)
        if activeConversationID == conversationID { publish() }
        scheduleSave()
    }

    func retainDraftForRecycledChat(_ conversationID: UUID) {
        draftRevisions[conversationID] = UUID()
    }

    func captureSubmission(conversationID: UUID) -> Submission? {
        guard activeConversationID == conversationID, !draft.isEmpty else { return nil }
        let revision = draftRevisions[conversationID] ?? UUID()
        draftRevisions[conversationID] = revision
        return Submission(conversationID: conversationID, text: draft, revision: revision)
    }

    func acceptSubmission(_ submission: Submission) {
        guard draftRevisions[submission.conversationID] == submission.revision,
              text(for: submission.conversationID) == submission.text else { return }
        removeDraft(conversationID: submission.conversationID)
    }

    func finishSubmission(_ submission: Submission) {
        guard pendingSubmissions.removeValue(forKey: submission.id) != nil else { return }
        updateSendingState()
    }

    private func scheduleSave() {
        guard hasLoadedDrafts, !persistencePaused else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            await self.flushDrafts()
        }
    }

    func flushDrafts() async {
        do { try await saveDrafts() }
        catch where error is CancellationError { }
        catch { onPersistenceError?(String(localized: "保存输入草稿失败：\(error.localizedDescription)")) }
    }

    func saveDrafts() async throws {
        if !hasLoadedDrafts { await loadTask?.value }
        guard hasLoadedDrafts, !persistencePaused else { return }
        saveTask?.cancel(); saveTask = nil
        saveSequence &+= 1
        try await persistence.save(drafts, epoch: persistenceEpoch, sequence: saveSequence)
    }

    func suspendPersistence() async {
        persistencePaused = true
        saveTask?.cancel(); saveTask = nil
        await loadTask?.value
        persistenceEpoch = UUID()
        await persistence.revoke(to: persistenceEpoch)
    }

    func resumePersistence(erasing: Bool = false, save: Bool = true, restoredDrafts: [String: String]? = nil) async {
        if erasing {
            drafts = restoredDrafts ?? [:]
            draftRevisions = Dictionary(drafts.keys.compactMap { UUID(uuidString: $0).map { ($0, UUID()) } },
                                        uniquingKeysWith: { first, _ in first })
            editedDraftIDs = []
            hasLoadedDrafts = true
            pendingSubmissions = [:]
            generatingConversationIDs = []
            updateSendingState()
            publish()
            await persistence.allowAfterErase()
        }
        persistencePaused = !save
        if save && restoredDrafts == nil { await flushDrafts() }
    }

    deinit { saveTask?.cancel(); loadTask?.cancel() }
    func setFocused(_ value: Bool) {
        guard isFocused != value else { return }
        isFocused = value; publish()
    }
    func isSending(conversationID: UUID) -> Bool { sendingConversationIDs.contains(conversationID) }
    func setSending(_ value: Bool, conversationID: UUID) {
        if value { generatingConversationIDs.insert(conversationID) }
        else { generatingConversationIDs.remove(conversationID) }
        updateSendingState()
    }
    private func updateSendingState() {
        let next = generatingConversationIDs.union(pendingSubmissions.values)
        guard sendingConversationIDs != next else { return }
        let changedActive = activeConversationID.map { sendingConversationIDs.contains($0) != next.contains($0) } ?? false
        sendingConversationIDs = next
        if changedActive { publish() }
    }
    func updateLayout(input: CGRect, form: CGRect, sendButton: CGRect) {
        func rounded(_ rect: CGRect) -> CGRect {
            guard !rect.isNull, !rect.isInfinite,
                  [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return .zero }
            return CGRect(x: (rect.minX * 2).rounded() / 2, y: (rect.minY * 2).rounded() / 2,
                          width: (rect.width * 2).rounded() / 2, height: (rect.height * 2).rounded() / 2)
        }
        let input = rounded(input), form = rounded(form), sendButton = rounded(sendButton)
        guard inputRect != input || formRect != form || sendButtonRect != sendButton else { return }
        inputRect = input; formRect = form; sendButtonRect = sendButton; publish()
    }
    @discardableResult func send() -> Bool {
        guard let conversationID = activeConversationID, !isSending(conversationID: conversationID),
              !dispatchingConversationIDs.contains(conversationID),
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let onSend, let submission = captureSubmission(conversationID: conversationID) else { return false }
        // A script can synchronously react to focus/draft notifications while
        // onSend is still dispatching. It must not enqueue the same turn twice.
        dispatchingConversationIDs.insert(conversationID)
        defer { dispatchingConversationIDs.remove(conversationID) }
        pendingSubmissions[submission.id] = conversationID
        updateSendingState()
        let dispatched = onSend(submission)
        if !dispatched { finishSubmission(submission) }
        return dispatched
    }
    func subscribe(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID(); listeners[id] = listener; return id
    }
    func unsubscribe(_ token: UUID) { listeners[token] = nil }
    private func publish() {
        revision &+= 1
        for listener in Array(listeners.values) { listener() }
    }
    func value(conversationID: UUID, convertRect: (CGRect) -> CGRect) -> JSONValue {
        guard activeConversationID == conversationID else { return .object(["available": .bool(false)]) }
        func rect(_ value: CGRect) -> JSONValue {
            let value = convertRect(value)
            return .object(["x": .number(Double(value.minX)), "y": .number(Double(value.minY)),
                            "width": .number(Double(value.width)), "height": .number(Double(value.height))])
        }
        return .object(["available": .bool(true), "conversationID": .string(conversationID.uuidString),
                        "revision": .number(Double(revision)), "text": .string(draft),
                        "focused": .bool(isFocused), "isSending": .bool(isSending),
                        "input": rect(inputRect), "form": rect(formRect), "sendButton": rect(sendButtonRect)])
    }
}

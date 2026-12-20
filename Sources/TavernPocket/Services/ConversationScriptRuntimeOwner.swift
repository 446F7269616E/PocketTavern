import SwiftUI
import UIKit

/// Owns source documents independently of their optional native windows.
@MainActor final class ConversationScriptRuntimeOwner {
    private final class Session {
        var ownerID = UUID()
        var visible = false
        weak var store: AppStore?
        var generationIDs: Set<UUID> = []
        var generationScripts: [TavernScript]?
        var generationPresetID: UUID?
        var identities: [ScriptRuntimeDocument.Identity?] = []
        var documents: [ScriptRuntimeDocument] = []
        var initializationFailures: [String: String] = [:]
        var startups: [String: Task<Void, Never>] = [:]
        var synchronization: Task<Void, Never>?
        var synchronizationID = UUID()
        var preparation: Task<Void, Never>?
        var eventDelivery: Task<Void, Error>?
        var eventDeliveryID = UUID()
        var eventRevision: UInt64 = 0
        var revision = UUID()
    }

    private var sessions: [UUID: Session] = [:]
    private var visibleConversationIDs: Set<UUID> = []
    private var generationHolds: [UUID: Set<UUID>] = [:]
    private var isApplicationActive = true

    func setVisible(_ visible: Bool, store: AppStore, conversationID: UUID,
                    requestedScriptID: String? = nil) {
        if visible {
            visibleConversationIDs.insert(conversationID)
            guard isApplicationActive, store.state.selectedConversationID == conversationID else {
                if let session = sessions[conversationID] {
                    session.visible = false
                    releaseIfUnused(session, conversationID: conversationID)
                }
                return
            }
            let session = sessions[conversationID] ?? Session()
            session.store = store
            session.generationIDs = generationHolds[conversationID] ?? []
            sessions[conversationID] = session
            session.visible = true
            session.synchronizationID = UUID()
            session.synchronization?.cancel()
            session.synchronization = nil
            synchronize(session, store: store, conversationID: conversationID, requestedScriptID: requestedScriptID)
        } else {
            visibleConversationIDs.remove(conversationID)
            if let session = sessions[conversationID] {
                session.visible = false
                releaseIfUnused(session, conversationID: conversationID)
            }
        }
    }

    func beginGeneration(store: AppStore, conversationID: UUID, operationID: UUID) {
        generationHolds[conversationID, default: []].insert(operationID)
        guard isApplicationActive else { return }
        let session = sessions[conversationID] ?? Session()
        session.store = store
        sessions[conversationID] = session
        session.generationIDs.insert(operationID)
        let scripts = ScriptWindowSession.availableScripts(store: store, context: .init(conversationID: conversationID))
        let presetID: UUID?
        if let operation = store.generation(for: conversationID) { presetID = operation.presetID }
        else { presetID = store.preset(for: conversationID)?.id }
        session.generationScripts = scripts
        session.generationPresetID = presetID
        let synchronizationID = UUID()
        session.synchronizationID = synchronizationID
        session.synchronization?.cancel()
        session.synchronization = Task { @MainActor [weak self, weak session] in
            await Task.yield()
            guard let self, let session, !Task.isCancelled, sessions[conversationID] === session,
                  session.synchronizationID == synchronizationID else { return }
            synchronize(session, store: store, conversationID: conversationID, capturedScripts: scripts,
                        capturedPresetID: presetID)
            session.synchronization = nil
            releaseIfUnused(session, conversationID: conversationID)
        }
    }

    func prepareForEvents(conversationID: UUID) async throws {
        guard let session = try sessionForDelivery(conversationID: conversationID) else { return }
        await session.synchronization?.value
        let revision = session.revision
        await session.preparation?.value
        try Task.checkCancellation()
        guard sessions[conversationID] === session, session.revision == revision else { throw CancellationError() }
    }

    func flushNativeEvents(conversationID: UUID) async throws {
        guard let session = try sessionForDelivery(conversationID: conversationID) else { return }
        let task = scheduleEventDelivery(session, conversationID: conversationID)
        try await task.value
    }

    func ownsScript(_ scriptID: String, documentID: String, conversationID: UUID, operationID: UUID) -> Bool {
        guard let session = sessions[conversationID], session.generationIDs.contains(operationID) else { return false }
        return session.documents.contains { document in
            document.coordinator.documentID == documentID
                && document.coordinator.scripts.contains { $0.id == scriptID }
        }
    }

    func enqueueEventDelivery(store: AppStore, conversationID: UUID) {
        guard let session = sessions[conversationID] else { return }
        let task = scheduleEventDelivery(session, conversationID: conversationID)
        Task { @MainActor [weak store] in
            do { try await task.value }
            catch is CancellationError { }
            catch {
                guard let store, !store.isRecovering else { return }
                let message = ScriptErrorSummary.message(error)
                store.appendHelperLog(message)
                store.statusMessage = String(localized: "脚本事件处理失败：\(message)")
            }
        }
    }

    private func scheduleEventDelivery(_ session: Session, conversationID: UUID) -> Task<Void, Error> {
        session.eventRevision &+= 1
        if let task = session.eventDelivery { return task }
        let deliveryID = UUID()
        session.eventDeliveryID = deliveryID
        let task = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { throw CancellationError() }
            defer { if session.eventDeliveryID == deliveryID { session.eventDelivery = nil } }
            var failures: [String] = []
            var deliveredRevision: UInt64 = 0
            while deliveredRevision != session.eventRevision {
                try Task.checkCancellation()
                deliveredRevision = session.eventRevision
                do { try await deliverNativeEvents(session, conversationID: conversationID) }
                catch is CancellationError { throw CancellationError() }
                catch { failures.append(ScriptErrorSummary.message(error)) }
            }
            if !failures.isEmpty { throw HelperBridgeError.unavailable(Array(Set(failures)).sorted().joined(separator: "\n")) }
        }
        session.eventDelivery = task
        return task
    }

    private func deliverNativeEvents(_ session: Session, conversationID: UUID) async throws {
        let revision = session.revision
        await session.preparation?.value
        guard sessions[conversationID] === session, session.revision == revision else { throw CancellationError() }
        var failures: [String] = []
        for document in session.documents {
            try Task.checkCancellation()
            guard sessions[conversationID] === session, session.revision == revision else { throw CancellationError() }
            guard document.coordinator.isReady else { continue }
            do { try await document.coordinator.flushNativeEvents(requiresInitialization: false) }
            catch is CancellationError { throw CancellationError() }
            catch { failures.append(ScriptErrorSummary.message(error)) }
        }
        guard sessions[conversationID] === session, session.revision == revision else { throw CancellationError() }
        if !failures.isEmpty { throw HelperBridgeError.unavailable(failures.joined(separator: "\n")) }
    }

    func endGeneration(conversationID: UUID, operationID: UUID) {
        generationHolds[conversationID]?.remove(operationID)
        if generationHolds[conversationID]?.isEmpty == true { generationHolds[conversationID] = nil }
        guard let session = sessions[conversationID] else { return }
        session.generationIDs.remove(operationID)
        if session.generationIDs.isEmpty {
            session.generationScripts = nil
            session.generationPresetID = nil
            if session.visible, let store = session.store {
                synchronize(session, store: store, conversationID: conversationID)
            }
        }
        releaseIfUnused(session, conversationID: conversationID)
    }

    func setApplicationActive(_ active: Bool, store: AppStore? = nil) {
        isApplicationActive = active
        if !active {
            for (conversationID, session) in sessions {
                session.visible = false
                releaseIfUnused(session, conversationID: conversationID)
            }
        }
        else if let store {
            for conversationID in visibleConversationIDs {
                setVisible(true, store: store, conversationID: conversationID)
            }
        }
    }

    func invalidate(conversationID: UUID) {
        guard let session = sessions.removeValue(forKey: conversationID) else { return }
        session.revision = UUID()
        session.preparation?.cancel()
        session.synchronization?.cancel()
        for startup in session.startups.values { startup.cancel() }
        session.eventDelivery?.cancel()
        for document in session.documents { document.releaseRetainedRuntime() }
    }

    func invalidateAll() {
        for conversationID in Array(sessions.keys) { invalidate(conversationID: conversationID) }
    }

    func releaseForMemoryPressure() {
        for (conversationID, session) in sessions {
            guard !session.visible, session.generationIDs.isEmpty else { continue }
            invalidate(conversationID: conversationID)
        }
    }

    private func sessionForDelivery(conversationID: UUID) throws -> Session? {
        if let session = sessions[conversationID] { return session }
        guard generationHolds[conversationID]?.isEmpty != false else {
            throw HelperBridgeError.unavailable(String(localized: "脚本运行页面已变化，无法确认本次执行结果。"))
        }
        return nil
    }

    private func synchronize(_ session: Session, store: AppStore, conversationID: UUID,
                             requestedScriptID: String? = nil, capturedScripts: [TavernScript]? = nil,
                             capturedPresetID: UUID? = nil) {
        let context = HelperRuntimeContext(conversationID: conversationID)
        let frozenScripts = capturedScripts ?? session.generationScripts
        let presetID = capturedScripts != nil ? capturedPresetID
            : frozenScripts != nil ? session.generationPresetID : store.preset(for: conversationID)?.id
        let scripts = frozenScripts.map {
            enabledGenerationScripts($0, store: store, conversationID: conversationID, presetID: presetID)
        } ?? ScriptWindowSession.availableScripts(store: store, context: context)
        var scriptsBySource: [String: [TavernScript]] = [:]
        let orderedSources = scripts.reduce(into: [String]()) { sources, script in
            let source = ScriptWindowSession.sourceIdentifier(for: script.id)
            if scriptsBySource[source] == nil { sources.append(source) }
            scriptsBySource[source, default: []].append(script)
        }
        let scope = store.conversationSessionCache.resourceScope(for: store.conversationSessionCache.lease(for: conversationID))
        let requestedSource = requestedScriptID.map(ScriptWindowSession.sourceIdentifier(for:))
        let requests = orderedSources.compactMap { source -> HelperBrowserView? in
            let sourceScripts = scriptsBySource[source] ?? []
            let explicit = source == requestedSource
            guard explicit || store.runtimeConfiguration.mayLoadExternalResources
                || !sourceScripts.contains(where: { MessageHTMLContent.hasExternalResourceReferences($0.content) }) else { return nil }
            return HelperBrowserView(store: store, context: context, source: "", mode: "scriptOverlay",
                                     scripts: sourceScripts, height: .constant(0), resourceCacheScope: scope,
                                     isUserInitiatedRuntime: explicit)
        }
        let identities = requests.map { ScriptRuntimeDocument.Identity(browser: $0, presetID: presetID) }
        guard identities != session.identities else { return }
        session.revision = UUID()
        session.preparation?.cancel()
        for startup in session.startups.values { startup.cancel() }
        session.startups = [:]
        session.eventDelivery?.cancel()
        session.eventDelivery = nil
        session.eventDeliveryID = UUID()
        let previous = session.documents
        let previousOwnerID = session.ownerID
        session.ownerID = UUID()
        let ownerID = session.ownerID
        session.documents = []
        session.initializationFailures = [:]
        session.identities = identities
        let revision = session.revision
        session.preparation = Task { @MainActor [weak self, weak session] in
            defer { for document in previous { document.releaseBackground(ownerID: previousOwnerID) } }
            guard let self, let session else { return }
            for (request, identity) in zip(requests, identities) {
                let document = await ScriptRuntimeDocument.acquire(browser: request, identity: identity)
                guard !Task.isCancelled, sessions[conversationID] === session, session.revision == revision else {
                    document.retainIfUnclaimed()
                    return
                }
                document.activateBackground(ownerID: ownerID)
                document.coordinator.managesNativeLifecycle = true
                session.documents.append(document)
                if document.attachmentID == nil {
                    document.webView.frame = CGRect(origin: .zero, size: backgroundViewport())
                    document.update(from: request)
                }
                startDocument(document, session: session, store: store, conversationID: conversationID, revision: revision)
            }
            guard session.revision == revision else { return }
            session.preparation = nil
            releaseIfUnused(session, conversationID: conversationID)
        }
    }

    private func enabledGenerationScripts(_ captured: [TavernScript], store: AppStore,
                                          conversationID: UUID, presetID: UUID?) -> [TavernScript] {
        guard store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts,
              let chat = store.state.conversations.first(where: { $0.id == conversationID }) else { return [] }
        let current = RuntimeScriptProjectionCache().all(
            globalTrees: store.state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
            preset: store.state.presets.first(where: { $0.id == presetID }),
            character: store.state.characters.first(where: { $0.id == chat.characterID }),
            plugins: store.pluginManager.plugins, overrides: store.state.scriptEnabledOverrides,
            hidden: store.state.hiddenScriptIDs).runnable
        return captured.filter { script in current.contains { $0.id == script.id && $0.content == script.content } }
    }

    private func startDocument(_ document: ScriptRuntimeDocument, session: Session, store: AppStore,
                               conversationID: UUID, revision: UUID) {
        let documentID = document.coordinator.documentID
        session.startups[documentID] = Task { @MainActor [weak self, weak session, weak store] in
            guard let self, let session else { return }
            defer {
                if session.revision == revision {
                    session.startups[documentID] = nil
                    releaseIfUnused(session, conversationID: conversationID)
                }
            }
            var failures: [String] = []
            var recovered = false
            while true {
                let attemptDocumentID = document.coordinator.documentID
                var attemptFailures: [String] = []
                do { try await document.coordinator.startScriptInitialization() }
                catch is CancellationError { return }
                catch { attemptFailures.append(ScriptErrorSummary.message(error)) }
                if document.coordinator.isReady, document.coordinator.documentID == attemptDocumentID {
                    do { try await document.coordinator.flushNativeEvents(requiresInitialization: false) }
                    catch is CancellationError { return }
                    catch { attemptFailures.append(ScriptErrorSummary.message(error)) }
                    do { try await document.coordinator.waitForScriptInitialization() }
                    catch is CancellationError { return }
                    catch { attemptFailures.append(ScriptErrorSummary.message(error)) }
                    do { try await document.coordinator.flushNativeEvents(requiresInitialization: false) }
                    catch is CancellationError { return }
                    catch { attemptFailures.append(ScriptErrorSummary.message(error)) }
                }
                guard sessions[conversationID] === session, session.revision == revision else { return }
                if !recovered, document.coordinator.documentID != attemptDocumentID,
                   document.coordinator.canTransferScriptRuntime {
                    recovered = true
                    continue
                }
                failures = attemptFailures
                break
            }
            guard let store, !store.isRecovering, sessions[conversationID] === session,
                  session.revision == revision else { return }
            let message = Array(Set(failures)).sorted().joined(separator: "\n")
            if !message.isEmpty, session.initializationFailures[documentID] != message {
                session.initializationFailures[documentID] = message
                store.appendHelperLog(message)
            }
        }
    }

    private func backgroundViewport() -> CGSize {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
        return window?.bounds.size ?? CGSize(width: 390, height: 844)
    }

    private func releaseIfUnused(_ session: Session, conversationID: UUID) {
        if !isApplicationActive, session.generationIDs.isEmpty {
            session.synchronization?.cancel()
            session.synchronization = nil
            session.preparation?.cancel()
            session.preparation = nil
            for startup in session.startups.values { startup.cancel() }
            session.startups = [:]
        }
        guard !session.visible, session.generationIDs.isEmpty, session.preparation == nil,
              session.synchronization == nil, session.startups.isEmpty else { return }
        sessions[conversationID] = nil
        session.revision = UUID()
        session.preparation?.cancel()
        session.synchronization?.cancel()
        for startup in session.startups.values { startup.cancel() }
        session.eventDelivery?.cancel()
        for document in session.documents { document.releaseBackground(ownerID: session.ownerID) }
    }
}

extension AppStore {
    func dispatchPluginEventAndWait(_ event: String, conversationID: UUID, messageIndices: [Int]? = nil,
                                    generationType: String? = nil, log: ChatGenerationLog? = nil) async throws {
        dispatchPluginEvent(event, conversationID: conversationID, messageIndices: messageIndices,
                            generationType: generationType, log: log, enqueueDelivery: false)
        try await conversationScriptRuntime.flushNativeEvents(conversationID: conversationID)
    }
}

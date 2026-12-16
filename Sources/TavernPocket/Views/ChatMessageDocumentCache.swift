import SwiftUI
import WebKit
import Observation

/// Ephemeral display state, never a part of AppState, message extras or prompts.
/// All hosts and their retained documents share this single session authority.
@MainActor @Observable final class ChatMessageExpansionSession {
    private(set) var expandedMessageIDs: Set<UUID> = []
    private(set) var automaticMessageIDs: Set<UUID> = []
    @ObservationIgnored private(set) var conversationID: UUID?
    @ObservationIgnored private var window = ChatMessageExpansionWindow(assistantMessageIDs: [])
    @ObservationIgnored private var manuallyExpanded: Set<UUID> = []
    @ObservationIgnored private var projectedWindow: ChatMessageExpansionWindow?
    @ObservationIgnored private var projectedManualIDs: Set<UUID> = []
    @ObservationIgnored private var projectedDisplayedIDs: Set<UUID> = []
    private var isVisible = true
    var allowsSessionCaching: Bool { isVisible }
    @ObservationIgnored var onChange: (() -> Void)?

    func synchronize(conversationID: UUID, window: ChatMessageExpansionWindow) {
        updateWindow(conversationID: conversationID, window: window)
    }

    private func updateWindow(conversationID: UUID, window: ChatMessageExpansionWindow, restoringVisibility: Bool = false) {
        guard restoringVisibility || self.conversationID != conversationID || self.window != window else { return }
        let documentEligibilityChanged = self.conversationID != conversationID || self.window.generationMessageID != window.generationMessageID
        if self.conversationID != conversationID {
            manuallyExpanded.removeAll()
        }
        self.conversationID = conversationID
        self.window = window
        manuallyExpanded.formIntersection(window.assistantMessageIDs)
        apply(notifyDocuments: documentEligibilityChanged || restoringVisibility)
    }

    /// Restore visibility with the current window before a new native host lays
    /// out its first row, including a freshly created opening message.
    func activate(conversationID: UUID, window: ChatMessageExpansionWindow) {
        let wasHidden = !isVisible
        if wasHidden { manuallyExpanded.removeAll() }
        isVisible = true
        updateWindow(conversationID: conversationID, window: window, restoringVisibility: wasHidden)
    }

    func allowsDocument(for messageID: UUID) -> Bool {
        isVisible && expandedMessageIDs.contains(messageID)
            && window.generationMessageID != messageID
    }

    func expand(_ messageID: UUID) {
        guard isVisible, window.assistantMessageIDs.contains(messageID),
              manuallyExpanded.insert(messageID).inserted else { return }
        apply()
    }

    func begin() {
        guard !isVisible else { return }
        isVisible = true
        manuallyExpanded.removeAll()
        apply(notifyDocuments: true)
    }

    func end() {
        guard isVisible else { return }
        isVisible = false
        manuallyExpanded.removeAll()
        projectedWindow = nil
        projectedManualIDs.removeAll()
        projectedDisplayedIDs.removeAll()
        apply(notifyDocuments: true)
    }

    private func apply(notifyDocuments: Bool = false) {
        let automatic = isVisible ? window.automaticMessageIDs : []
        let expanded = displayedMessageIDs(in: window)
        if automaticMessageIDs != automatic { automaticMessageIDs = automatic }
        let changed = expandedMessageIDs != expanded
        if changed { expandedMessageIDs = expanded }
        if changed || notifyDocuments { onChange?() }
    }

    /// Historical replies supplement the automatic latest replies, never evict
    /// them. Cache the union so unrelated refreshes do not walk every user UUID.
    /// Incoming-window projection also keeps new-generation snapshots current
    /// before the view's onChange callback synchronizes this session.
    func displayedMessageIDs(in window: ChatMessageExpansionWindow) -> Set<UUID> {
        _ = expandedMessageIDs
        guard isVisible else { return [] }
        if projectedWindow == window, projectedManualIDs == manuallyExpanded { return projectedDisplayedIDs }
        var displayed = window.nonAssistantMessageIDs
        displayed.formUnion(window.automaticMessageIDs)
        displayed.formUnion(manuallyExpanded.intersection(window.assistantMessageIDs))
        projectedWindow = window
        projectedManualIDs = manuallyExpanded
        projectedDisplayedIDs = displayed
        return displayed
    }
}

/// A transcript strongly owns each expanded HTML document from creation until
/// collapse. A cell leases its host; recycling a stale lease cannot detach the
/// page or clear callbacks belonging to its next host.
@MainActor @Observable final class ChatMessageDocumentCache {
    struct Key: Hashable {
        let conversationID: UUID
        let messageID: UUID
        let variantID: UUID?
        let source: String
        let originalContent: String
        let renderCodeBlocks: Bool
        let scriptsEnabled: Bool
        var renderMarkdown = true

        // The full source participates in equality, not in every dictionary
        // lookup's hash. HTML can be megabytes while this bucket has at most a
        // handful of versions of one stable message identity.
        nonisolated func hash(into hasher: inout Hasher) {
            hasher.combine(conversationID)
            hasher.combine(messageID)
            hasher.combine(variantID)
            hasher.combine(renderCodeBlocks)
            hasher.combine(scriptsEnabled); hasher.combine(renderMarkdown)
        }
    }
    /// Incoming rows still validate their exact original source. A live page's
    /// identity follows what WebKit actually renders, so a filtered source edit
    /// can acknowledge a fresh row without re-running the same author document.
    private struct RenderIdentity: Hashable {
        let conversationID: UUID
        let messageID: UUID
        let variantID: UUID?
        let source: String
        let renderCodeBlocks: Bool
        let scriptsEnabled: Bool
        let renderMarkdown: Bool

        private init(conversationID: UUID, messageID: UUID, variantID: UUID?, source: String,
                     renderCodeBlocks: Bool, scriptsEnabled: Bool, renderMarkdown: Bool) {
            self.conversationID = conversationID
            self.messageID = messageID
            self.variantID = variantID
            self.source = source
            self.renderCodeBlocks = renderCodeBlocks
            self.scriptsEnabled = scriptsEnabled
            self.renderMarkdown = renderMarkdown
        }

        init(_ key: Key) {
            self.init(conversationID: key.conversationID, messageID: key.messageID, variantID: key.variantID,
                      source: key.source, renderCodeBlocks: key.renderCodeBlocks, scriptsEnabled: key.scriptsEnabled,
                      renderMarkdown: key.renderMarkdown)
        }

        init(_ key: ChatTranscriptLayoutContext.HTMLHeightKey) {
            self.init(conversationID: key.conversationID, messageID: key.messageID, variantID: key.variantID,
                      source: key.source, renderCodeBlocks: key.renderCodeBlocks, scriptsEnabled: key.scriptsEnabled,
                      renderMarkdown: key.renderMarkdown)
        }

        nonisolated func hash(into hasher: inout Hasher) {
            hasher.combine(conversationID); hasher.combine(messageID); hasher.combine(variantID)
            hasher.combine(renderCodeBlocks); hasher.combine(scriptsEnabled); hasher.combine(renderMarkdown)
        }
    }
    final class Document {
        let webView: WKWebView
        let coordinator: HelperBrowserView.Coordinator
        var attachmentID: UUID?
        var isSessionRetained = false
        var presentationRevision: UInt64 = 0
        // The newest SwiftUI host may be waiting to enter the window while an
        // old hosting cell still owns the page. This weak preference prevents
        // delayed updates from that old cell from taking the page back.
        weak var presentationHost: UIView?

        init(webView: WKWebView, coordinator: HelperBrowserView.Coordinator) {
            self.webView = webView
            self.coordinator = coordinator
        }
    }
    enum Resolution {
        case retained(Document)
        case create
        case obsolete
    }
    private struct PresentationIdentity: Hashable {
        let conversationID: UUID
        let messageID: UUID
    }
    private struct RegexPluginInput: Equatable {
        let id: UUID
        let rules: [PluginRegexRule]
    }
    private struct VisualProjectionInput: Equatable {
        let originalContent: String
        let reasoning: String?
        let variantID: UUID
        let role: ChatMessage.Role
        let generationState: MessageGenerationState?
        let characterID: UUID?
        let characterName: String?
        let presetID: UUID?
        let presetName: String?
        let macros: [String: String]
        let appearance: ChatAppearance
        let accent: Color
        let htmlEnabled: Bool
        let markdownEnabled: Bool
        let scriptsEnabled: Bool
        let renderCodeBlocks: Bool
        let globalRegexes: [JSONValue]
        let characterRegexes: [JSONValue]
        let presetRegexes: [JSONValue]
        let pluginRegexes: [RegexPluginInput]
        let regexOverrides: [String: Bool]
    }
    private struct VisualProjectionEntry {
        let input: VisualProjectionInput
        let ambientDepth: Int?
        let ambientLastMessageID: String?
        let value: MessagePresentation
    }
    private struct WarmVisualSnapshot: ConversationSessionCacheArtifact {
        let entries: [PresentationIdentity: VisualProjectionEntry]
    }
    private struct RuntimeEnvironment: Equatable {
        let characterID: UUID?
        let presetID: UUID?
        let htmlEnabled: Bool
        let markdownEnabled: Bool
        let scriptsEnabled: Bool
        let externalResourcesEnabled: Bool
        let appearance: ChatAppearance
        let theme: AppTheme

        init(conversationID: UUID, store: AppStore) {
            characterID = store.state.conversations.first(where: { $0.id == conversationID })?.characterID
            presetID = store.preset(for: conversationID)?.id
            htmlEnabled = store.runtimeConfiguration.htmlEnabled
            markdownEnabled = store.runtimeConfiguration.markdownEnabled
            scriptsEnabled = store.runtimeConfiguration.runScripts
            externalResourcesEnabled = store.runtimeConfiguration.mayLoadExternalResources
            appearance = store.chatAppearance
            theme = store.theme
        }
    }
    private final class WarmDocuments: ConversationSessionCacheRuntime {
        var documents: [RenderIdentity: Document]
        var parkingTask: Task<Void, Never>?
        let environment: RuntimeEnvironment
        let resourceScope: HelperResourceCacheScope?

        init(documents: [RenderIdentity: Document], environment: RuntimeEnvironment,
             resourceScope: HelperResourceCacheScope?) {
            self.documents = documents
            self.environment = environment
            self.resourceScope = resourceScope
        }

        func releaseRetainedRuntime() {
            parkingTask?.cancel()
            parkingTask = nil
            let released = documents
            documents.removeAll()
            for document in released.values {
                document.isSessionRetained = false
                document.coordinator.retainedDocumentKey = nil
                HelperBrowserView.destroyDocument(document.webView, coordinator: document.coordinator)
            }
        }

        func waitForPendingRetention() async { await parkingTask?.value }

        func inspectPendingDocuments() async -> [RenderIdentity: Bool] {
            let pending = documents.map { key, document in
                (key, Task { @MainActor in await document.coordinator.parkedRuntimeHasNoPendingEvents() })
            }
            let inspections = pending.map { $0.1 }
            return await withTaskCancellationHandler {
                defer { for inspection in inspections { inspection.cancel() } }
                var results: [RenderIdentity: Bool] = [:]
                for (key, inspection) in pending { results[key] = await inspection.value }
                return results
            } onCancel: {
                for inspection in inspections { inspection.cancel() }
            }
        }
    }
    @ObservationIgnored private var visualProjections: [PresentationIdentity: VisualProjectionEntry] = [:]
    @ObservationIgnored private var warmVisualProjections: [PresentationIdentity: VisualProjectionEntry] = [:]
    @ObservationIgnored private weak var sessionCache: ConversationSessionCache?
    @ObservationIgnored private var sessionLease: ConversationSessionCache.Lease?
    @ObservationIgnored private var sessionConversationID: UUID?
    @ObservationIgnored private var pluginRevision: Int?
    @ObservationIgnored private var pluginRegexes: [RegexPluginInput] = []
    @ObservationIgnored private var archivedConversationID: UUID?
    @ObservationIgnored private var archivedMessages: [ChatMessage] = []
    @ObservationIgnored private var archivedIndices: [UUID: Int] = [:]
    @ObservationIgnored private var documents: [RenderIdentity: Document] = [:]
    @ObservationIgnored private weak var expansionSession: ChatMessageExpansionSession?
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var observationRevision: UInt64 = 0
    @ObservationIgnored private var resourceScopeConversationID: UUID?
    @ObservationIgnored private var resourceScope: HelperResourceCacheScope?
    @ObservationIgnored private var restorationTask: Task<Void, Never>?
    @ObservationIgnored private var sessionRevision: UInt64 = 0
    @ObservationIgnored private var sessionHasCompletedPreparation = false
    @ObservationIgnored private var sessionAccessCommitted = false
    private(set) var isRestoringSessionCache = false
    @ObservationIgnored var onExpansionChange: (() -> Void)?
    @ObservationIgnored var onSlowDocument: (() -> Void)?
    private var eligibilityRevision: UInt64 = 0
    var canPrepareSessionCache: Bool { expansionSession?.allowsSessionCaching == true }
    var presentationRevision: UInt64 { sessionRevision }

    /// A new transcript independently owns expansion and callbacks. A parked
    /// document is adopted only for the same store, chat and runtime policy.
    func prepareSessionCache(conversationID: UUID, store: AppStore) {
        guard canPrepareSessionCache, expansionSession?.conversationID == conversationID else { return }
        observe(store)
        let pool = store.conversationSessionCache
        guard sessionCache !== pool || sessionConversationID != conversationID else { return }
        guard sessionConversationID == nil else { return }
        sessionCache = pool
        sessionConversationID = conversationID
        let lease = pool.lease(for: conversationID)
        sessionLease = lease
        sessionHasCompletedPreparation = pool.hasCachedContent(conversationID: conversationID)
        warmVisualProjections = pool.value(for: lease, key: "visual-projections", as: WarmVisualSnapshot.self)?.entries ?? [:]
        if pool.hasPendingRuntime(for: lease) {
            isRestoringSessionCache = true
            let revision = sessionRevision
            restorationTask = Task { @MainActor [weak self] in
                await pool.waitForPendingRuntime(for: lease)
                guard !Task.isCancelled, let self, self.sessionRevision == revision,
                      self.sessionLease == lease, self.canPrepareSessionCache else { return }
                self.restoreDocuments(from: pool, lease: lease, store: store)
                self.isRestoringSessionCache = false
                self.restorationTask = nil
            }
        } else {
            restoreDocuments(from: pool, lease: lease, store: store)
        }
    }

    private func restoreDocuments(from pool: ConversationSessionCache, lease: ConversationSessionCache.Lease, store: AppStore) {
        guard canPrepareSessionCache, expansionSession?.conversationID == lease.conversationID,
              let retained = pool.takeRuntime(for: lease, as: WarmDocuments.self) else { return }
        guard retained.environment == RuntimeEnvironment(conversationID: lease.conversationID, store: store) else {
            retained.releaseRetainedRuntime()
            return
        }
        documents = retained.documents
        retained.documents.removeAll()
        resourceScope = retained.resourceScope
        resourceScopeConversationID = lease.conversationID
        for key in Array(documents.keys) {
            guard let document = documents[key] else { continue }
            document.isSessionRetained = false
            // A parked page can belong to a manually expanded history row or
            // an earlier source. Only this visit's eligible HTML can attach.
            if document.coordinator.canRestoreMessageRuntime, let current = currentKey(for: key) {
                document.coordinator.retainedDocumentKey = current
                document.coordinator.documentCache = self
            } else { release(key) }
        }
    }

    func markSessionPrepared() {
        guard !sessionAccessCommitted, canPrepareSessionCache, !isRestoringSessionCache, let sessionCache, let sessionLease,
              expansionSession?.conversationID == sessionLease.conversationID,
              sessionCache.isCurrent(sessionLease), sessionCache.markConversationUsed(sessionLease) else { return }
        sessionHasCompletedPreparation = true
        sessionAccessCommitted = true
        ChatDiagnostics.record("cache.preparation.committed")
    }

    var canRetainSessionArtifacts: Bool { sessionHasCompletedPreparation }
    var needsSessionPreparationCommit: Bool { !sessionAccessCommitted }

    /// Snapshot before the expansion session ends its visual lifetime.
    func retainSessionArtifacts() {
        guard sessionHasCompletedPreparation, let sessionCache, let sessionLease, let store,
              sessionCache.isCurrent(sessionLease),
              let conversation = store.state.conversations.first(where: { $0.id == sessionLease.conversationID }) else { return }
        updateArchiveIndex(for: conversation)
        var entries = warmVisualProjections
        entries.merge(visualProjections) { _, active in active }
        let automatic = expansionSession?.automaticMessageIDs ?? []
        let keys = entries.keys.filter { archivedIndices[$0.messageID] != nil }.sorted {
            let lhsAutomatic = automatic.contains($0.messageID), rhsAutomatic = automatic.contains($1.messageID)
            if lhsAutomatic != rhsAutomatic { return lhsAutomatic }
            return (archivedIndices[$0.messageID] ?? -1) > (archivedIndices[$1.messageID] ?? -1)
        }
        var retained: [PresentationIdentity: VisualProjectionEntry] = [:]
        var cost = 0
        let maximumCost = 8 * 1_024 * 1_024
        for key in keys {
            guard retained.count < 128, let entry = entries[key], let index = archivedIndices[key.messageID] else { continue }
            let message = archivedMessages[index]
            guard entry.input.variantID == message.activeVariantID, entry.input.originalContent == message.content,
                  entry.input.reasoning == message.reasoning, entry.input.role == message.role else { continue }
            let entryCost = Self.estimatedByteCost(of: entry, limit: maximumCost)
            guard entryCost <= maximumCost - cost else { continue }
            retained[key] = entry
            cost += entryCost
        }
        guard !retained.isEmpty else {
            sessionCache.discardArtifact(for: sessionLease, key: "visual-projections")
            return
        }
        let saved = sessionCache.retain(WarmVisualSnapshot(entries: retained), for: sessionLease,
                                        key: "visual-projections", byteCost: max(1, cost))
        ChatDiagnostics.record(saved ? "cache.visual.retained" : "cache.visual.rejected", count: retained.count)
    }

    /// Only genuinely ready documents can outlive a transcript. Incomplete
    /// loading and failed pages use the ordinary fresh-document path next time.
    func parkSessionDocuments() {
        guard sessionHasCompletedPreparation, let sessionCache, let sessionLease, let store,
              sessionCache.isCurrent(sessionLease) else { return }
        prune()
        var retained: [RenderIdentity: Document] = [:]
        var retainedSourceBytes = 0
        let sourceByteLimit = 16 * 1_024 * 1_024
        let automatic = expansionSession?.automaticMessageIDs ?? []
        let keys = documents.keys.sorted {
            let lhsAutomatic = automatic.contains($0.messageID), rhsAutomatic = automatic.contains($1.messageID)
            if lhsAutomatic != rhsAutomatic { return lhsAutomatic }
            return (archivedIndices[$0.messageID] ?? -1) > (archivedIndices[$1.messageID] ?? -1)
        }
        for key in keys {
            guard let document = documents[key],
                  document.coordinator.canRetainMessageRuntime || document.coordinator.canRestoreMessageRuntime else { continue }
            let sourceBytes = key.source.utf8.count + (document.coordinator.retainedDocumentKey?.originalContent.utf8.count ?? 0)
            guard retained.count < 5, sourceBytes <= sourceByteLimit - retainedSourceBytes else { continue }
            documents[key] = nil
            retainedSourceBytes += sourceBytes
            document.isSessionRetained = true
            document.presentationRevision &+= 1
            document.attachmentID = nil
            document.presentationHost = nil
            document.coordinator.attachmentRevision &+= 1
            if !document.coordinator.isMessageRuntimeParked { document.coordinator.parkMessageRuntime() }
            document.webView.removeFromSuperview()
            retained[key] = document
        }
        guard !retained.isEmpty else { return }
        ChatDiagnostics.record("cache.parking.candidates", count: retained.count)
        let runtime = WarmDocuments(documents: retained,
                                    environment: RuntimeEnvironment(conversationID: sessionLease.conversationID, store: store),
                                    resourceScope: resourceScope)
        let reservation = sessionCache.reserveRuntime(for: sessionLease)
        sessionCache.stageRuntime(runtime, reservation: reservation)
        runtime.parkingTask = Task { @MainActor in
            defer { runtime.parkingTask = nil }
            let inspections = await runtime.inspectPendingDocuments()
            guard !Task.isCancelled, sessionCache.isCurrent(reservation) else { return }
            for (key, document) in Array(runtime.documents) {
                guard !Task.isCancelled, sessionCache.isCurrent(reservation), runtime.documents[key] === document else { return }
                if inspections[key] != true {
                    runtime.documents[key] = nil
                    document.isSessionRetained = false
                    document.coordinator.retainedDocumentKey = nil
                    HelperBrowserView.destroyDocument(document.webView, coordinator: document.coordinator)
                }
            }
            guard !runtime.documents.isEmpty else {
                sessionCache.discardPendingRuntime(reservation: reservation)
                ChatDiagnostics.record("cache.parking.rejected")
                return
            }
            if !sessionCache.retainRuntime(runtime, reservation: reservation) {
                sessionCache.discardPendingRuntime(reservation: reservation)
                runtime.releaseRetainedRuntime()
                ChatDiagnostics.record("cache.parking.rejected")
            } else {
                ChatDiagnostics.record("cache.parking.retained", count: runtime.documents.count)
            }
        }
    }

    /// Every document on this page uses the same HTTP and WebKit resource scope.
    func messageResourceScope(for conversationID: UUID, store: AppStore) -> HelperResourceCacheScope {
        prepareSessionCache(conversationID: conversationID, store: store)
        if resourceScopeConversationID == conversationID, let resourceScope { return resourceScope }
        let scope = sessionLease.flatMap { sessionCache?.resourceScope(for: $0) } ?? HelperResourceCacheScope()
        resourceScopeConversationID = conversationID
        resourceScope = scope
        return scope
    }

    func resourceDataStore(for conversationID: UUID) -> WKWebsiteDataStore {
        if let store { return messageResourceScope(for: conversationID, store: store).websiteDataStore }
        if resourceScopeConversationID == conversationID, let resourceScope { return resourceScope.websiteDataStore }
        let scope = HelperResourceCacheScope()
        resourceScopeConversationID = conversationID
        resourceScope = scope
        return scope.websiteDataStore
    }

    func bind(_ session: ChatMessageExpansionSession) {
        guard expansionSession !== session else { return }
        expansionSession?.onChange = nil
        expansionSession = session
        session.onChange = { [weak self] in
            guard let self else { return }
            self.eligibilityRevision &+= 1
            self.prune()
            self.onExpansionChange?()
        }
        eligibilityRevision &+= 1
        prune()
    }

    func allowsInteraction(in context: HelperRuntimeContext) -> Bool {
        // A retained native host can be evaluated between onDisappear/reset and
        // onAppear/bind. Binding itself must invalidate its script eligibility,
        // including chats whose visible messages contain no assistant rows.
        _ = eligibilityRevision
        if let sessionCache, let sessionLease,
           sessionLease.conversationID != context.conversationID || !sessionCache.isCurrent(sessionLease) { return false }
        guard let session = expansionSession, session.conversationID == context.conversationID,
              let messageID = context.messageID else { return false }
        return session.allowsDocument(for: messageID)
    }

    /// One visual projection lifetime follows each expanded message, including
    /// native Markdown. Ambient depth/lastmessageid are captured on its first
    /// projection; appending chat data cannot restart an existing author page.
    /// Explicit source/version, regex, identity-macro, appearance or HTML-policy
    /// changes start a new projection. Script snapshots still read live data.
    func presentation(for message: ChatMessage, characterID: UUID?, depth: Int? = nil,
                      conversationID: UUID, store: AppStore) -> MessagePresentation {
        prepareSessionCache(conversationID: conversationID, store: store)
        guard allowsInteraction(in: .init(conversationID: conversationID, messageID: message.id)) else {
            return store.presentation(for: message, characterID: characterID, depth: depth, conversationID: conversationID)
        }
        let context = store.regexDisplayContext(for: message.id, characterID: characterID, conversationID: conversationID)
        let resolvedDepth = depth ?? archivedMessage(message.id, conversationID: conversationID, store: store).map {
            $0.count - 1 - $0.index
        }
        var visualMacros = context.macros
        visualMacros.removeValue(forKey: "lastmessageid")
        let preset = store.preset(for: conversationID)
        let settings = store.runtimeConfiguration
        let revision = store.pluginManager.presentationRevision
        if pluginRevision != revision {
            pluginRevision = revision
            pluginRegexes = store.pluginManager.plugins.compactMap { plugin in
                guard plugin.enabled, plugin.canEnable else { return nil }
                return RegexPluginInput(id: plugin.id, rules: plugin.regexRules)
            }
        }
        let input = VisualProjectionInput(
            originalContent: message.content, reasoning: message.reasoning,
            variantID: message.activeVariantID, role: message.role, generationState: message.generationState,
            characterID: context.character?.id, characterName: context.character?.name,
            presetID: preset?.id, presetName: preset?.name,
            macros: visualMacros, appearance: store.chatAppearance, accent: store.theme.accent,
            htmlEnabled: settings.htmlEnabled, markdownEnabled: settings.markdownEnabled, scriptsEnabled: settings.runScripts,
            renderCodeBlocks: settings.renderingPolicy(isModelMessage: message.role == .assistant).renderCodeBlocks,
            globalRegexes: store.state.importedSettings?.raw.value(at: ["extension_settings", "regex"])?.arrayValue ?? [],
            characterRegexes: context.character?.data.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [],
            presetRegexes: preset?.raw.value(at: ["extensions", "regex_scripts"])?.arrayValue ?? [],
            pluginRegexes: pluginRegexes, regexOverrides: store.state.regexEnabledOverrides)
        let key = PresentationIdentity(conversationID: conversationID, messageID: message.id)
        if let cached = visualProjections[key], cached.input == input { return cached.value }
        // A returning page starts a new visual lifetime. Depth/last-message
        // macros must match today's context before an earlier value is reused.
        // Once accepted, the active lifetime keeps its original ambient values.
        if let cached = warmVisualProjections.removeValue(forKey: key), cached.input == input,
           cached.ambientDepth == resolvedDepth, cached.ambientLastMessageID == context.macros["lastmessageid"] {
            visualProjections[key] = cached
            return cached.value
        }
        let value = store.presentation(for: message, characterID: characterID, depth: resolvedDepth, conversationID: conversationID)
        visualProjections[key] = VisualProjectionEntry(input: input, ambientDepth: resolvedDepth,
            ambientLastMessageID: context.macros["lastmessageid"], value: value)
        return value
    }

    func renderingPolicy(for message: ChatMessage, characterID: UUID?, depth: Int? = nil,
                         conversationID: UUID, store: AppStore) -> MessageRenderingPolicy {
        let hasHTMLDisplayTransform = message.role != .assistant && message.role != .system
            && presentation(for: message, characterID: characterID, depth: depth,
                            conversationID: conversationID, store: store).hasHTMLDisplayTransform
        return store.runtimeConfiguration.renderingPolicy(isModelMessage: message.role == .assistant,
                                                           hasHTMLDisplayTransform: hasHTMLDisplayTransform)
    }

    func renderingPolicy(context: HelperRuntimeContext, store: AppStore) -> MessageRenderingPolicy {
        observe(store)
        guard let id = context.messageID,
              let archived = archivedMessage(id, conversationID: context.conversationID, store: store),
              context.messageVariantID == nil || context.messageVariantID == archived.message.activeVariantID else {
            return MessageRenderingPolicy(renderCodeBlocks: store.runtimeConfiguration.htmlEnabled,
                                          scriptsEnabled: false, renderMarkdown: store.runtimeConfiguration.markdownEnabled)
        }
        return renderingPolicy(for: archived.message, characterID: archived.characterID,
                               depth: archived.count - 1 - archived.index,
                               conversationID: context.conversationID, store: store)
    }

    /// COW input comparison avoids rebuilding the UUID index for chat-variable
    /// changes, while every source/version/role or structural edit stays visible.
    private func archivedMessage(_ id: UUID, conversationID: UUID, store: AppStore)
        -> (message: ChatMessage, index: Int, count: Int, characterID: UUID?)? {
        guard let conversation = store.state.conversations.first(where: { $0.id == conversationID }) else { return nil }
        updateArchiveIndex(for: conversation)
        guard let index = archivedIndices[id] else { return nil }
        return (archivedMessages[index], index, archivedMessages.count, conversation.characterID)
    }

    private func updateArchiveIndex(for conversation: Conversation) {
        guard archivedConversationID != conversation.id || archivedMessages != conversation.messages else { return }
        archivedConversationID = conversation.id
        archivedMessages = conversation.messages
        archivedIndices.removeAll(keepingCapacity: true)
        archivedIndices.reserveCapacity(conversation.messages.count)
        for (index, message) in conversation.messages.enumerated() where archivedIndices[message.id] == nil {
            archivedIndices[message.id] = index
        }
    }

    func acquire(_ key: Key, store: AppStore) -> Document? {
        if case .retained(let document) = resolve(key, store: store) { return document }
        return nil
    }

    /// A cache miss and an obsolete SwiftUI row are different outcomes. Only a
    /// current source/version may create a page; a stale row must never fall
    /// through to an unretained WebView after its old page has been released.
    func resolve(_ key: Key, store: AppStore) -> Resolution {
        observe(store)
        // A surviving cell cannot create a cold page while the pending parked
        // document is being checked for this visit.
        guard !isRestoringSessionCache, isCurrent(key) else { return .obsolete }
        if let document = documents[RenderIdentity(key)] {
            document.coordinator.retainedDocumentKey = key
            ChatDiagnostics.record("document.reuse", count: documents.count)
            return .retained(document)
        }
        return .create
    }

    private func observe(_ store: AppStore) {
        if self.store == nil { self.store = store; observePolicyAndMessages() }
    }

    func contains(_ document: Document) -> Bool {
        documents.values.contains { $0 === document }
    }

    func hasReadyEntryHTML(for messages: [ChatMessage], conversation: Conversation, store: AppStore) -> Bool {
        guard store.runtimeConfiguration.htmlEnabled else { return true }
        return messages.allSatisfy { message in
            let projection = presentation(for: message, characterID: conversation.characterID,
                                          conversationID: conversation.id, store: store)
            guard projection.containsHTML else { return true }
            // A native ready receipt for the same source/version can predate
            // an HTML setting or display-rule change on the active page.
            return documents.contains { identity, document in
                identity.messageID == message.id && document.coordinator.isContentReady
                    && !document.coordinator.hasFailedMessageRuntime
                    && !document.coordinator.isMessageRuntimeParked
                    && !document.coordinator.isResumingRetainedRuntime
                    && currentKey(for: identity) != nil
            }
        }
    }

    func hasUnconfirmedPresentation(in messageIDs: Set<UUID>) -> Bool {
        documents.contains { entry in
            let document = entry.value
            guard messageIDs.contains(entry.key.messageID),
                  expansionSession?.allowsDocument(for: entry.key.messageID) == true,
                  document.coordinator.isContentReady,
                  !document.coordinator.hasFailedMessageRuntime else { return false }
            // WebKit can confirm the transferred viewport before SwiftUI and
            // the self-sizing cell have adopted that complete height. Its DOM
            // receipt alone must not reveal a still-compressed native host.
            if !document.coordinator.isAwaitingMessagePresentationConfirmation,
               !document.coordinator.isMessagePresentedForPreparation,
               document.attachmentID != nil, let host = document.presentationHost,
               host === document.webView.superview,
               let confirmedHeight = document.coordinator.retainedMessageHeight,
               host.bounds.height.isFinite, abs(host.bounds.height - confirmedHeight) <= 1 { return false }
            // A real row can replace this document before the observation task
            // prunes it. The old page cannot hold the new row's layout gate.
            return currentKey(for: entry.key) != nil
        }
    }

    /// The open document, rather than the evictable historical height cache,
    /// owns its last complete size throughout cell recycling.
    func retainedHeight(for key: ChatTranscriptLayoutContext.HTMLHeightKey) -> CGFloat? {
        documents[RenderIdentity(key)]?.coordinator.retainedMessageHeight
    }

    func heightMeasurementRevision(for key: ChatTranscriptLayoutContext.HTMLHeightKey, ownerID: UUID) -> Int? {
        guard allowsInteraction(in: .init(conversationID: key.conversationID, messageID: key.messageID)),
              let document = documents[RenderIdentity(key)], document.attachmentID != nil,
              document.coordinator.messageHeightOwnerID == ownerID,
              document.coordinator.messageHeightKey == key,
              !document.coordinator.hasFailedMessageRuntime,
              let retainedKey = document.coordinator.retainedDocumentKey, let store,
              let archived = archivedMessage(key.messageID, conversationID: key.conversationID, store: store),
              retainedKey.originalContent == archived.message.content,
              key.variantID == nil || key.variantID == archived.message.activeVariantID else { return nil }
        return document.coordinator.measurementRevision
    }

    func insert(_ document: Document, for key: Key, store: AppStore) {
        observe(store)
        guard !isRestoringSessionCache, isCurrent(key) else { return }
        let identity = RenderIdentity(key)
        for previous in documents.keys where previous.conversationID == key.conversationID
            && previous.messageID == key.messageID && previous != identity {
            release(previous)
        }
        if let previous = documents[identity], previous !== document { release(identity) }
        document.coordinator.retainedDocumentKey = key
        documents[identity] = document
        ChatDiagnostics.record("document.retain", count: documents.count)
    }

    func reset() {
        sessionRevision &+= 1
        restorationTask?.cancel()
        restorationTask = nil
        isRestoringSessionCache = false
        sessionHasCompletedPreparation = false
        sessionAccessCommitted = false
        observationRevision &+= 1
        expansionSession?.onChange = nil
        expansionSession = nil
        eligibilityRevision &+= 1
        for key in documents.keys { release(key) }
        resourceScope = nil
        resourceScopeConversationID = nil
        store = nil
        visualProjections.removeAll()
        warmVisualProjections.removeAll()
        sessionCache = nil
        sessionLease = nil
        sessionConversationID = nil
        pluginRevision = nil
        pluginRegexes.removeAll()
        archivedConversationID = nil
        archivedMessages.removeAll()
        archivedIndices.removeAll()
    }

    /// Only an explicit user retry discards a live document and re-runs its
    /// author code. Slow dependencies and late readiness never evict it.
    func invalidateMessage(conversationID: UUID, messageID: UUID, variantID: UUID?) {
        for key in Array(documents.keys) where key.conversationID == conversationID
            && key.messageID == messageID && key.variantID == variantID {
            release(key)
        }
    }

    private func isCurrent(_ key: Key) -> Bool {
        guard allowsInteraction(in: .init(conversationID: key.conversationID, messageID: key.messageID)), let store,
              store.runtimeConfiguration.enabled, store.runtimeConfiguration.renderHTML,
              let archived = archivedMessage(key.messageID, conversationID: key.conversationID, store: store),
              archived.message.content == key.originalContent,
              key.variantID == nil || archived.message.activeVariantID == key.variantID else { return false }
        let depth = archived.count - 1 - archived.index
        let policy = renderingPolicy(for: archived.message, characterID: archived.characterID,
                                     depth: depth, conversationID: key.conversationID, store: store)
        guard policy.scriptsEnabled == key.scriptsEnabled, policy.renderCodeBlocks == key.renderCodeBlocks,
              policy.renderMarkdown == key.renderMarkdown else { return false }
        let projection = presentation(for: archived.message, characterID: archived.characterID, depth: depth,
                                      conversationID: key.conversationID, store: store)
        return projection.containsHTML && projection.text == key.source
    }

    /// Pruning starts from the current archive, rather than trusting a retained
    /// row's old raw source. Only a matching visual identity keeps its runtime;
    /// resolve/isCurrent separately reject every stale incoming source snapshot.
    private func currentKey(for identity: RenderIdentity) -> Key? {
        guard allowsInteraction(in: .init(conversationID: identity.conversationID, messageID: identity.messageID)),
              let store, store.runtimeConfiguration.enabled, store.runtimeConfiguration.renderHTML,
              let archived = archivedMessage(identity.messageID, conversationID: identity.conversationID, store: store),
              identity.variantID == nil || identity.variantID == archived.message.activeVariantID else { return nil }
        let depth = archived.count - 1 - archived.index
        let policy = renderingPolicy(for: archived.message, characterID: archived.characterID,
                                     depth: depth, conversationID: identity.conversationID, store: store)
        guard policy.scriptsEnabled == identity.scriptsEnabled, policy.renderCodeBlocks == identity.renderCodeBlocks,
              policy.renderMarkdown == identity.renderMarkdown else { return nil }
        let projection = presentation(for: archived.message, characterID: archived.characterID, depth: depth,
                                      conversationID: identity.conversationID, store: store)
        guard projection.containsHTML, projection.text == identity.source else { return nil }
        return Key(conversationID: identity.conversationID, messageID: identity.messageID,
                   variantID: identity.variantID, source: identity.source, originalContent: archived.message.content,
                   renderCodeBlocks: identity.renderCodeBlocks, scriptsEnabled: identity.scriptsEnabled, renderMarkdown: identity.renderMarkdown)
    }

    private func release(_ key: RenderIdentity) {
        guard let document = documents.removeValue(forKey: key) else { return }
        document.attachmentID = nil
        document.presentationHost = nil
        document.coordinator.retainedDocumentKey = nil
        HelperBrowserView.destroyDocument(document.webView, coordinator: document.coordinator)
        ChatDiagnostics.record("document.release", count: documents.count)
    }

    private func prune() {
        // Remove derived native content along with its explicit display lifetime;
        // merely leaving the viewport never revokes that lifetime.
        for key in Array(visualProjections.keys) {
            guard allowsInteraction(in: .init(conversationID: key.conversationID, messageID: key.messageID)),
                  let store, let archived = archivedMessage(key.messageID, conversationID: key.conversationID, store: store),
                  let entry = visualProjections[key], entry.input.variantID == archived.message.activeVariantID,
                  entry.input.originalContent == archived.message.content, entry.input.reasoning == archived.message.reasoning,
                  entry.input.role == archived.message.role else {
                visualProjections[key] = nil
                continue
            }
        }
        for key in Array(documents.keys) {
            if let current = currentKey(for: key) {
                documents[key]?.coordinator.retainedDocumentKey = current
            } else { release(key) }
        }
    }

    private func observePolicyAndMessages() {
        guard let store else { return }
        let revision = observationRevision
        withObservationTracking {
            _ = store.runtimeConfiguration
            _ = store.state.conversations
            _ = store.pluginManager.presentationRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationRevision == revision else { return }
                // Collapse, deletion and version/source replacement end the
                // document lifetime, including detached offscreen JavaScript.
                self.prune()
                for document in self.documents.values { document.coordinator.updateExternalResourcePolicy() }
                self.observePolicyAndMessages()
            }
        }
    }

    /// A bounded, conservative estimate includes attributed runs and all regex
    /// input strings. No serialization or hidden rendering is needed to count it.
    private static func estimatedByteCost(of entry: VisualProjectionEntry, limit: Int) -> Int {
        let input = entry.input, value = entry.value
        var cost = input.originalContent.utf8.count + (input.reasoning?.utf8.count ?? 0)
            + value.text.utf8.count * 6 + (value.reasoning?.utf8.count ?? 0) * 2
            + value.markdown.runs.count * 96 + (input.appearance.customCSS?.utf8.count ?? 0) + 512
        cost += input.macros.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 64 }
        cost += input.regexOverrides.reduce(0) { $0 + $1.key.utf8.count + 48 }
        var pending = input.globalRegexes + input.characterRegexes + input.presetRegexes
        pending.append(contentsOf: input.pluginRegexes.flatMap { $0.rules.map(\.raw) })
        while cost <= limit, let item = pending.popLast() {
            cost += 48
            switch item {
            case let .string(text): cost += text.utf8.count
            case let .array(values): pending.append(contentsOf: values)
            case let .object(values):
                cost += values.keys.reduce(0) { $0 + $1.utf8.count + 32 }
                pending.append(contentsOf: values.values)
            default: break
            }
        }
        return cost
    }
}

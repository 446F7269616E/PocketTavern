import SwiftUI
import Observation
import WebKit

/// Page-owned native presentation state. The visible page binds this property
/// directly; an invisible background browser never presents a native sheet.
@MainActor @Observable final class ScriptWindowSession {
    struct Presentation: Identifiable {
        let id = UUID()
        let title: String
        let context: HelperRuntimeContext
        let scripts: [TavernScript]
        let scriptLabels: [String: String]
        let preferredScope: ScriptScope
        let initialScriptID: String?
        let resourceScope: HelperResourceCacheScope
    }

    var presentation: Presentation?
    @ObservationIgnored private var resourceContext: HelperRuntimeContext?
    @ObservationIgnored private var cachedResourceScope = HelperResourceCacheScope()

    func resourceScope(for context: HelperRuntimeContext, store: AppStore? = nil) -> HelperResourceCacheScope {
        if resourceContext != context {
            cachedResourceScope = HelperResourceCacheScope()
            resourceContext = context
        }
        if let store, ScriptRuntimeDocument.isStableContext(context, store: store) {
            let pool = ScriptRuntimeDocument.pool(store: store, context: context)
            if let scope = pool.resourceScope(for: pool.lease(for: context.conversationID)) { cachedResourceScope = scope }
        }
        return cachedResourceScope
    }

    /// The same source catalogue drives background execution and native windows.
    static func runnableScripts(store: AppStore, context: HelperRuntimeContext) -> [TavernScript] {
        store.availableRuntimeScripts(context: context, excludingPresentedSource: true)
    }

    static func availableScripts(store: AppStore, context: HelperRuntimeContext) -> [TavernScript] {
        store.availableRuntimeScripts(context: context)
    }

    static func request(store: AppStore, context: HelperRuntimeContext, scripts: [TavernScript], title: String,
                        preferredScope: ScriptScope? = nil, resourceScope: HelperResourceCacheScope? = nil) -> Presentation {
        let scripts = orderedScripts(store: store, context: context, scripts: scripts)
        let preferredScope = preferredScope ?? scripts.first.map { sourceScope(for: $0) } ?? (context.presetID == nil ? .character : .preset)
        // Launch labels need names for these sources, never a flattened copy of
        // every imported card/preset in the management catalogue.
        var sources: [String: String] = [:]
        for script in scripts {
            let source = sourceIdentifier(for: script.id)
            guard sources[source] == nil else { continue }
            let parts = source.split(separator: ":", maxSplits: 1)
            let id = parts.count == 2 ? UUID(uuidString: String(parts[1])) : nil
            if source == "settings" { sources[source] = String(localized: "全局设置") }
            else if parts.first == "preset", let preset = store.state.presets.first(where: { $0.id == id }) {
                sources[source] = String(localized: "预设 · \(preset.name)")
            } else if parts.first == "character", let character = store.state.characters.first(where: { $0.id == id }) {
                sources[source] = String(localized: "角色 · \(character.name)")
            } else if parts.first == "plugin", let plugin = store.pluginManager.plugins.first(where: { $0.id == id }) {
                sources[source] = String(localized: "插件 · \(plugin.name)")
            }
        }
        let labels = Dictionary(uniqueKeysWithValues: scripts.map { script in
            (script.id, "\(sources[sourceIdentifier(for: script.id)] ?? script.scope.title) · \(script.name)")
        })
        return Presentation(title: title, context: context, scripts: scripts, scriptLabels: labels,
                            preferredScope: preferredScope,
                            initialScriptID: scripts.first(where: { sourceScope(for: $0) == preferredScope })?.id,
                            resourceScope: resourceScope ?? HelperResourceCacheScope())
    }

    /// Called only by an explicit native launch action, before SwiftUI creates
    /// the visible browser. Its source has already left the background set.
    static func prepareRequest(store: AppStore, context: HelperRuntimeContext, scripts: [TavernScript], title: String,
                               preferredScope: ScriptScope? = nil, resourceScope: HelperResourceCacheScope? = nil) -> Presentation {
        let request = Self.request(store: store, context: context, scripts: scripts, title: title,
                                   preferredScope: preferredScope, resourceScope: resourceScope)
        if let initialScriptID = request.initialScriptID {
            store.setManualScriptPresentation(scriptID: initialScriptID, conversationID: context.conversationID)
        }
        return request
    }

    func present(store: AppStore, context: HelperRuntimeContext, scripts: [TavernScript], title: String) {
        let requestedIDs = Set(scripts.map(\.id))
        let available = Self.runnableScripts(store: store, context: context).filter { requestedIDs.contains($0.id) }
        guard !available.isEmpty else { return }
        presentation = Self.prepareRequest(store: store, context: context, scripts: available, title: title,
                                           preferredScope: context.presetID == nil ? .character : .preset,
                                           resourceScope: resourceScope(for: context, store: store))
    }

    /// A chat opens the card's own UI first. Within each source, prefer a
    /// discovered window over a library; discovery never removes candidates.
    private static func orderedScripts(store: AppStore, context: HelperRuntimeContext, scripts: [TavernScript]) -> [TavernScript] {
        let priorities = store.scriptWindowPriorities(in: scripts, runtimeID: context.conversationID)
        let sourceOrder: [ScriptScope] = context.presetID == nil ? [.character, .preset, .global] : [.preset, .character, .global]
        // Reuse the exact source-change classification used by the automatic
        // card tool, with live reports/buttons taking precedence.
        return sourceOrder.flatMap { scope in
            let sources = scripts.filter { sourceScope(for: $0) == scope }
            return sources.enumerated().sorted { left, right in
                let lhs = priorities[left.element.id] ?? 3, rhs = priorities[right.element.id] ?? 3
                return lhs == rhs ? left.offset < right.offset : lhs < rhs
            }.map { $0.element }
        }
    }

    static func sourceScope(for script: TavernScript) -> ScriptScope {
        if script.id.hasPrefix("character:") { return .character }
        if script.id.hasPrefix("preset:") { return .preset }
        return .global
    }

    /// Native source identity, rather than DOM ownership heuristics, bounds a
    /// visible document. All scripts belonging to one card/preset retain their
    /// synchronous dependencies; unrelated cards, presets and plugins cannot
    /// create windows in that document, even through parent.$ or remote code.
    static func sourceIdentifier(for scriptID: String) -> String {
        let parts = scriptID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count >= 2, ["character", "preset", "plugin"].contains(String(parts[0])) {
            return parts.prefix(2).joined(separator: ":")
        }
        if scriptID.hasPrefix("settings:") { return "settings" }
        return scriptID
    }

    func stop(context: HelperRuntimeContext) {
        if presentation?.context == context { presentation = nil }
        if resourceContext == context {
            cachedResourceScope = HelperResourceCacheScope()
            resourceContext = nil
        }
    }
}

/// A source owns its complete parent document independently of the sheet that
/// presents it. Standalone presets use a separate foreground pool.
@MainActor final class ScriptRuntimeDocument: ConversationSessionCacheRuntime {
    static func isStableContext(_ context: HelperRuntimeContext, store: AppStore) -> Bool {
        if let presetID = context.presetID {
            return presetID == context.conversationID && store.state.presets.contains(where: { $0.id == presetID })
        }
        return store.state.conversations.contains(where: { $0.id == context.conversationID })
    }

    static func pool(store: AppStore, context: HelperRuntimeContext) -> ConversationSessionCache {
        context.presetID == nil ? store.conversationSessionCache : store.presetRuntimeSessionCache
    }

    struct Identity: Equatable {
        let context: HelperRuntimeContext
        let source: String
        let scripts: [TavernScript]
        let characterID: UUID?
        let presetID: UUID?
        let settings: TavernHelperConfiguration
        let appearance: ChatAppearance
        let theme: AppTheme

        init?(browser: HelperBrowserView) {
            self.init(browser: browser, presetID: browser.context.presetID
                      ?? browser.store.preset(for: browser.context.conversationID)?.id)
        }

        init?(browser: HelperBrowserView, presetID: UUID?) {
            let store = browser.store, context = browser.context
            guard context.messageID == nil, ScriptRuntimeDocument.isStableContext(context, store: store),
                  let first = browser.scripts.first else { return nil }
            let source = ScriptWindowSession.sourceIdentifier(for: first.id)
            guard browser.scripts.allSatisfy({ ScriptWindowSession.sourceIdentifier(for: $0.id) == source }),
                  browser.scripts.reduce(0, { $0 + $1.content.utf8.count }) <= 16 * 1_024 * 1_024 else { return nil }
            self.context = context
            self.source = source
            scripts = browser.scripts
            characterID = context.presetID == nil ? store.state.conversations.first(where: { $0.id == context.conversationID })?.characterID : nil
            self.presetID = context.presetID ?? presetID
            settings = Self.executionSettings(store.runtimeConfiguration)
            appearance = store.chatAppearance
            theme = store.theme
        }

        var cacheKey: String { "script-source:\(source)" }
        func isCurrent(in store: AppStore) -> Bool {
            guard ScriptRuntimeDocument.isStableContext(context, store: store),
                  context.presetID != nil || store.state.conversations.first(where: { $0.id == context.conversationID })?.characterID == characterID,
                  (context.presetID ?? store.preset(for: context.conversationID)?.id) == presetID,
                  Self.executionSettings(store.runtimeConfiguration) == settings,
                  store.chatAppearance == appearance, store.theme == theme else { return false }
            let available: [TavernScript]
            if let presetID = context.presetID {
                available = store.activePresetScripts(presetID: presetID)
            } else {
                // Parking validates the captured source without changing the
                // newly visible chat's selection or its projection cache.
                available = RuntimeScriptProjectionCache().all(
                    globalTrees: store.state.importedSettings?.tavernHelperGlobalScriptTrees ?? [],
                    preset: store.state.presets.first(where: { $0.id == presetID }),
                    character: store.state.characters.first(where: { $0.id == characterID }),
                    plugins: store.pluginManager.plugins,
                    overrides: store.state.scriptEnabledOverrides, hidden: store.state.hiddenScriptIDs).runnable
            }
            return scripts == available.filter { ScriptWindowSession.sourceIdentifier(for: $0.id) == source }
        }

        private static func executionSettings(_ configuration: TavernHelperConfiguration) -> TavernHelperConfiguration {
            var configuration = configuration
            configuration.cachedConversationCount = 2
            return configuration
        }
    }

    let webView: WKWebView
    let coordinator: HelperBrowserView.Coordinator
    let resourceScope: HelperResourceCacheScope?
    let identity: Identity?
    var attachmentID: UUID?
    private weak var store: AppStore?
    private var parkingTask: Task<Void, Never>?
    private var parkingRevision: UInt64 = 0
    private var isReleased = false
    private var backgroundOwners: Set<UUID> = []

    init(browser: HelperBrowserView, identity: Identity?) {
        var browser = browser
        if browser.context.presetID == nil, browser.scripts.first?.id.hasPrefix("preset:") == true {
            browser.resourceCacheScope = HelperResourceCacheScope()
        }
        self.identity = identity
        store = browser.store
        resourceScope = browser.resourceCacheScope
        coordinator = browser.makeCoordinator()
        webView = browser.makeWebView(coordinator: coordinator)
    }

    func update(from browser: HelperBrowserView) {
        var configured = browser
        configured.resourceCacheScope = resourceScope
        configured.updateDocument(webView, coordinator: coordinator)
    }

    static func acquire(browser: HelperBrowserView) async -> ScriptRuntimeDocument {
        await acquire(browser: browser, identity: Identity(browser: browser))
    }

    static func acquire(browser: HelperBrowserView, identity: Identity?) async -> ScriptRuntimeDocument {
        if let identity {
            let pool = pool(store: browser.store, context: identity.context)
            let lease = pool.lease(for: identity.context.conversationID)
            if identity.context.presetID != nil { pool.markConversationUsed(lease) }
            if let active = pool.activeRuntime(for: lease, key: identity.cacheKey, as: ScriptRuntimeDocument.self),
               !active.isReleased, active.identity == identity, active.coordinator.canTransferScriptRuntime,
               pool.claimActiveRuntime(active, for: lease, key: identity.cacheKey) { return active }
            await pool.waitForPendingRuntime(for: lease, key: identity.cacheKey)
            if let retained = pool.takeRuntime(for: lease, key: identity.cacheKey, as: ScriptRuntimeDocument.self) {
                if retained.identity == identity, retained.coordinator.canRestoreScriptRuntime { return retained }
                retained.releaseRetainedRuntime()
            }
            if let active = pool.activeRuntime(for: lease, key: identity.cacheKey, as: ScriptRuntimeDocument.self),
               !active.isReleased {
                if active.identity == identity, active.coordinator.canTransferScriptRuntime { return active }
            }
        }
        let created = ScriptRuntimeDocument(browser: browser, identity: identity)
        if let identity {
            let pool = pool(store: browser.store, context: identity.context)
            pool.registerActiveRuntime(created, for: pool.lease(for: identity.context.conversationID), key: identity.cacheKey)
        }
        return created
    }

    func waitForPendingRetention() async { await parkingTask?.value }

    func activateBackground(ownerID: UUID) {
        parkingRevision &+= 1
        parkingTask?.cancel()
        parkingTask = nil
        backgroundOwners.insert(ownerID)
    }

    func releaseBackground(ownerID: UUID) {
        guard backgroundOwners.remove(ownerID) != nil else { return }
        if backgroundOwners.isEmpty {
            coordinator.managesNativeLifecycle = false
            if attachmentID == nil { detachAndRetain() }
        }
    }

    func retainIfUnclaimed() {
        if backgroundOwners.isEmpty, attachmentID == nil { detachAndRetain() }
    }

    func activate(attachmentID: UUID) {
        parkingRevision &+= 1
        parkingTask?.cancel()
        parkingTask = nil
        self.attachmentID = attachmentID
    }

    func detachAndRetain() {
        attachmentID = nil
        webView.removeFromSuperview()
        if !backgroundOwners.isEmpty, !isReleased {
            coordinator.detachPresentation()
            coordinator.presentedScriptIDs = nil
            coordinator.onRuntimeError = nil
            coordinator.onResourceFailureCountChange = nil
            coordinator.onResourceLoadProgressChange = nil
            if let overlay = webView as? ScriptOverlayWebView {
                overlay.onScriptWindowContentChange = nil
                overlay.onScriptWindowDocumentReady = nil
                overlay.setScriptWindowPresentation(scriptIDs: nil)
            }
            return
        }
        guard !isReleased, let identity, let store, coordinator.canRetainScriptRuntime else {
            releaseRetainedRuntime()
            return
        }
        let pool = Self.pool(store: store, context: identity.context)
        let lease = pool.lease(for: identity.context.conversationID)
        let reservation = pool.reserveRuntime(for: lease, key: identity.cacheKey)
        pool.stageRuntime(self, reservation: reservation)
        guard !isReleased, pool.isCurrent(reservation) else { return }
        parkingRevision &+= 1
        let revision = parkingRevision
        coordinator.stopObservation()
        coordinator.detachPresentation()
        parkingTask = Task { @MainActor [self] in
            defer { if parkingRevision == revision { parkingTask = nil } }
            let controller = ScriptWindowBrowserController()
            controller.coordinator = coordinator
            do {
                try await coordinator.flushNativeEvents()
                try await controller.flushPendingWrites()
                try Task.checkCancellation()
                guard !isReleased, parkingRevision == revision, coordinator.canRetainScriptRuntime, self.store === store,
                      pool.isCurrent(lease), pool.isCurrent(reservation), identity.isCurrent(in: store) else { throw CancellationError() }
                coordinator.parkMessageRuntime()
                guard await coordinator.parkedRuntimeHasNoPendingEvents(), !Task.isCancelled,
                      pool.retainRuntime(self, reservation: reservation) else { throw CancellationError() }
            } catch {
                pool.discardPendingRuntime(reservation: reservation)
                if parkingRevision == revision { releaseRetainedRuntime() }
            }
        }
    }

    func releaseRetainedRuntime() {
        guard !isReleased else { return }
        isReleased = true
        parkingTask?.cancel()
        parkingTask = nil
        attachmentID = nil
        backgroundOwners.removeAll()
        webView.removeFromSuperview()
        HelperBrowserView.destroyDocument(webView, coordinator: coordinator)
    }
}

struct ScriptRuntimeBrowserView: UIViewRepresentable {
    let browser: HelperBrowserView

    func makeUIView(context: Context) -> ScriptRuntimeDocumentHost { ScriptRuntimeDocumentHost() }

    func updateUIView(_ host: ScriptRuntimeDocumentHost, context: Context) {
        if let selected = browser.presentedScriptIDs {
            guard selected.contains(where: {
                browser.store.manualScriptID == $0 && browser.store.manualScriptConversationID == browser.context.conversationID
            }) else { host.detachDocument(); return }
        } else if let selected = browser.store.manualScriptID,
                  browser.store.manualScriptConversationID == browser.context.conversationID,
                  browser.scripts.contains(where: {
                      ScriptWindowSession.sourceIdentifier(for: $0.id) == ScriptWindowSession.sourceIdentifier(for: selected)
                  }) { host.detachDocument(); return }
        host.update(browser: browser)
    }

    static func dismantleUIView(_ host: ScriptRuntimeDocumentHost, coordinator: ()) { host.detachDocument() }
}

final class ScriptRuntimeDocumentHost: UIView {
    let attachmentID = UUID()
    var document: ScriptRuntimeDocument?
    private var pendingBrowser: HelperBrowserView?
    private var acquisitionTask: Task<Void, Never>?
    private var acquisitionRevision = UUID()

    func update(browser: HelperBrowserView) {
        let identity = ScriptRuntimeDocument.Identity(browser: browser)
        if let document, document.identity != identity { detachDocument() }
        if let pendingBrowser, ScriptRuntimeDocument.Identity(browser: pendingBrowser) != identity { detachDocument() }
        pendingBrowser = browser
        if document != nil { configureDocument(); return }
        guard acquisitionTask == nil else { return }
        let revision = acquisitionRevision
        acquisitionTask = Task { @MainActor [weak self] in
            let document = await ScriptRuntimeDocument.acquire(browser: browser, identity: identity)
            guard let self, !Task.isCancelled, acquisitionRevision == revision else {
                document.retainIfUnclaimed()
                return
            }
            acquisitionTask = nil
            self.document = document
            document.activate(attachmentID: attachmentID)
            configureDocument()
        }
    }

    private func configureDocument() {
        guard let document, let browser = pendingBrowser, document.attachmentID == attachmentID else { return }
        if document.webView.superview !== self {
            document.webView.removeFromSuperview()
            document.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(document.webView)
        }
        document.webView.frame = bounds
        document.update(from: browser)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let document, document.attachmentID == attachmentID,
              document.webView.superview === self else { return }
        document.webView.frame = bounds
    }

    func detachDocument() {
        acquisitionRevision = UUID()
        acquisitionTask?.cancel()
        acquisitionTask = nil
        pendingBrowser = nil
        guard let document else { return }
        self.document = nil
        guard document.attachmentID == attachmentID else { return }
        document.detachAndRetain()
    }
}

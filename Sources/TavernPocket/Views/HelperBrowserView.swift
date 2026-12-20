import SwiftUI
import WebKit

/// The visible window waits for author settings to reach native persistence
/// before destroying its document. The reference never owns the browser.
@MainActor final class ScriptWindowBrowserController {
    weak var coordinator: HelperBrowserView.Coordinator?

    func flushPendingWrites() async throws {
        guard let coordinator, coordinator.isReady, let webView = coordinator.webView else { return }
        let documentID = coordinator.documentID
        let encodedID = JSONValue.string(documentID).helperCompactJSON
        webView.endEditing(true)
        _ = try await webView.callAsyncJavaScript("""
        if (window.__tpDocumentID !== \(encodedID)) throw new Error(\(JSONValue.string(String(localized: "脚本页面已切换")).helperCompactJSON));
        const finishEditing = owner => {
          try {
            if (!owner.__tpContext) return;
            owner.document.activeElement?.blur?.();
            for (const frame of owner.document.querySelectorAll('iframe')) finishEditing(frame.contentWindow);
          } catch (_) {}
        };
        finishEditing(window);
        let timeout;
        try {
          return await Promise.race([
            (async () => {
              await window.__tpFlushNativeEvents?.();
              await window.__tpFlushHostSettings?.();
              await window.__tpFlushWrites?.();
              return true;
            })(),
            new Promise((_, reject) => {
              timeout = setTimeout(() => reject(new Error(\(JSONValue.string(String(localized: "保存等待超时，请重试或关闭")).helperCompactJSON))), 15000);
            })
          ]);
        } finally { clearTimeout(timeout); }
        """, arguments: [:], in: nil, contentWorld: .page)
        guard coordinator.documentID == documentID else { throw CancellationError() }
    }

    func reloadAfterSaving() async throws {
        guard let coordinator, coordinator.webView != nil else { throw CancellationError() }
        let documentID = coordinator.documentID
        try await flushPendingWrites()
        guard self.coordinator === coordinator, coordinator.documentID == documentID else { throw CancellationError() }
        coordinator.reloadAfterUserRequest()
    }
}

struct HelperBrowserView: UIViewRepresentable {
    let store: AppStore
    let context: HelperRuntimeContext
    let source: String
    var mode = "message"
    var scripts: [TavernScript] = []
    @Binding var height: CGFloat
    /// A visible script sheet uses the same iframe/parent-document contract as
    /// background scripts, with normal WebKit input instead of overlay hit areas.
    var presentedScriptIDs: [String]? = nil
    var scriptWindowController: ScriptWindowBrowserController? = nil
    var onScriptWindowContentChange: ((Bool) -> Void)? = nil
    var onRuntimeError: ((String?, String) -> Void)? = nil
    var onResourceFailureCountChange: ((Int) -> Void)? = nil
    var onResourceLoadProgressChange: ((HelperResourceLoadProgress) -> Void)? = nil
    var onContentReady: (() -> Void)? = nil
    var onContentFailure: (() -> Void)? = nil
    var onContentLoadingSlow: (() -> Void)? = nil
    var onMessageHeightChange: ((CGFloat, Bool) -> Void)? = nil
    var onMessagePresentationLayout: (() -> Void)? = nil
    var onMessageFocusChange: ((UIView, CGRect?) -> Void)? = nil
    var retainsSeededHeightUntilReady = false
    var messageHeightKey: ChatTranscriptLayoutContext.HTMLHeightKey? = nil
    var messageHeightOwnerID: UUID? = nil
    var documentCache: ChatMessageDocumentCache? = nil
    var resourceCacheScope: HelperResourceCacheScope? = nil
    /// A hidden action host exists only after an explicit native button tap.
    /// This permits presenting consent, never bypassing the resource setting.
    var isUserInitiatedRuntime = false
    var originalMessageContent: String? = nil

    private var effectiveMessagePolicy: MessageRenderingPolicy {
        let policy = documentCache?.renderingPolicy(context: context, store: store)
            ?? store.messageRenderingPolicy(context: context)
        return MessageRenderingPolicy(renderCodeBlocks: policy.renderCodeBlocks,
                                      scriptsEnabled: policy.scriptsEnabled && documentCache?.allowsInteraction(in: context) == true,
                                      renderMarkdown: policy.renderMarkdown)
    }

    var retainedDocumentKey: ChatMessageDocumentCache.Key? {
        guard mode == "message", documentCache?.allowsInteraction(in: context) == true, let messageID = context.messageID else { return nil }
        let policy = effectiveMessagePolicy
        return .init(conversationID: context.conversationID, messageID: messageID, variantID: context.messageVariantID,
                     source: source,
                     originalContent: originalMessageContent ?? store.state.conversations.first(where: { $0.id == context.conversationID })?.messages.first(where: { $0.id == messageID })?.content ?? "",
                     renderCodeBlocks: policy.renderCodeBlocks, scriptsEnabled: policy.scriptsEnabled, renderMarkdown: policy.renderMarkdown)
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(store: store, runtimeContext: context, height: $height)
        coordinator.documentCache = documentCache
        coordinator.retainedDocumentKey = retainedDocumentKey
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    private var effectiveResourceCacheScope: HelperResourceCacheScope? {
        if mode == "message", let documentCache {
            return documentCache.messageResourceScope(for: context.conversationID, store: store)
        }
        return resourceCacheScope
    }

    func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = AppEdition.allowsAuthorCode
        configuration.websiteDataStore = effectiveResourceCacheScope?.websiteDataStore ?? .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let webView: WKWebView = mode == "scriptOverlay"
            ? ScriptOverlayWebView(frame: .zero, configuration: configuration)
            : mode == "message" ? MessageHTMLWebView(frame: .zero, configuration: configuration)
            : WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = mode != "scriptOverlay"
        if mode == "message" || mode == "scriptOverlay" { webView.scrollView.pinchGestureRecognizer?.isEnabled = false }
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        (webView as? ScriptOverlayWebView)?.setScriptWindowPresentation(scriptIDs: presentedScriptIDs)
        Self.attachDocumentHost(webView, coordinator: coordinator, mode: mode)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        updateDocument(webView, coordinator: context.coordinator)
    }

    func updateDocument(_ webView: WKWebView, coordinator: Coordinator) {
        // Navigation can preserve the native host while the transcript session
        // destroys its document. Restore that host before loading a fresh page.
        if coordinator.webView !== webView {
            Self.attachDocumentHost(webView, coordinator: coordinator, mode: mode)
        }
        scriptWindowController?.coordinator = coordinator
        webView.isInspectable = store.isAdvancedDeveloperMode
        coordinator.height = $height
        coordinator.documentCache = documentCache
        coordinator.isUserInitiatedRuntime = isUserInitiatedRuntime
        coordinator.useResourceCacheScope(effectiveResourceCacheScope)
        coordinator.retainedDocumentKey = retainedDocumentKey
        coordinator.onContentReady = onContentReady
        coordinator.onContentFailure = onContentFailure
        coordinator.onContentLoadingSlow = onContentLoadingSlow
        coordinator.onMessageHeightChange = onMessageHeightChange
        coordinator.onMessagePresentationLayout = onMessagePresentationLayout
        coordinator.onMessageFocusChange = onMessageFocusChange
        coordinator.onRuntimeError = onRuntimeError
        coordinator.onResourceFailureCountChange = onResourceFailureCountChange
        let needsProgressReplay = coordinator.onResourceLoadProgressChange == nil && onResourceLoadProgressChange != nil
        coordinator.onResourceLoadProgressChange = onResourceLoadProgressChange
        (webView as? ScriptOverlayWebView)?.onScriptWindowContentChange = onScriptWindowContentChange
        let presentationChanged = coordinator.presentedScriptIDs != presentedScriptIDs
        coordinator.presentedScriptIDs = presentedScriptIDs
        (webView as? ScriptOverlayWebView)?.setScriptWindowPresentation(scriptIDs: presentedScriptIDs)
        let attachmentChanged = coordinator.boundAttachmentRevision != coordinator.attachmentRevision
        let bindingChanged = coordinator.messageHeightOwnerID != messageHeightOwnerID
        coordinator.boundAttachmentRevision = coordinator.attachmentRevision
        coordinator.retainsSeededHeightUntilReady = retainsSeededHeightUntilReady
        let layoutChanged = coordinator.messageHeightKey != messageHeightKey
        let measurementChanged = coordinator.updateMeasurementContext(key: messageHeightKey, ownerID: messageHeightOwnerID,
                                                                      renewingAttachment: attachmentChanged)
        let contextChanged = coordinator.rebind(store: store, runtimeContext: self.context)
        let settings = store.runtimeConfiguration
        let previousSettings = coordinator.settings
        // A background script runtime has no message to render. Resolving a
        // message policy here needlessly consults history/presentation caches.
        let nextMessagePolicy = mode == "message" ? effectiveMessagePolicy : coordinator.messagePolicy
        let messagePolicyChanged = mode == "message" && coordinator.messagePolicy != nextMessagePolicy
        coordinator.messagePolicy = nextMessagePolicy
        let policyChanged = previousSettings?.enabled != settings.enabled
            || (mode != "message" && previousSettings?.runScripts != settings.runScripts)
        let revokedPlugin = coordinator.scripts.contains { !store.allowsLoadedPluginScript($0) }
        let mustReload = contextChanged || coordinator.mode != mode || coordinator.source != source || policyChanged || messagePolicyChanged || revokedPlugin
        coordinator.settings = settings
        if !mustReload && coordinator.scripts != scripts {
            coordinator.scripts = scripts
            (webView as? ScriptOverlayWebView)?.clearInteractionRegions()
            if coordinator.isReady {
                let values = JSONValue.array(scripts.map { .object(["id": .string($0.id), "name": .string($0.name), "content": .string($0.content)]) }).helperCompactJSON
                webView.evaluateJavaScript(coordinator.documentScript("window.__tpSetScripts?.(\(values))"), completionHandler: nil)
            }
        }
        if mustReload {
            coordinator.source = source
            coordinator.mode = mode
            coordinator.settings = settings
            coordinator.scripts = scripts
            coordinator.recoveryAttempts = 0
            Self.loadDocument(webView, coordinator: coordinator)
        } else if !coordinator.isProcessTerminated && !coordinator.hasFailedMessageRuntime {
            if coordinator.isMessageRuntimeParked {
                coordinator.resumeMessageRuntime()
            } else if !coordinator.isResumingRetainedRuntime {
                coordinator.updateExternalResourcePolicy()
                coordinator.startObservation()
                if !coordinator.requiresRuntimeContext {
                    coordinator.queueSnapshot(.full(coordinator.currentSnapshotJSON()))
                }
            }
        }
        if presentationChanged && !mustReload { coordinator.openPresentedScripts() }
        coordinator.updateComposerObservation()
        coordinator.queueComposer()
        if measurementChanged && !mustReload { coordinator.refreshMessageHeight() }
        if (attachmentChanged || bindingChanged) && !mustReload && !layoutChanged { coordinator.replayContentState() }
        if needsProgressReplay { coordinator.publishResourceProgress(forceReplay: true) }
        HelperExternalResourceConsent.shared.resume()
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        destroyDocument(webView, coordinator: coordinator)
    }

    static func destroyDocument(_ webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.webView === webView else { return }
        webView.evaluateJavaScript("window.dispatchEvent(new Event('pagehide'))", completionHandler: nil)
        coordinator.invalidateDocument()
        coordinator.isProcessTerminated = false
        coordinator.documentAllowsExternalResources = false
        coordinator.stopObservation()
        coordinator.detachPresentation()
        (webView as? ScriptOverlayWebView)?.clearInteractionRegions()
        (webView as? ScriptOverlayWebView)?.detachOverlayGestures()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "tavernHelper", contentWorld: .page)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
        coordinator.webView = nil
        coordinator.source = nil
        // Stopping navigation alone does not stop an already loaded page's
        // timers. Replace its document when display eligibility ends.
        webView.loadHTMLString("", baseURL: nil)
    }

    private static func attachDocumentHost(_ webView: WKWebView, coordinator: Coordinator, mode: String) {
        webView.configuration.userContentController.addScriptMessageHandler(coordinator, contentWorld: .page, name: "tavernHelper")
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        if mode == "message" {
            // Keep WebKit's real inner overflow surfaces enabled. The message
            // gate gives unconsumed drags to the transcript without reloading.
            enforceMessageScrollOwnership(webView)
            webView.scrollView.delegate = coordinator
        }
        coordinator.webView = webView
    }

    fileprivate static func enforceMessageScrollOwnership(_ webView: WKWebView) {
        let scrollView = webView.scrollView
        if !scrollView.isScrollEnabled { scrollView.isScrollEnabled = true }
        if !scrollView.panGestureRecognizer.isEnabled { scrollView.panGestureRecognizer.isEnabled = true }
        scrollView.alwaysBounceVertical = false
        scrollView.bounces = false
        scrollView.showsVerticalScrollIndicator = false
    }

    private static func library(_ name: String, mainFrameOnly: Bool = false) -> WKUserScript {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil), let source = try? String(contentsOf: url, encoding: .utf8) else {
            return .init(source: "throw new Error('Missing bundled runtime: \(name)');", injectionTime: .atDocumentStart, forMainFrameOnly: mainFrameOnly)
        }
        return .init(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: mainFrameOnly)
    }
    private static let localizationLibrary = library("TavernLocalization.js")
    private static let scriptLibraries = [
        library("jquery-3.7.1.min.js"), library("lodash-4.17.21.min.js"),
        library("vue-3.5.44.global.prod.js"),
        library("zod-4.4.3.min.js"), library("yaml-2.9.1.min.js")
    ]
    private static let markdownLibrary = library("marked-15.0.12.umd.js")
    private static let highlightLibrary = library("highlight-11.11.1.min.js")
    private static let regexLibrary = library("TavernRegexEngine.js")
    private static let popupLibrary = library("TavernPopup.js")
    private static let bridgeLibrary = library("TavernHelperBridge.js")
    private static let hostModulesLibrary = library("TavernHostModules.js")
    private static let scriptHostLibrary = library("TavernScriptHost.js")
    private static let hostDataLibrary = library("TavernHostData.js")
    private static let exportLibrary = library("TavernResourceExport.js")
    private static let resourceObserverLibrary = library("TavernResourceObserver.js")
    private static let resourceNetworkingLibrary = library("TavernResourceNetworking.js")
    private static let overlayLibrary = library("TavernScriptOverlay.js")

    private static func themeHead(_ theme: JSONValue) -> String {
        let fields = ["main_text_color":"--SmartThemeBodyColor", "italics_text_color":"--SmartThemeEmColor",
                      "underline_text_color":"--SmartThemeUnderlineColor", "quote_text_color":"--SmartThemeQuoteColor",
                      "user_mes_blur_tint_color":"--SmartThemeUserMesBlurTintColor", "bot_mes_blur_tint_color":"--SmartThemeBotMesBlurTintColor",
                      "chat_tint_color":"--SmartThemeChatTintColor", "bold_text_color":"--tp-bold-text-color"]
        var declarations = fields.sorted(by: { $0.key < $1.key }).compactMap { field, variable in
            theme[field]?.stringValue.map { "\(variable):\($0)" }
        }
        declarations += ["--tp-message-font-size:\(theme["font_size"]?.doubleValue ?? 17)px",
                         "--tp-message-line-spacing:\(theme["line_spacing"]?.doubleValue ?? 3)px"]
        let defaults = ":root{\(declarations.joined(separator: ";"))}html,body{color:var(--SmartThemeBodyColor,CanvasText);font-size:var(--tp-message-font-size);line-height:calc(1.35em + var(--tp-message-line-spacing))}em,i{color:var(--SmartThemeEmColor,inherit)}u{color:var(--SmartThemeUnderlineColor,inherit);text-decoration-color:var(--SmartThemeUnderlineColor,currentColor)}blockquote,q{color:var(--SmartThemeQuoteColor,inherit)}strong,b{color:var(--tp-bold-text-color,inherit)}:where([data-tp-quote]){color:var(--SmartThemeQuoteColor,inherit)}"
        // A CSS string may contain tag-shaped author text. Keep it inside its
        // stylesheet instead of letting HTML's raw-text parser close the style.
        func safe(_ source: String) -> String { source.replacingOccurrences(of: "<", with: "\\3C ") }
        return "<style data-tp-theme-variables>\(safe(defaults))</style><style data-tp-custom-style>\(safe(theme["custom_css"]?.stringValue ?? ""))</style>"
    }

    private static func loadDocument(_ webView: WKWebView, coordinator: Coordinator) {
        guard let source = coordinator.source, let mode = coordinator.mode, let settings = coordinator.settings else { return }
        ChatDiagnostics.record("document.load")
        let scripts = coordinator.scripts, runtimeContext = coordinator.bridge.context
        let messageContent = mode == "message" ? MessageHTMLContent(source,
            renderCodeBlocks: coordinator.messagePolicy.renderCodeBlocks,
            renderMarkdown: coordinator.messagePolicy.renderMarkdown) : nil
        var documentSettings = settings
        documentSettings.runScripts = AppEdition.allowsAuthorCode && settings.enabled
            && (mode == "message" ? coordinator.messagePolicy.scriptsEnabled : settings.runScripts)
        // Source/policy changes can reload the same message and variant. They
        // still own a new document lifetime, including all queued native work.
        coordinator.invalidateDocument()
        if mode == "scriptOverlay", let store = coordinator.bridge.store {
            let selectedID = coordinator.bridge.scopedPresetID(in: store)
            let sourceID = scripts.first.flatMap { script -> UUID? in
                let source = ScriptWindowSession.sourceIdentifier(for: script.id)
                guard source.hasPrefix("preset:") else { return nil }
                return UUID(uuidString: String(source.dropFirst("preset:".count)))
            }
            coordinator.presetBinding = .document(sourceID ?? selectedID)
            if let sourceID, sourceID != selectedID { documentSettings.runScripts = false }
        } else {
            coordinator.presetBinding = .current
        }
        coordinator.documentAllowsExternalResources = documentSettings.mayLoadExternalResources
        webView.stopLoading()
        (webView as? ScriptOverlayWebView)?.clearInteractionRegions()
        webView.configuration.userContentController.removeAllUserScripts()
        let mayPresentConsent = mode == "message"
            ? coordinator.documentCache?.allowsInteraction(in: runtimeContext) == true
            : mode == "scriptOverlay" && (coordinator.presentedScriptIDs != nil || coordinator.isUserInitiatedRuntime)
        if mayPresentConsent, let store = coordinator.bridge.store,
           HelperExternalResourceConsent.shared.shouldRequestInitialAccess(store: store),
           MessageHTMLContent.hasExternalResourceReferences(source)
            || scripts.contains(where: { MessageHTMLContent.hasExternalResourceReferences($0.content) }) {
            // Do not execute an author's remote module once with a denying CSP
            // and then ask after initialization has already failed. Keep the
            // native page mounted while its one global decision is pending.
            coordinator.navigation = webView.loadHTMLString(
                "<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><body style=\"margin:0;background:transparent\"></body>",
                baseURL: URL(string: "https://tavern-pocket.invalid/"))
            coordinator.isAwaitingResourceConsent = true
            coordinator.stopObservation()
            coordinator.requestExternalResource(nil, type: "initial-dependencies", preflight: true)
            return
        }
        coordinator.startObservation()
        let initialSnapshot = coordinator.currentSnapshotJSON(refresh: true)
        let localContext = JSONValue.object([
            "messageUUID": runtimeContext.messageID.map { .string($0.uuidString) } ?? .null,
            "messageVariantUUID": runtimeContext.messageVariantID.map { .string($0.uuidString) } ?? .null,
            "scriptID": runtimeContext.scriptID.map(JSONValue.string) ?? .null
        ]).helperCompactJSON
        let scriptJSON = JSONValue.array(scripts.map { .object(["id": .string($0.id), "name": .string($0.name), "content": .string($0.content)]) }).helperCompactJSON
        let documentMode = messageContent?.usesNativeParser == true ? "native" : "markdown"
        // Native HTML is already in the loaded document. Only Markdown and
        // standalone script mode need a second source string in the JS heap.
        let bootstrapSource = messageContent?.usesNativeParser == true ? "" : source
        let htmlCodePolicy = JSONValue.object([
            "languages": .array(MessageHTMLContent.htmlCodeLanguages.map(JSONValue.string)),
            "enabled": .bool(coordinator.messagePolicy.renderCodeBlocks),
            "markdownEnabled": .bool(coordinator.messagePolicy.renderMarkdown),
            "tagPattern": .string(MessageHTMLContent.htmlTagPattern),
            "htmlPrefix": .string(MessageHTMLContent.htmlCodePrefix),
            "highlightLimit": .number(Double(CodeSyntaxHighlighter.highlightLimit)),
            "autoHighlightLimit": .number(Double(CodeSyntaxHighlighter.autoHighlightLimit)),
            "autoHighlightLanguages": .array(CodeSyntaxHighlighter.autoHighlightLanguages.map(JSONValue.string))
        ]).helperCompactJSON
        let overlayRevision = (webView as? ScriptOverlayWebView)?.interactionLayoutRevision ?? 0
        let presentedIDs = coordinator.presentedScriptIDs.map { JSONValue.array($0.map(JSONValue.string)).helperCompactJSON } ?? "null"
        let initial = "window.__tpInitialState=\(initialSnapshot);window.__tpContext=\(localContext);window.__tpDocumentID=\(JSONValue.string(coordinator.documentID).helperCompactJSON);window.__tpMeasurementRevision=\(coordinator.measurementRevision);window.__tpOverlayLayoutRevision=\(overlayRevision);window.__tpSource=\(JSONValue.string(bootstrapSource).helperCompactJSON);window.__tpMode=\(JSONValue.string(mode).helperCompactJSON);window.__tpDocumentMode=\(JSONValue.string(documentMode).helperCompactJSON);window.__tpOverlayEnabled=\(mode == "scriptOverlay");window.__tpScriptWindowActive=\(coordinator.presentedScriptIDs != nil);window.__tpPresentedScriptIDs=\(presentedIDs);window.__tpRunScripts=\(documentSettings.runScripts);window.__tpExternalResourcesAllowed=\(documentSettings.mayLoadExternalResources);window.__tpManagedScripts=\(scriptJSON);window.__tpComposerEnabled=\(documentSettings.runScripts && runtimeContext.presetID == nil);window.__tpComposerState=\(coordinator.composerValue().helperCompactJSON);"
        webView.configuration.userContentController.addUserScript(.init(source: AppLocalization.javaScriptBootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView.configuration.userContentController.addUserScript(Self.localizationLibrary)
        if AppEdition.allowsExternalResources {
            // A read-only observer also covers opaque/sandboxed resource documents.
            // Its document receipt does not grant them any Helper or fetch authority.
            let resourceDocument = "Object.defineProperty(window,'__tpResourceDocument',{value:\(JSONValue.string(coordinator.documentID).helperCompactJSON)});"
            webView.configuration.userContentController.addUserScript(.init(source: resourceDocument, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            webView.configuration.userContentController.addUserScript(Self.resourceObserverLibrary)
        }
        let scriptInitialization = "window.__tpNativeLifecycleManaged=\(coordinator.managesNativeLifecycle);window.__tpBackgroundInitializationRequested=\(coordinator.requestsScriptInitialization);"
        webView.configuration.userContentController.addUserScript(.init(source: initial + scriptInitialization, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.configuration.userContentController.addUserScript(.init(source: "window.__tpWindowActionPattern=\(JSONValue.string(ScriptFloatingWindowAction.namePattern).helperCompactJSON);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.configuration.userContentController.addUserScript(.init(source: MessageHTMLContent.htmlCodePolicyBootstrap(htmlCodePolicy), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // Keep the bundled sources identical across documents so WebKit can
        // reuse compiled code; never concatenate the entire chat into a library.
        if documentSettings.runScripts {
            for script in Self.scriptLibraries { webView.configuration.userContentController.addUserScript(script) }
            webView.configuration.userContentController.addUserScript(Self.popupLibrary)
        }
        if documentSettings.runScripts || (mode == "message" && messageContent?.usesNativeParser != true) { webView.configuration.userContentController.addUserScript(Self.markdownLibrary) }
        webView.configuration.userContentController.addUserScript(Self.highlightLibrary)
        webView.configuration.userContentController.addUserScript(Self.regexLibrary)
        webView.configuration.userContentController.addUserScript(Self.hostModulesLibrary)
        webView.configuration.userContentController.addUserScript(Self.scriptHostLibrary)
        webView.configuration.userContentController.addUserScript(Self.hostDataLibrary)
        webView.configuration.userContentController.addUserScript(Self.bridgeLibrary)
        if documentSettings.runScripts {
            webView.configuration.userContentController.addUserScript(Self.resourceNetworkingLibrary)
            webView.configuration.userContentController.addUserScript(Self.exportLibrary)
        }
        if mode == "scriptOverlay" { webView.configuration.userContentController.addUserScript(Self.overlayLibrary) }
        coordinator.navigation = webView.loadHTMLString(Self.document(settings: documentSettings, content: messageContent, isScriptOverlay: mode == "scriptOverlay", theme: coordinator.bridge.store?.chatAppearanceValue ?? .object([:])), baseURL: URL(string: "https://tavern-pocket.invalid/"))
        coordinator.startContentDeadline()
        coordinator.snapshot = initialSnapshot
        coordinator.appliedSnapshot = initialSnapshot
    }

    private static func document(settings: TavernHelperConfiguration, content: MessageHTMLContent?, isScriptOverlay: Bool, theme: JSONValue) -> String {
        let policy = MessageHTMLContent.securityPolicy(runScripts: settings.runScripts, allowExternalResources: settings.mayLoadExternalResources)
        var supportHead = """
        <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=5">
        <meta name="color-scheme" content="light dark">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <style data-tp-default-style>html{color-scheme:light dark;color:CanvasText}html,body{margin:0;padding:0;background:transparent;font:-apple-system-body;line-height:1.45;overflow-wrap:anywhere}body{display:flow-root}#tp-content{display:flow-root;min-width:0}img,video,canvas,svg{max-width:100%}iframe{max-width:100%;border:0}iframe[data-tp-message-document]{display:block;width:100%;height:100px}pre{white-space:pre-wrap;overflow-x:auto}table{max-width:100%;display:block;overflow:auto}p:first-child{margin-top:0}p:last-child{margin-bottom:0}.hljs-keyword,.hljs-built_in,.hljs-selector-tag,.hljs-section{color:light-dark(#7940a0,#dca2ed)}.hljs-string,.hljs-regexp,.hljs-addition{color:light-dark(#246b35,#8acc93)}.hljs-number,.hljs-literal,.hljs-symbol{color:light-dark(#195caa,#8bbdf0)}.hljs-comment,.hljs-quote{color:GrayText}.hljs-title,.hljs-attr,.hljs-name,.hljs-type,.hljs-meta{color:light-dark(#895308,#eac176)}button,input,select,textarea{font:inherit}a{color:LinkText}</style>
        """
        supportHead += themeHead(theme)
        if settings.runScripts { supportHead += "<script>window.__tpMountImports?.();window.__tpMountComposer?.()</script>" }
        if isScriptOverlay {
            supportHead += "<style>html,body{width:100%;height:100%;overflow:hidden;background:transparent!important}#tp-content{display:none}iframe[data-tp-script-id]{position:absolute;inset:0;width:100%;height:100%;margin:0;border:0;background:transparent;clip-path:path('M0 0Z')}</style>"
        }
        return (content ?? MessageHTMLContent("")).document(supportHead: supportHead)
    }

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
        private struct StaticSnapshotInput: Equatable {
            let conversationID: UUID
            let appearance: ChatAppearance
            let theme: AppTheme
            let serializedTheme: String?
        }
        private(set) var bridge: TavernHelperBridge
        private var session: HelperSnapshotSession?
        private var staticSnapshotInput: StaticSnapshotInput?
        private var staticSnapshotJSON = "{}"
        var isUserInitiatedRuntime = false
        var isAwaitingResourceConsent = false
        var documentID = "" { didSet { signalRuntimeChange() } }
        var navigation: WKNavigation?
        private var acceptsInitialMessageNavigation = true
        weak var webView: WKWebView?
        weak var documentCache: ChatMessageDocumentCache?
        // Entry preparation can remain mounted while the native list borrows
        // this document. Keep only a weak fallback for an unfinished page.
        weak var messagePreparationHost: UIView?
        var isMessagePresentedForPreparation: Bool {
            (webView?.superview as? HelperMessageDocumentHost)?.isPreparation == true
        }
        var retainedDocumentKey: ChatMessageDocumentCache.Key?
        var attachmentRevision: UInt64 = 0
        var boundAttachmentRevision: UInt64?
        var height: Binding<CGFloat>
        var source: String?
        var mode: String?
        var snapshot: String?
        var appliedSnapshot: String?
        var messagePolicy = MessageRenderingPolicy(renderCodeBlocks: false, scriptsEnabled: false)
        var settings: TavernHelperConfiguration?
        var documentAllowsExternalResources = false
        var scripts: [TavernScript] = []
        var managesNativeLifecycle = false {
            didSet {
                guard oldValue != managesNativeLifecycle else { return }
                webView?.evaluateJavaScript(documentScript("window.__tpNativeLifecycleManaged=\(managesNativeLifecycle)"), completionHandler: nil)
            }
        }
        var requestsScriptInitialization = false
        var presentedScriptIDs: [String]?
        private let resourceExporter = HelperResourceExporter()
        private let resourceNetworking = HelperResourceNetworking()
        private var resourceCacheScope: HelperResourceCacheScope?
        private var resourceRequestTasks: [String: UUID] = [:]
        private let resourceLoadTracker = HelperResourceLoadTracker()
        private var resourceProgressTask: Task<Void, Never>?
        private var resourceWatchdog: Task<Void, Never>?
        private var publishedResourceProgress: HelperResourceLoadProgress?
        var isReady = false { didSet { signalRuntimeChange() } }
        var isContentReady = false
        var onContentReady: (() -> Void)?
        var onContentFailure: (() -> Void)?
        var onContentLoadingSlow: (() -> Void)?
        var onMessageHeightChange: ((CGFloat, Bool) -> Void)?
        var onMessagePresentationLayout: (() -> Void)?
        var onMessageFocusChange: ((UIView, CGRect?) -> Void)?
        var onRuntimeError: ((String?, String) -> Void)?
        var onResourceFailureCountChange: ((Int) -> Void)?
        var onResourceLoadProgressChange: ((HelperResourceLoadProgress) -> Void)?
        var retainsSeededHeightUntilReady = false
        var messageHeightKey: ChatTranscriptLayoutContext.HTMLHeightKey?
        var messageHeightOwnerID: UUID?
        private(set) var measurementRevision = 0
        private var hasContentFailure = false
        var recoveryAttempts = 0
        var isProcessTerminated = false { didSet { signalRuntimeChange() } }
        private var isLoadingSlow = false
        private var subscription: UUID?
        private var eventSubscription: UUID?
        private var pendingFloatingWindowScriptIDs: Set<String> = []
        private var isDeliveringFloatingWindows = false
        private var updateTask: Task<Void, Never>?
        private weak var composer: ChatComposerState?
        private var composerSubscription: UUID?
        private var composerUpdateTask: Task<Void, Never>?
        private var appliedComposer: JSONValue?
        private var pendingComposer: JSONValue?
        private var heightUpdateTask: Task<Void, Never>?
        private var pendingHeight: CGFloat?
        private var lastMeasuredHeight: CGFloat?
        private var lastMeasuredRevision: Int?
        private var confirmedMeasurementRevision: Int?
        private struct MessagePresentationReceipt: Equatable {
            let documentID: String
            let attachmentRevision: UInt64
            let measurementRevision: Int
            let ownerID: UUID?
        }
        private struct MessageHeightReceipt {
            let presentation: MessagePresentationReceipt
            let height: CGFloat
            let confirmed: Bool
        }
        private var publishedMessageHeight: MessageHeightReceipt?
        private var publishedMessageReady: MessagePresentationReceipt?
        private var messagePresentationReceipt: MessagePresentationReceipt {
            .init(documentID: documentID, attachmentRevision: attachmentRevision,
                  measurementRevision: measurementRevision, ownerID: messageHeightOwnerID)
        }
        var isAwaitingMessagePresentationConfirmation: Bool {
            mode == "message" && isContentReady && !hasContentFailure && !isProcessTerminated
                && (isMessageRuntimeParked || isResumingRetainedRuntime
                    || confirmedMeasurementRevision != measurementRevision || !acceptsMessageMeasurement)
        }
        private var messageViewport = ChatMessageViewportState()
        var retainedMessageHeight: CGFloat? { messageViewport.retainedHeight }
        func messagePresentationSize(in hostSize: CGSize) -> CGSize { messageViewport.presentationSize(in: hostSize) }
        private var heightRefreshTask: Task<Void, Never>?
        private var heightRefreshReceipt: MessagePresentationReceipt?
        private var contentDeadline: Task<Void, Never>?
        private(set) var isMessageRuntimeParked = false { didSet { signalRuntimeChange() } }
        private var parkingRevision: UInt64 = 0
        private var resumeRuntimeTask: Task<Void, Never>? { didSet { signalRuntimeChange() } }
        var isResumingRetainedRuntime: Bool { resumeRuntimeTask != nil }
        private var resumeRuntimeFailed = false { didSet { signalRuntimeChange() } }
        private var runtimeWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
        private final class RetainedRuntimeInspection {
            private var continuation: CheckedContinuation<Bool, Never>?
            private var result: Bool?
            var timeoutTask: Task<Void, Never>?

            func begin(_ continuation: CheckedContinuation<Bool, Never>) {
                if let result { continuation.resume(returning: result) }
                else { self.continuation = continuation }
            }

            func complete(_ result: Bool) {
                guard self.result == nil else { return }
                self.result = result
                timeoutTask?.cancel()
                timeoutTask = nil
                continuation?.resume(returning: result)
                continuation = nil
            }
        }
        var tasks: [UUID: Task<Void, Never>] = [:]
        var canRetainMessageRuntime: Bool {
            mode == "message" && isReady && isContentReady && !hasContentFailure
                && !isProcessTerminated && !isMessageRuntimeParked && !isResumingRetainedRuntime
                && webView?.isLoading == false && tasks.isEmpty
                && resourceLoadTracker.progress.pendingCount == 0
        }
        var canRestoreMessageRuntime: Bool {
            isMessageRuntimeParked && isReady && isContentReady && !hasContentFailure && !isProcessTerminated
        }
        var hasFailedMessageRuntime: Bool { mode == "message" && (hasContentFailure || isProcessTerminated) }
        var canRetainScriptRuntime: Bool {
            mode == "scriptOverlay" && isReady && !hasContentFailure && !isProcessTerminated
                && !isMessageRuntimeParked && webView?.isLoading == false && tasks.isEmpty
                && resourceLoadTracker.progress.pendingCount == 0 && !isDeliveringFloatingWindows
        }
        var canRestoreScriptRuntime: Bool {
            mode == "scriptOverlay" && isMessageRuntimeParked && isReady && !hasContentFailure && !isProcessTerminated
        }
        var canTransferScriptRuntime: Bool {
            mode == "scriptOverlay" && !hasContentFailure && !isProcessTerminated
        }
        func useResourceCacheScope(_ scope: HelperResourceCacheScope?) {
            guard resourceCacheScope !== scope else { return }
            resourceNetworking.useCacheScope(scope)
            resourceCacheScope = scope
        }
        init(store: AppStore, runtimeContext: HelperRuntimeContext, height: Binding<CGFloat>) {
            bridge = TavernHelperBridge(store: store, context: runtimeContext)
            self.height = height
        }

        var presetBinding: TavernHelperBridge.PresetBinding = .current

        func rebind(store: AppStore, runtimeContext: HelperRuntimeContext) -> Bool {
            guard bridge.store !== store || bridge.context != runtimeContext else { return false }
            stopObservation()
            invalidateDocument()
            bridge = TavernHelperBridge(store: store, context: runtimeContext)
            snapshot = nil; appliedSnapshot = nil
            return true
        }

        func invalidateDocument() {
            parkingRevision &+= 1
            resumeRuntimeTask?.cancel(); resumeRuntimeTask = nil
            if isMessageRuntimeParked { webView?.setAllMediaPlaybackSuspended(false, completionHandler: nil) }
            isMessageRuntimeParked = false
            resumeRuntimeFailed = false
            isAwaitingResourceConsent = false
            HelperExternalResourceConsent.shared.cancel(documentID: documentID)
            if let store = bridge.store {
                HelperScriptControls.shared(store: store).removeButtons(conversationID: bridge.context.conversationID,
                                                                       documentID: documentID)
            }
            removeFloatingWindowReport()
            resourceExporter.invalidate()
            resourceNetworking.cancelAll()
            resourceRequestTasks.removeAll()
            resourceLoadTracker.reset()
            resourceProgressTask?.cancel(); resourceProgressTask = nil
            resourceWatchdog?.cancel(); resourceWatchdog = nil
            publishedResourceProgress = nil
            if mode == "message", let webView { onMessageFocusChange?(webView, nil) }
            documentID = UUID().uuidString
            publishResourceProgress()
            if eventSubscription != nil { registerEventObservation() }
            navigation = nil
            acceptsInitialMessageNavigation = true
            pendingFloatingWindowScriptIDs.removeAll()
            isDeliveringFloatingWindows = false
            isReady = false
            isContentReady = false
            hasContentFailure = false
            isLoadingSlow = false
            (webView as? MessageHTMLWebView)?.allowsRootHorizontalScrolling = false
            (webView as? MessageHTMLWebView)?.allowsRootVerticalScrolling = false
            contentDeadline?.cancel(); contentDeadline = nil
            lastMeasuredHeight = nil
            lastMeasuredRevision = nil
            confirmedMeasurementRevision = nil
            messageViewport.resetContent()
            heightRefreshTask?.cancel(); heightRefreshTask = nil
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
            cancelHeightUpdate()
            updateTask?.cancel(); updateTask = nil
            composerUpdateTask?.cancel(); composerUpdateTask = nil; appliedComposer = nil; pendingComposer = nil
            appliedSnapshot = nil
        }

        func reloadAfterUserRequest() {
            guard let webView else { return }
            recoveryAttempts = 0
            HelperBrowserView.loadDocument(webView, coordinator: self)
        }

        /// WebKit can evaluate a queued call after a replacement document has
        /// begun loading. Check identity inside the page as well as in Swift.
        func documentScript(_ script: String) -> String {
            "if(window.__tpDocumentID===\(JSONValue.string(documentID).helperCompactJSON)){\(script)}"
        }

        /// Only the current document's concise error is surfaced in its native
        /// window. Never echo stack traces, arbitrary console data or URL tokens.
        private func reportRuntimeError(_ value: String, scriptID: String? = nil, authorLog: Bool = false) {
            guard mode == "scriptOverlay", onRuntimeError != nil else { return }
            let firstLine = value.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !firstLine.isEmpty else { return }
            if authorLog, firstLine.range(of: #"^(?:(?:\w*Error)(?::|\s)|资源载入失败：|HTML 脚本执行失败|Resource loading failed|HTML script execution failed|\[error\])"#,
                                         options: [.regularExpression, .caseInsensitive]) == nil { return }
            onRuntimeError?(scriptID, ScriptErrorSummary.message(firstLine))
        }

        func publishResourceProgress(forceReplay: Bool = false) {
            if forceReplay { publishedResourceProgress = nil }
            updateResourceWatchdog()
            guard resourceProgressTask == nil, resourceLoadTracker.progress != publishedResourceProgress else { return }
            let expectedDocument = documentID
            resourceProgressTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(80)) }
                catch { return }
                guard let self, self.documentID == expectedDocument else { return }
                self.resourceProgressTask = nil
                let progress = self.resourceLoadTracker.progress
                guard progress != self.publishedResourceProgress else { return }
                self.publishedResourceProgress = progress
                self.onResourceFailureCountChange?(progress.failedCount)
                self.onResourceLoadProgressChange?(progress)
            }
        }

        private func updateResourceWatchdog() {
            guard resourceLoadTracker.progress.isLoading else {
                resourceWatchdog?.cancel(); resourceWatchdog = nil
                return
            }
            guard resourceWatchdog == nil, let delay = resourceLoadTracker.nextStallDelay else { return }
            let expectedDocument = documentID
            resourceWatchdog = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: delay, tolerance: .milliseconds(250)) }
                catch { return }
                guard !Task.isCancelled, let self, self.documentID == expectedDocument else { return }
                self.resourceWatchdog = nil
                self.resourceLoadTracker.markStalled()
                self.publishResourceProgress()
            }
        }

        private var canLoadExternalResources: Bool {
            documentAllowsExternalResources && bridge.store?.runtimeConfiguration.mayLoadExternalResources == true
        }

        /// A saved grant applies to every resource and managed document. CSP
        /// cannot be loosened in place, so an older blocked document reloads
        /// once; revocation still tightens a living document immediately.
        func updateExternalResourcePolicy() {
            guard !isProcessTerminated, let store = bridge.store, let webView else { return }
            if store.runtimeConfiguration.mayLoadExternalResources {
                if !documentAllowsExternalResources {
                    settings = store.runtimeConfiguration
                    HelperBrowserView.loadDocument(webView, coordinator: self)
                }
                return
            }
            resourceNetworking.cancelAll(discardCache: documentAllowsExternalResources)
            guard documentAllowsExternalResources else { return }
            documentAllowsExternalResources = false
            let scripts = mode == "message" ? messagePolicy.scriptsEnabled : settings?.runScripts == true
            let policy = JSONValue.string(MessageHTMLContent.securityPolicy(runScripts: scripts, allowExternalResources: false)).helperCompactJSON
            webView.evaluateJavaScript(documentScript("window.__tpExternalResourcesAllowed=false;{const restrict=owner=>{try{const meta=owner.document.createElement('meta');meta.httpEquiv='Content-Security-Policy';meta.content=\(policy);owner.document.head.appendChild(meta);for(let index=0;index<owner.frames.length;index++)restrict(owner.frames[index]);}catch(_){}};restrict(window);}"), completionHandler: nil)
        }

        func requestExternalResource(_ url: URL?, type: String, preflight: Bool = false) {
            guard AppEdition.allowsExternalResources, !canLoadExternalResources, let store = bridge.store, let webView,
                  store.runtimeConfiguration.enabled,
                  mode == "message" ? store.runtimeConfiguration.renderHTML : store.runtimeConfiguration.runScripts,
                  mode != "message" || documentCache?.allowsInteraction(in: bridge.context) == true else { return }
            let expectedDocument = documentID
            let isCurrent: @MainActor () -> Bool = { [weak self] in
                guard let self, self.documentID == expectedDocument, self.webView != nil,
                      let store = self.bridge.store, store.runtimeConfiguration.enabled else { return false }
                if self.mode == "message" {
                    return store.runtimeConfiguration.renderHTML
                        && self.documentCache?.allowsInteraction(in: self.bridge.context) == true
                }
                return store.runtimeConfiguration.runScripts
            }
            let reload: @MainActor () -> Void = { [weak self, weak webView] in
                guard let self, let webView, self.documentID == expectedDocument,
                      let store = self.bridge.store else { return }
                self.settings = store.runtimeConfiguration
                HelperBrowserView.loadDocument(webView, coordinator: self)
            }
            if preflight {
                HelperExternalResourceConsent.shared.requestInitialAccess(documentID: expectedDocument, store: store, from: webView,
                                                                           allowsTransparentView: mode == "message" || isUserInitiatedRuntime,
                                                                           isCurrent: isCurrent, reload: reload)
            } else if let url {
                HelperExternalResourceConsent.shared.request(documentID: expectedDocument, store: store, from: webView,
                                                             url: url, resourceType: type, allowsTransparentView: mode == "message" || isUserInitiatedRuntime,
                                                             isCurrent: isCurrent, reload: reload)
            }
        }

        var requiresRuntimeContext: Bool {
            guard !isProcessTerminated, !isAwaitingResourceConsent, let mode, let settings, settings.enabled else { return false }
            return mode == "message" ? messagePolicy.scriptsEnabled : settings.runScripts
        }

        /// Plain HTML only needs styling and measurement. Construct the complete
        /// chat/preset projection only for a document executing author scripts.
        func currentSnapshotJSON(refresh: Bool = false) -> String {
            if requiresRuntimeContext, let store = bridge.store {
                let session = session ?? HelperSnapshotSession.shared(store: store,
                    conversationID: bridge.context.conversationID, presetID: bridge.context.presetID)
                self.session = session
                if refresh { session.refresh() }
                return session.json
            }
            let input = bridge.store.map { StaticSnapshotInput(conversationID: bridge.context.conversationID,
                appearance: $0.chatAppearance, theme: $0.theme, serializedTheme: messageHeightKey?.themeJSON) }
            if let input, staticSnapshotInput == input { return staticSnapshotJSON }
            staticSnapshotInput = input
            staticSnapshotJSON = JSONValue.object([
                "chatID": .string(bridge.context.conversationID.uuidString),
                "theme": bridge.store?.chatAppearanceValue ?? .object([:]),
                "messages": .array([]), "scopes": .object([:]), "scripts": .array([])
            ]).helperCompactJSON
            return staticSnapshotJSON
        }

        private func signalRuntimeChange() {
            for waiter in runtimeWaiters.values { waiter.yield(()) }
        }

        private var runtimeIsAvailable: Bool {
            isReady && !isMessageRuntimeParked && resumeRuntimeTask == nil
        }

        private func waitForRuntimeAvailability() async throws {
            try Task.checkCancellation()
            let expectedDocument = documentID
            if !runtimeIsAvailable, !isProcessTerminated, !resumeRuntimeFailed {
                let id = UUID()
                let (changes, waiter) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                runtimeWaiters[id] = waiter
                let timeout = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    waiter.finish()
                }
                defer {
                    timeout.cancel()
                    runtimeWaiters[id] = nil
                    waiter.finish()
                }
                for await _ in changes {
                    if runtimeIsAvailable || documentID != expectedDocument || isProcessTerminated || resumeRuntimeFailed { break }
                }
            }
            try Task.checkCancellation()
            guard runtimeIsAvailable, documentID == expectedDocument, !isProcessTerminated, !resumeRuntimeFailed else {
                throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
            }
        }

        func startScriptInitialization() async throws {
            requestsScriptInitialization = true
            try await waitForRuntimeAvailability()
            let expectedDocument = documentID
            guard let webView else { throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。")) }
            _ = try await webView.callAsyncJavaScript("""
            if (window.__tpDocumentID !== expectedDocumentID || typeof window.__tpStartScriptInitialization !== 'function') throw new Error('Script runtime is unavailable');
            window.__tpNativeLifecycleManaged = lifecycleManaged;
            return window.__tpStartScriptInitialization();
            """, arguments: ["expectedDocumentID": expectedDocument, "scriptIDs": scripts.map(\.id), "lifecycleManaged": managesNativeLifecycle], in: nil, contentWorld: .page)
            try Task.checkCancellation()
            guard documentID == expectedDocument, !isProcessTerminated else {
                throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
            }
        }

        func waitForScriptInitialization() async throws {
            try await startScriptInitialization()
            let expectedDocument = documentID
            guard let webView else { throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。")) }
            _ = try await webView.callAsyncJavaScript("""
            if (window.__tpDocumentID !== expectedDocumentID) throw new Error('Script runtime is unavailable');
            return await window.__tpAwaitScriptInitialization(scriptIDs);
            """, arguments: ["expectedDocumentID": expectedDocument, "scriptIDs": scripts.map(\.id)], in: nil, contentWorld: .page)
            try Task.checkCancellation()
            guard documentID == expectedDocument, !isProcessTerminated else {
                throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
            }
        }

        func flushNativeEvents(requiresInitialization: Bool = true) async throws {
            if requiresInitialization { try await waitForScriptInitialization() }
            else { try await waitForRuntimeAvailability() }
            guard let webView else { throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。")) }
            let expectedDocument = documentID
            let conversationID = bridge.context.conversationID
            let archive = bridge.store?.chatGenerationLogs
            let log = archive?.runtimeLog(in: conversationID)
            let token = archive?.startRuntime(log: log, conversationID: conversationID, documentID: expectedDocument)
            defer { archive?.endRuntime(token, conversationID: conversationID, documentID: expectedDocument) }
            let current = currentSnapshotJSON(refresh: requiresRuntimeContext)
            let snapshotID = session?.value["runtimeSnapshotID"]?.stringValue ?? ""
            let revision = session?.value["runtimeRevision"]?.intValue ?? -1
            if snapshot == current, appliedSnapshot != current {
                updateTask?.cancel()
                updateTask = nil
            }
            _ = try await webView.callAsyncJavaScript("""
            if (window.__tpDocumentID !== expectedDocumentID) throw new Error('Script document changed');
            window.__tpFlushSnapshot(snapshotJSON,snapshotID,revision);
            let timeout;
            try {
              return await Promise.race([
                (async () => {
                  await window.__tpFlushNativeEvents();
                  await window.__tpFlushHostSettings?.();
                  await window.__tpFlushWrites?.();
                  return true;
                })(),
                new Promise((_, reject) => { timeout = setTimeout(() => reject(new Error('Script event processing timed out')), 15000); })
              ]);
            } finally { clearTimeout(timeout); }
            """, arguments: ["expectedDocumentID": expectedDocument, "snapshotJSON": current,
                             "snapshotID": snapshotID, "revision": revision], in: nil, contentWorld: .page)
            try Task.checkCancellation()
            guard documentID == expectedDocument, !isProcessTerminated else {
                throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
            }
            if snapshot == current { appliedSnapshot = current }
        }

        func startObservation() {
            guard !isMessageRuntimeParked else { return }
            guard requiresRuntimeContext, let store = bridge.store else {
                if subscription != nil || eventSubscription != nil || session != nil { stopObservation() }
                return
            }
            if subscription == nil {
                let session = session ?? HelperSnapshotSession.shared(store: store,
                    conversationID: bridge.context.conversationID, presetID: bridge.context.presetID)
                self.session = session
                subscription = session.subscribe { [weak self] delivery in self?.queueSnapshot(delivery) }
            }
            if eventSubscription == nil {
                registerEventObservation()
                if isReady, mode == "scriptOverlay" {
                    webView?.evaluateJavaScript(documentScript("void window.__tpRestoreScriptGlobals?.()"), completionHandler: nil)
                }
            }
        }

        private func registerEventObservation() {
            if let eventSubscription { HelperRuntimeEventHub.shared.unregister(eventSubscription) }
            eventSubscription = nil
            guard let store = bridge.store else { return }
            let observedDocument = documentID
            eventSubscription = HelperRuntimeEventHub.shared.register(store: store, conversationID: bridge.context.conversationID, documentID: documentID) { [weak self] event, arguments -> [JSONValue]? in
                guard let self, let webView = self.webView, self.documentID == observedDocument,
                      !self.isMessageRuntimeParked else { return nil }
                if self.mode == "scriptOverlay", event == "tp-overlay-open" {
                    self.pendingFloatingWindowScriptIDs.formUnion(arguments.first?.arrayValue?.compactMap(\.stringValue) ?? [])
                    try await self.deliverPendingFloatingWindows()
                    return nil
                }
                guard self.isReady else { return nil }
                let document = JSONValue.string(self.documentID).helperCompactJSON
                if event == TavernHelperBridge.promptInjectionCollection {
                    let response: Any?
                    do {
                        response = try await webView.callAsyncJavaScript("""
                        if (window.__tpDocumentID !== expectedDocumentID) return;
                        return JSON.stringify(await window.__tpCollectPromptInjections?.() ?? []);
                        """, arguments: ["expectedDocumentID": observedDocument], in: nil, contentWorld: .page)
                    } catch {
                        guard self.documentID == observedDocument, self.isReady, !self.isMessageRuntimeParked else { return nil }
                        throw error
                    }
                    guard self.documentID == observedDocument, self.isReady, !self.isMessageRuntimeParked,
                          let json = response as? String else { return nil }
                    return try JSONDecoder().decode([JSONValue].self, from: Data(json.utf8))
                }
                if event == "__tp-script-button-status" {
                    guard let payload = arguments.first else { return nil }
                    let expectedDocument = self.documentID
                    let response = try await webView.callAsyncJavaScript(
                        "if(window.__tpDocumentID!==\(document))return;return JSON.stringify(window.__tpScriptButtonRuntimeStatus?.(\(payload.helperCompactJSON))??null);",
                        arguments: [:], in: nil, contentWorld: .page)
                    guard self.documentID == expectedDocument, self.isReady,
                          let encoded = response as? String, let data = encoded.data(using: .utf8),
                          let receipt = try? JSONDecoder().decode(JSONValue.self, from: data),
                          receipt["documentID"]?.stringValue == expectedDocument else { return nil }
                    return [receipt]
                }
                if event == "__tp-script-button-action" {
                    guard let payload = arguments.first, let requestID = payload["requestID"]?.stringValue else { return nil }
                    let expectedDocument = self.documentID
                    let payloadJSON = payload.helperCompactJSON
                    let snapshot = self.currentSnapshotJSON(refresh: true)
                    let response = try await webView.callAsyncJavaScript("if(window.__tpDocumentID!==\(document))return;window.__tpUpdate?.(\(snapshot),true);return JSON.stringify(await window.__tpInvokeScriptButton?.(\(payloadJSON)));", arguments: [:], in: nil, contentWorld: .page)
                    guard self.documentID == expectedDocument, self.isReady,
                          let encoded = response as? String, let data = encoded.data(using: .utf8),
                          let receipt = try? JSONDecoder().decode(JSONValue.self, from: data),
                          receipt["requestID"]?.stringValue == requestID,
                          receipt["documentID"]?.stringValue == expectedDocument,
                          receipt["handled"]?.intValue != nil else {
                        throw HelperBridgeError.unavailable(String(localized: "脚本运行页面已变化，无法确认本次执行结果。"))
                    }
                    return [receipt]
                }
                let expectedDocument = self.documentID
                if Self.eventsWithOptionalListeners.contains(event) {
                    let skipped = try await webView.callAsyncJavaScript("""
                    if (window.__tpDocumentID !== expectedDocumentID) return false;
                    let listeners;
                    try { listeners = window.__tpHasEventListenersDeep?.(eventName); }
                    catch (_) { return false; }
                    if (listeners !== false) return false;
                    await window.__tpFlushWrites?.();
                    return true;
                    """, arguments: ["expectedDocumentID": expectedDocument, "eventName": event], in: nil, contentWorld: .page)
                    guard self.documentID == expectedDocument, self.isReady, !self.isMessageRuntimeParked else { return nil }
                    if (skipped as? Bool) == true { return nil }
                }
                let eventJSON = JSONValue.string(event).helperCompactJSON
                let argumentsJSON = JSONValue.array(arguments).helperCompactJSON
                let snapshot = self.currentSnapshotJSON(refresh: true)
                let result = try await webView.callAsyncJavaScript("""
                if (window.__tpDocumentID !== \(document)) return;
                window.__tpUpdate?.(\(snapshot), true);
                const result = await window.__tpEmitLocal?.(\(eventJSON), ...\(argumentsJSON));
                await window.__tpFlushWrites?.();
                if (\(eventJSON) === 'js_generation_requested' && result?.[1] === 'generate') {
                    await window.__tpResolveGenerationPromptFilters?.(result[2]);
                }
                return JSON.stringify(result ?? null);
                """, arguments: [:], in: nil, contentWorld: .page)
                guard self.documentID == expectedDocument, self.isReady,
                      let json = result as? String, let data = json.data(using: .utf8) else { return nil }
                return try? JSONDecoder().decode([JSONValue].self, from: data)
            }
        }

        private static let eventsWithOptionalListeners: Set<String> = [
            "GENERATION_AFTER_COMMANDS",
            "js_stream_token_received_fully", "js_stream_token_received_incrementally",
            "js_reasoning_token_received_fully", "js_reasoning_token_received_incrementally"
        ]

        private func deliverPendingFloatingWindows() async throws {
            guard isReady, !isDeliveringFloatingWindows, let webView else { return }
            let document = documentID
            isDeliveringFloatingWindows = true
            defer { if documentID == document { isDeliveringFloatingWindows = false } }
            while isReady, documentID == document {
                pendingFloatingWindowScriptIDs.formIntersection(Set(scripts.map(\.id)))
                guard !pendingFloatingWindowScriptIDs.isEmpty else { return }
                let requested = pendingFloatingWindowScriptIDs
                pendingFloatingWindowScriptIDs.subtract(requested)
                let ids = JSONValue.array(requested.sorted().map(JSONValue.string)).helperCompactJSON
                do {
                    _ = try await webView.callAsyncJavaScript(documentScript("return await window.__tpEmitLocal?.('tp-overlay-open', \(ids));"), arguments: [:], in: nil, contentWorld: .page)
                } catch {
                    if documentID == document { pendingFloatingWindowScriptIDs.formUnion(requested) }
                    throw error
                }
            }
        }

        func openPresentedScripts() {
            guard mode == "scriptOverlay", let presentedScriptIDs else { return }
            pendingFloatingWindowScriptIDs.formUnion(presentedScriptIDs)
            Task { @MainActor [weak self] in
                do { try await self?.deliverPendingFloatingWindows() }
                catch { self?.bridge.store?.appendHelperLog(error.localizedDescription) }
            }
        }

        func stopObservation() {
            removeFloatingWindowReport()
            if let subscription { session?.unsubscribe(subscription) }
            if let eventSubscription { HelperRuntimeEventHub.shared.unregister(eventSubscription) }
            subscription = nil
            eventSubscription = nil
            session = nil
            updateTask?.cancel()
            updateTask = nil
            if let composerSubscription { composer?.unsubscribe(composerSubscription) }
            composerSubscription = nil; composer = nil
            composerUpdateTask?.cancel(); composerUpdateTask = nil; appliedComposer = nil; pendingComposer = nil
        }

        func updateComposerObservation() {
            guard !isMessageRuntimeParked else { return }
            guard requiresRuntimeContext, bridge.context.presetID == nil, let current = bridge.store?.chatComposer else {
                if let composerSubscription { composer?.unsubscribe(composerSubscription) }
                composerSubscription = nil; composer = nil
                return
            }
            if composer !== current || composerSubscription == nil {
                if let composerSubscription { composer?.unsubscribe(composerSubscription) }
                composer = current
                composerSubscription = current.subscribe { [weak self] in self?.queueComposer() }
                queueComposer()
            }
        }

        func composerValue() -> JSONValue {
            guard let store = bridge.store, let webView else { return .object(["available": .bool(false)]) }
            var value = (requiresRuntimeContext && bridge.context.presetID == nil ? store.chatComposer.value(conversationID: bridge.context.conversationID) { rect in
                rect == .zero ? .zero : webView.convert(rect, from: nil)
            } : .object(["available": .bool(false)])).objectValue ?? [:]
            // CSS vh in a self-sizing message must describe the stable host
            // viewport, rather than feed the message's last height back into itself.
            let measuredViewport = mode == "message" ? messageHeightKey?.windowHeight : webView.bounds.height
            let viewportHeight = measuredViewport.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                ?? webView.window?.bounds.height ?? 0
            value["layoutViewportHeight"] = .number(Double(viewportHeight))
            value["overlayHost"] = .bool(mode == "scriptOverlay")
            return .object(value)
        }

        private func removeFloatingWindowReport() {
            guard let store = bridge.store else { return }
            HelperScriptControls.shared(store: store).removeFloatingScripts(runtimeID: bridge.context.conversationID, reporterID: documentID)
        }

        func queueComposer() {
            guard isReady, !isMessageRuntimeParked else { return }
            // Static HTML receives only viewport geometry. It never reads the
            // native input, and unchanged state never creates another timer.
            let value = composerValue()
            guard value != (pendingComposer ?? appliedComposer) else { return }
            pendingComposer = value
            scheduleComposerUpdate()
        }

        private func scheduleComposerUpdate() {
            guard composerUpdateTask == nil, pendingComposer != nil else { return }
            let expectedDocument = documentID
            composerUpdateTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(24))
                guard !Task.isCancelled, let self, self.documentID == expectedDocument, self.isReady else { return }
                defer {
                    if !Task.isCancelled, self.documentID == expectedDocument {
                        self.composerUpdateTask = nil
                        self.scheduleComposerUpdate()
                    }
                }
                guard let value = self.pendingComposer else { return }
                self.pendingComposer = nil
                guard self.appliedComposer != value else { return }
                self.appliedComposer = value
                _ = try? await self.webView?.evaluateJavaScript(self.documentScript("window.__tpUpdateComposer?.(\(value.helperCompactJSON))"))
            }
        }

        func cancelHeightUpdate() {
            heightUpdateTask?.cancel(); heightUpdateTask = nil; pendingHeight = nil
        }

        func detachPresentation() {
            cancelHeightUpdate()
            height = .constant(retainedMessageHeight ?? height.wrappedValue)
            onContentReady = nil
            onContentFailure = nil
            onContentLoadingSlow = nil
            onMessageHeightChange = nil
            onMessagePresentationLayout = nil
            onMessageFocusChange = nil
            messageHeightOwnerID = nil
        }

        func updateMeasurementContext(key: ChatTranscriptLayoutContext.HTMLHeightKey?, ownerID: UUID?,
                                      renewingAttachment: Bool = false) -> Bool {
            let layoutChanged = messageHeightKey != key
            let ownerChanged = messageHeightOwnerID != ownerID
            messageHeightKey = key
            messageHeightOwnerID = ownerID
            // Keep the rendered size, but reject queued reports belonging to a
            // detached/zero-size host when the page moves into another cell.
            guard layoutChanged || renewingAttachment || ownerChanged else { return false }
            measurementRevision += 1
            lastMeasuredRevision = nil
            confirmedMeasurementRevision = nil
            // A document survives width/theme changes. Queued measurements do
            // not: otherwise the previous layout can poison the new cache key.
            cancelHeightUpdate()
            if layoutChanged { lastMeasuredHeight = nil }
            heightRefreshTask?.cancel(); heightRefreshTask = nil
            return true
        }

        func suspendMessagePresentation() {
            guard mode == "message" else { return }
            if messageViewport.detach() { measurementRevision += 1 }
            lastMeasuredRevision = nil
            confirmedMeasurementRevision = nil
            cancelHeightUpdate()
            heightRefreshTask?.cancel(); heightRefreshTask = nil
        }

        /// Parking preserves the loaded DOM, but gives it no native session,
        /// input, events, callbacks or outstanding native work while offscreen.
        func parkMessageRuntime() {
            guard mode == "message" || mode == "scriptOverlay" else { return }
            isMessageRuntimeParked = true
            parkingRevision &+= 1
            resumeRuntimeTask?.cancel(); resumeRuntimeTask = nil
            resumeRuntimeFailed = false
            HelperExternalResourceConsent.shared.cancel(documentID: documentID)
            isAwaitingResourceConsent = false
            stopObservation()
            suspendMessagePresentation()
            detachPresentation()
            documentCache = nil
            resourceExporter.invalidate()
            resourceNetworking.cancelAll()
            resourceRequestTasks.removeAll()
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
            resourceProgressTask?.cancel(); resourceProgressTask = nil
            resourceWatchdog?.cancel(); resourceWatchdog = nil
            contentDeadline?.cancel(); contentDeadline = nil
            onRuntimeError = nil
            onResourceFailureCountChange = nil
            onResourceLoadProgressChange = nil
            (webView as? ScriptOverlayWebView)?.onScriptWindowContentChange = nil
            (webView as? ScriptOverlayWebView)?.onScriptWindowDocumentReady = nil
            (webView as? ScriptOverlayWebView)?.setScriptWindowPresentation(scriptIDs: nil)
            (webView as? ScriptOverlayWebView)?.clearInteractionRegions()
            pendingFloatingWindowScriptIDs.removeAll()
            webView?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }

        private var canResumeRetainedRuntime: Bool {
            if mode == "message" { return documentCache?.allowsInteraction(in: bridge.context) == true }
            guard mode == "scriptOverlay", let store = bridge.store,
                  store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else { return false }
            return presentedScriptIDs == nil || presentedScriptIDs?.contains(where: {
                store.manualScriptID == $0 && store.manualScriptConversationID == bridge.context.conversationID
            }) == true
        }

        func parkedRuntimeHasNoPendingEvents() async -> Bool {
            guard isMessageRuntimeParked, let webView else { return false }
            let expected = documentID, expectedParking = parkingRevision
            let inspection = RetainedRuntimeInspection()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    inspection.begin(continuation)
                    guard !Task.isCancelled else { inspection.complete(false); return }
                    inspection.timeoutTask = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(5)) }
                        catch { return }
                        inspection.complete(false)
                    }
                    webView.callAsyncJavaScript(
                        "if(window.__tpDocumentID!==documentID)return false;return window.__tpHasPendingNativeEvents?.() !== true;",
                        arguments: ["documentID": expected], in: nil, in: .page, completionHandler: { [weak self] result in
                            guard let self, self.documentID == expected, self.parkingRevision == expectedParking,
                                  self.isMessageRuntimeParked, case .success(let value) = result else {
                                inspection.complete(false)
                                return
                            }
                            inspection.complete((value as? Bool) == true)
                        })
                }
            } onCancel: {
                Task { @MainActor in inspection.complete(false) }
            }
        }

        /// Refresh synchronous Helper reads before reopening native calls.
        /// Reuse retains actual readiness; the new host still requests a real
        /// measurement before receiving its content-ready callback.
        func resumeMessageRuntime() {
            guard isMessageRuntimeParked, !resumeRuntimeFailed, resumeRuntimeTask == nil, let webView,
                  canResumeRetainedRuntime else { return }
            let expectedDocument = documentID, expectedParking = parkingRevision
            let current = currentSnapshotJSON(refresh: requiresRuntimeContext)
            resumeRuntimeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if documentID == expectedDocument, parkingRevision == expectedParking { resumeRuntimeTask = nil }
                }
                do {
                    _ = try await webView.evaluateJavaScript(documentScript("window.__tpUpdate?.(\(current),true)"))
                    try Task.checkCancellation()
                    guard documentID == expectedDocument, parkingRevision == expectedParking,
                          canResumeRetainedRuntime else { return }
                    snapshot = current
                    appliedSnapshot = current
                    isMessageRuntimeParked = false
                    _ = try await webView.evaluateJavaScript(documentScript("window.__tpUpdate?.(\(current),false,\(managesNativeLifecycle))"))
                    try Task.checkCancellation()
                    guard documentID == expectedDocument, parkingRevision == expectedParking,
                          canResumeRetainedRuntime else { return }
                    webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                    if let overlay = webView as? ScriptOverlayWebView {
                        overlay.setScriptWindowPresentation(scriptIDs: presentedScriptIDs)
                        overlay.synchronizeScriptWindowPresentation()
                    }
                    updateExternalResourcePolicy()
                    startObservation()
                    updateComposerObservation()
                    queueComposer()
                    resumeRuntimeTask = nil
                    refreshMessageHeight()
                    onMessagePresentationLayout?()
                    openPresentedScripts()
                } catch {
                    guard documentID == expectedDocument, parkingRevision == expectedParking, !Task.isCancelled else { return }
                    resumeRuntimeFailed = true
                    isContentReady = false
                    hasContentFailure = true
                    onContentFailure?()
                }
            }
        }

        func messagePresentationDidLayout() {
            guard mode == "message", let webView, webView.window != nil else { return }
            HelperExternalResourceConsent.shared.resume()
            guard messageViewport.attach(size: webView.bounds.size) else { return }
            measurementRevision += 1
            lastMeasuredRevision = nil
            confirmedMeasurementRevision = nil
            cancelHeightUpdate()
            refreshMessageHeight()
            if !isContentReady, contentDeadline == nil { startContentDeadline() }
        }

        private var acceptsMessageMeasurement: Bool {
            guard mode == "message" else { return true }
            guard let webView else { return false }
            return messageViewport.acceptsMeasurement(size: webView.bounds.size, isInWindow: webView.window != nil)
        }

        private func queueHeight(_ value: CGFloat) {
            guard value.isFinite, acceptsMessageMeasurement else { return }
            pendingHeight = value
            lastMeasuredHeight = value
            lastMeasuredRevision = measurementRevision
            if mode == "message", retainsSeededHeightUntilReady,
               confirmedMeasurementRevision != measurementRevision { return }
            guard heightUpdateTask == nil else { return }
            let expectedDocument = documentID, expectedRevision = measurementRevision
            heightUpdateTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(32))
                guard !Task.isCancelled, let self else { return }
                defer { self.heightUpdateTask = nil; self.pendingHeight = nil }
                guard self.documentID == expectedDocument, self.measurementRevision == expectedRevision, self.acceptsMessageMeasurement,
                      let value = self.pendingHeight else { return }
                self.publishHeight(value, confirmed: self.isContentReady
                    && self.confirmedMeasurementRevision == expectedRevision)
            }
        }

        private func publishHeight(_ value: CGFloat, confirmed: Bool) {
            if mode == "message", confirmed { messageViewport.confirm(height: value) }
            if mode == "message", let onMessageHeightChange {
                let receipt = messagePresentationReceipt
                if let previous = publishedMessageHeight, previous.presentation == receipt,
                   previous.height == value, previous.confirmed || !confirmed { return }
                publishedMessageHeight = .init(presentation: receipt, height: value, confirmed: confirmed)
                onMessageHeightChange(value, confirmed)
            } else if abs(height.wrappedValue - value) > 1 {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { height.wrappedValue = value }
            }
        }

        func refreshMessageHeight() {
            // Sending this to about:blank before the bootstrap is ready loses
            // the new revision when the navigation installs its initial state.
            guard mode == "message", !isMessageRuntimeParked, !isResumingRetainedRuntime,
                  isReady, messageHeightKey != nil, acceptsMessageMeasurement else { return }
            let receipt = messagePresentationReceipt
            if heightRefreshTask != nil, heightRefreshReceipt == receipt { return }
            heightRefreshTask?.cancel()
            heightRefreshReceipt = receipt
            let expectedDocument = documentID, expectedKey = messageHeightKey, expectedOwner = messageHeightOwnerID
            let expectedRevision = measurementRevision
            heightRefreshTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.heightRefreshReceipt == receipt {
                        self.heightRefreshTask = nil
                        self.heightRefreshReceipt = nil
                    }
                }
                await Task.yield()
                guard !Task.isCancelled, self.documentID == expectedDocument,
                      self.messageHeightKey == expectedKey, self.messageHeightOwnerID == expectedOwner,
                      self.measurementRevision == expectedRevision, self.acceptsMessageMeasurement, let webView = self.webView else { return }
                // Let the host's new width and theme reach WebKit, then request
                // an explicit confirmation even when the measured height matches.
                let document = JSONValue.string(expectedDocument).helperCompactJSON
                _ = try? await webView.callAsyncJavaScript(self.documentScript("""
                    if ((window.__tpMeasurementRevision ?? 0) > \(expectedRevision)) return;
                    window.__tpMeasurementRevision = \(expectedRevision);
                    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
                    if (window.__tpDocumentID !== \(document) || window.__tpMeasurementRevision !== \(expectedRevision)) return;
                    await window.__tpRefreshMessageHeight?.();
                    """), arguments: [:], in: nil, contentWorld: .page)
            }
        }

        func queueSnapshot(_ delivery: HelperSnapshotSession.Delivery) {
            guard !isMessageRuntimeParked else { return }
            let json = delivery.json
            guard snapshot != json else { return }
            snapshot = json
            guard isReady else { return }
            updateTask?.cancel()
            let expectedDocument = documentID
            updateTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.documentID == expectedDocument, self.isReady,
                      let json = self.snapshot, self.appliedSnapshot != json else { return }
                self.appliedSnapshot = json
                if delivery.isStream {
                    let accepted = try? await self.webView?.evaluateJavaScript(self.documentScript("window.__tpApplyStreamSnapshot?.(\(json))"))
                    // A coalesced full update, a reload, or an RPC reply may
                    // change the document's baseline. Recover with one current
                    // full snapshot only when JavaScript explicitly rejects it.
                    guard (accepted as? Bool) == false, !Task.isCancelled, !self.isMessageRuntimeParked,
                          self.documentID == expectedDocument, self.isReady, self.snapshot == json else { return }
                    let full = self.currentSnapshotJSON(refresh: true)
                    self.appliedSnapshot = full
                    _ = try? await self.webView?.evaluateJavaScript(self.documentScript("window.__tpUpdate?.(\(full),false,\(self.managesNativeLifecycle))"))
                } else {
                    _ = try? await self.webView?.evaluateJavaScript(self.documentScript("window.__tpUpdate?.(\(json),false,\(self.managesNativeLifecycle))"))
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let body = message.body as? [String: Any], let method = body["method"] as? String,
                  let rawArguments = body["args"] as? [Any] else { replyHandler(nil, String(localized: "无效的桥接消息")); return }
            guard let webView, message.webView === webView,
                  body["documentID"] as? String == documentID else { replyHandler(nil, String(localized: "原页面已重新加载")); return }
            guard !isMessageRuntimeParked else {
                replyHandler(nil, String(localized: "消息已收起或脚本运行已关闭")); return
            }
            guard hasCurrentPluginAuthorization else {
                replyHandler(nil, String(localized: "插件权限已变更，请重新打开页面。")); return
            }
            if method == "externalResourceBlocked" {
                guard let payload = rawArguments.first as? [String: Any],
                      let rawURL = payload["url"] as? String, rawURL.utf8.count <= 8_192,
                      let url = URL(string: rawURL), HelperExternalResourceConsent.isRemote(url) else {
                    replyHandler(nil, String(localized: "无效的外部资源请求")); return
                }
                requestExternalResource(url, type: String((payload["resourceType"] as? String ?? "").prefix(80)))
                replyHandler(NSNull(), nil)
                return
            }
            if method == "resourceLoadStatus" {
                guard let payload = rawArguments.first as? [String: Any],
                      resourceLoadTracker.receiveLegacy(payload) else {
                    replyHandler(nil, String(localized: "无效的资源状态报告")); return
                }
                publishResourceProgress()
                replyHandler(NSNull(), nil)
                return
            }
            if method == "resourceLoadStatusBatch" {
                guard let payload = rawArguments.first as? [String: Any], resourceLoadTracker.receiveBatch(payload) else {
                    replyHandler(nil, String(localized: "无效的资源状态报告")); return
                }
                publishResourceProgress()
                replyHandler(NSNull(), nil)
                return
            }
            // Resource reports are deliberately available in isolated frames.
            // Data and network calls require the managed host origin instead.
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame
                || (origin.protocol == "https" && origin.host.lowercased() == "tavern-pocket.invalid") else {
                replyHandler(nil, String(localized: "隔离或跨域网页没有原生数据接口权限"))
                return
            }
            if method == "overlayRegions" {
                guard message.frameInfo.isMainFrame, mode == "scriptOverlay",
                      let overlay = webView as? ScriptOverlayWebView, let payload = rawArguments.first as? [String: Any] else {
                    replyHandler(nil, String(localized: "无效的浮窗区域")); return
                }
                overlay.updateInteractionRegions(payload)
                replyHandler(NSNull(), nil)
                return
            }
            if method == "ready" {
                if message.frameInfo.isMainFrame {
                    isReady = true
                    acceptsInitialMessageNavigation = false
                    let current = currentSnapshotJSON(refresh: requiresRuntimeContext)
                    if appliedSnapshot != current {
                        appliedSnapshot = current
                        webView.evaluateJavaScript(documentScript("window.__tpUpdate?.(\(current))"), completionHandler: nil)
                    }
                    (webView as? ScriptOverlayWebView)?.synchronizeScriptWindowPresentation()
                    openPresentedScripts()
                    let values = JSONValue.array(scripts.map { .object(["id": .string($0.id), "name": .string($0.name), "content": .string($0.content)]) }).helperCompactJSON
                    webView.evaluateJavaScript(documentScript("window.__tpSetScripts?.(\(values))"), completionHandler: nil)
                    if let overlay = webView as? ScriptOverlayWebView {
                        // A layout sent to about:blank can precede this page's
                        // initial state. Reconfirm the live native revision once
                        // the actual bridge is ready before accepting hit areas.
                        webView.evaluateJavaScript(documentScript("window.__tpOverlayLayoutRevision=\(overlay.interactionLayoutRevision);window.__tpOverlayRuntime?.refresh?.();"), completionHandler: nil)
                    }
                    Task { @MainActor [weak self] in
                        do { try await self?.deliverPendingFloatingWindows() }
                        catch { self?.bridge.store?.appendHelperLog(error.localizedDescription) }
                    }
                    queueComposer()
                    refreshMessageHeight()
                    HelperExternalResourceConsent.shared.resume()
                }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "contentReady" {
                guard message.frameInfo.isMainFrame, mode == "message" else { replyHandler(nil, String(localized: "无效的消息显示事件")); return }
                if rawArguments.first as? Int == measurementRevision, acceptsMessageMeasurement,
                   lastMeasuredRevision == measurementRevision, let measuredHeight = lastMeasuredHeight {
                    confirmedMeasurementRevision = measurementRevision
                    cancelHeightUpdate()
                    if isContentReady { publishHeight(measuredHeight, confirmed: true); publishContentReady() }
                    else { notifyContentReady() }
                }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "messageRenderFailed" {
                guard message.frameInfo.isMainFrame, mode == "message" else { replyHandler(nil, String(localized: "无效的消息显示事件")); return }
                if !isContentReady { notifyContentFailure() }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "height" {
                if message.frameInfo.isMainFrame, rawArguments.count > 1,
                   rawArguments[1] as? Int == measurementRevision,
                   let value = rawArguments.first as? Double, value.isFinite {
                    queueHeight(max(36, CGFloat(value)))
                }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "messageRootScroll" {
                if message.frameInfo.isMainFrame, mode == "message", acceptsMessageMeasurement,
                   rawArguments.count > 1, rawArguments[1] as? Int == measurementRevision,
                   let payload = rawArguments.first as? [String: Any],
                   let horizontal = payload["horizontal"] as? Bool, let vertical = payload["vertical"] as? Bool,
                   let messageView = webView as? MessageHTMLWebView {
                    messageView.allowsRootHorizontalScrolling = horizontal
                    messageView.allowsRootVerticalScrolling = vertical
                    scrollViewDidScroll(messageView.scrollView)
                }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "messageFocus" {
                guard message.frameInfo.isMainFrame, mode == "message" else { replyHandler(nil, String(localized: "无效的消息输入事件")); return }
                if rawArguments.first is NSNull {
                    onMessageFocusChange?(webView, nil)
                } else if let payload = rawArguments.first as? [String: Any],
                          payload["revision"] as? Int == measurementRevision,
                          let x = payload["x"] as? Double, let y = payload["y"] as? Double,
                          let width = payload["width"] as? Double, let height = payload["height"] as? Double,
                          let viewportWidth = payload["viewportWidth"] as? Double,
                          let viewportX = payload["viewportX"] as? Double, let viewportY = payload["viewportY"] as? Double,
                          [x, y, width, height, viewportWidth, viewportX, viewportY].allSatisfy(\.isFinite),
                          width > 0, height > 0, viewportWidth > 0, webView.bounds.width > 0 {
                    let scale = Double(webView.bounds.width) / viewportWidth
                    let values = [x - viewportX, y - viewportY, width, height].map { $0 * scale }
                    if values.allSatisfy(\.isFinite) {
                        let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
                        onMessageFocusChange?(webView, rect)
                    }
                }
                replyHandler(NSNull(), nil)
                return
            }
            guard AppEdition.allowsAuthorCode else { replyHandler(nil, nil); return }
            // Only an expanded message in this visible transcript owns an
            // interactive document. Archived extras never grant permission.
            if mode == "message", ((bridge.store.map { store in
                documentCache?.renderingPolicy(context: bridge.context, store: store).scriptsEnabled
                    ?? store.messageRenderingPolicy(context: bridge.context).scriptsEnabled
            }) != true || documentCache?.allowsInteraction(in: bridge.context) != true), method != "log" {
                replyHandler(nil, String(localized: "消息已收起或脚本运行已关闭")); return
            }
            guard let data = try? JSONSerialization.data(withJSONObject: rawArguments), let arguments = try? JSONDecoder().decode([JSONValue].self, from: data) else {
                replyHandler(nil, String(localized: "无法读取参数")); return
            }
            var runtimeContext = bridge.context
            if let scriptID = body["scriptID"] as? String {
                guard scripts.contains(where: { $0.id == scriptID }) || bridge.context.scriptID == scriptID else {
                    replyHandler(nil, String(localized: "脚本已停用或不属于当前运行环境")); return
                }
                runtimeContext.scriptID = scriptID
            }
            if method == "log", let message = arguments.first?.stringValue {
                reportRuntimeError(message, scriptID: runtimeContext.scriptID, authorLog: true)
            }
            if method == "resourceExport" {
                guard settings?.runScripts == true || (mode == "message" && messagePolicy.scriptsEnabled),
                      let payload = rawArguments.first as? [String: Any] else {
                    replyHandler(nil, String(localized: "当前页面未启用资源导出")); return
                }
                resourceExporter.webView = webView
                resourceExporter.report = { [weak self] text in self?.bridge.store?.appendHelperLog(text) }
                do { try resourceExporter.receive(payload); replyHandler(NSNull(), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
                return
            }
            guard let store = bridge.store else { replyHandler(nil, String(localized: "运行环境已释放")); return }
            if method == "resourceFetchCancel" {
                if let requestID = arguments.first?["id"]?.stringValue {
                    if let taskID = resourceRequestTasks[requestID] { tasks[taskID]?.cancel() }
                    resourceNetworking.cancel(requestID)
                }
                replyHandler(NSNull(), nil)
                return
            }
            if method == "resourceFetch" {
                guard store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts,
                      (mode != "message" || messagePolicy.scriptsEnabled), canLoadExternalResources else {
                    if let raw = arguments.first?["url"]?.stringValue, let url = URL(string: raw) {
                        requestExternalResource(url, type: "connect-src")
                    }
                    replyHandler(nil, String(localized: "请先允许外部资源并开启当前页面的脚本运行"))
                    return
                }
            }
            let id = UUID()
            let expectedDocument = documentID
            let scopedBridge = TavernHelperBridge(store: store, context: runtimeContext, runtimeDocumentID: expectedDocument,
                                                  presetBinding: presetBinding)
            let resourceRequestID = method == "resourceFetch" ? arguments.first?["id"]?.stringValue : nil
            if let resourceRequestID {
                guard resourceRequestTasks[resourceRequestID] == nil else { replyHandler(nil, String(localized: "资源请求标识正在使用")); return }
                // Register before scheduling so an immediate AbortSignal can
                // cancel a request that has not entered the transport yet.
                resourceRequestTasks[resourceRequestID] = id
                if UUID(uuidString: resourceRequestID) != nil,
                   let address = arguments.first?["url"]?.stringValue, let url = URL(string: address),
                   HelperExternalResourceConsent.isRemote(url) {
                    resourceLoadTracker.recordNative(resourceRequestID, state: .pending)
                    publishResourceProgress()
                }
            }
            tasks[id] = Task { [weak self] in
                guard let self else { replyHandler(nil, String(localized: "运行环境已释放")); return }
                defer {
                    tasks[id] = nil
                    if let resourceRequestID, resourceRequestTasks[resourceRequestID] == id { resourceRequestTasks[resourceRequestID] = nil }
                }
                do {
                    try Task.checkCancellation()
                    guard documentID == expectedDocument, hasCurrentPluginAuthorization else { throw CancellationError() }
                    if mode == "message", documentCache?.allowsInteraction(in: runtimeContext) != true { throw CancellationError() }
                    let result: JSONValue
                    if method == "resourceFetch" {
                        result = try await resourceNetworking.fetch(arguments.first ?? .null)
                        guard canLoadExternalResources else { throw CancellationError() }
                    } else { result = try await scopedBridge.call(method, arguments: arguments) }
                    try Task.checkCancellation()
                    guard documentID == expectedDocument, hasCurrentPluginAuthorization else { throw CancellationError() }
                    if let resourceRequestID {
                        resourceLoadTracker.recordNative(resourceRequestID, state: (result["status"]?.intValue ?? 0) >= 400 ? .failed : .loaded)
                        publishResourceProgress()
                    }
                    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result), options: .fragmentsAllowed)
                    replyHandler(object, nil)
                } catch {
                    if documentID == expectedDocument, let resourceRequestID {
                        let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                        resourceLoadTracker.recordNative(resourceRequestID, state: cancelled ? .cleared : .failed)
                        publishResourceProgress()
                    }
                    bridge.store?.appendHelperLog(error.localizedDescription)
                    if documentID == expectedDocument, !(error is CancellationError) {
                        reportRuntimeError(error.localizedDescription, scriptID: runtimeContext.scriptID)
                    }
                    replyHandler(nil, error.localizedDescription)
                }
            }
        }

        private var hasCurrentPluginAuthorization: Bool {
            guard let store = bridge.store else { return false }
            return scripts.allSatisfy(store.allowsLoadedPluginScript)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url, Self.isRuntimeNavigationURL(url) else { decisionHandler(.cancel); return }
            if HelperExternalResourceConsent.isRemote(url), !canLoadExternalResources {
                handleBlockedExternalNavigation(navigationAction, url: url, resourceType: navigationAction.shouldPerformDownload ? "download" : "frame-src")
                decisionHandler(.cancel)
                return
            }
            if navigationAction.shouldPerformDownload || (navigationAction.navigationType == .linkActivated && ["blob", "data"].contains(url.scheme)) {
                guard AppEdition.allowsAuthorCode else { decisionHandler(.cancel); return }
                let local = ["blob", "data"].contains(url.scheme)
                decisionHandler(local || canLoadExternalResources ? .download : .cancel)
                return
            }
            // A card's button can fill the native composer and still perform
            // its form's default submission. Keep this interactive document
            // alive instead of navigating it to an empty srcdoc/base page.
            if navigationAction.navigationType == .formSubmitted || navigationAction.navigationType == .formResubmitted {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                if ["http", "https"].contains(url.scheme) { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
            } else if !AppEdition.allowsAuthorCode, HelperExternalResourceConsent.isRemote(url) {
                decisionHandler(.cancel)
            } else if navigationAction.targetFrame?.isMainFrame == true {
                // loadHTMLString owns the only root navigation in this document
                // lifetime. location.assign(), reload(), and local about:/data:
                // navigations must not replace an already interactive message.
                // An explicit native source/policy reload resets this allowance.
                guard acceptsInitialMessageNavigation,
                      url.absoluteString == "about:blank" || (url.scheme == "https" && url.host == "tavern-pocket.invalid") else {
                    decisionHandler(.cancel)
                    return
                }
                acceptsInitialMessageNavigation = false
                decisionHandler(.allow)
            } else if url.absoluteString == "about:srcdoc" {
                // Markdown can contain multiple full HTML fences. The outer
                // Markdown document and each fenced page are genuine srcdoc
                // frames; equal request URLs do not identify self-navigation.
                decisionHandler(.allow)
            } else { decisionHandler(.allow) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            guard let url = navigationResponse.response.url, Self.isRuntimeNavigationURL(url) else { decisionHandler(.cancel); return }
            if HelperExternalResourceConsent.isRemote(url), !canLoadExternalResources {
                requestExternalResource(url, type: "frame-src")
                decisionHandler(.cancel)
                return
            }
            let attachment = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
                .lowercased().hasPrefix("attachment") == true
            if attachment || !navigationResponse.canShowMIMEType {
                guard AppEdition.allowsAuthorCode else { decisionHandler(.cancel); return }
                let local = ["blob", "data"].contains(navigationResponse.response.url?.scheme)
                decisionHandler(local || canLoadExternalResources ? .download : .cancel)
            } else { decisionHandler(.allow) }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            if let url = navigationAction.request.url, HelperExternalResourceConsent.isRemote(url), !canLoadExternalResources {
                download.cancel(nil); return
            }
            resourceExporter.report = { [weak self] text in self?.bridge.store?.appendHelperLog(text) }
            resourceExporter.adopt(download, from: webView)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            if let url = navigationResponse.response.url, HelperExternalResourceConsent.isRemote(url), !canLoadExternalResources {
                download.cancel(nil); return
            }
            resourceExporter.report = { [weak self] text in self?.bridge.store?.appendHelperLog(text) }
            resourceExporter.adopt(download, from: webView)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url, Self.isRuntimeNavigationURL(url) else { return nil }
            if HelperExternalResourceConsent.isRemote(url), !canLoadExternalResources {
                handleBlockedExternalNavigation(navigationAction, url: url, resourceType: "frame-src")
                return nil
            }
            if navigationAction.shouldPerformDownload || ["blob", "data"].contains(url.scheme) {
                guard AppEdition.allowsAuthorCode else { return nil }
                let local = ["blob", "data"].contains(url.scheme)
                guard local || canLoadExternalResources else { return nil }
                let expectedDocument = documentID
                webView.startDownload(using: navigationAction.request) { [weak self, weak webView] download in
                    guard let self, let webView, self.documentID == expectedDocument else { download.cancel(nil); return }
                    self.resourceExporter.report = { [weak self] text in self?.bridge.store?.appendHelperLog(text) }
                    self.resourceExporter.adopt(download, from: webView)
                }
            } else if ["http", "https"].contains(url.scheme) { UIApplication.shared.open(url) }
            return nil
        }

        private func handleBlockedExternalNavigation(_ action: WKNavigationAction, url: URL, resourceType: String) {
            if AppEdition.allowsExternalResources {
                requestExternalResource(url, type: resourceType)
            } else if action.navigationType == .linkActivated, !action.shouldPerformDownload {
                UIApplication.shared.open(url)
            }
        }

        private static func isRuntimeNavigationURL(_ url: URL) -> Bool {
            switch url.scheme?.lowercased() {
            case "http", "https": return url.user == nil && url.password == nil
            case "blob", "data": return true
            case "about": return ["about:blank", "about:srcdoc"].contains(url.absoluteString)
            default: return false
            }
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }

        func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo,
                     decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }

        @available(iOS 18.4, *)
        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
            completionHandler(nil)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
            guard let presenter = presenter(for: webView) else { completionHandler(); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(.init(title: String(localized: "好"), style: .default) { _ in completionHandler() })
            presenter.present(alert, animated: true)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
            guard let presenter = presenter(for: webView) else { completionHandler(false); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(.init(title: String(localized: "取消"), style: .cancel) { _ in completionHandler(false) })
            alert.addAction(.init(title: String(localized: "确定"), style: .default) { _ in completionHandler(true) })
            presenter.present(alert, animated: true)
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
            guard let presenter = presenter(for: webView) else { completionHandler(nil); return }
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(.init(title: String(localized: "取消"), style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(.init(title: String(localized: "确定"), style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text) })
            presenter.present(alert, animated: true)
        }

        private func presenter(for webView: WKWebView) -> UIViewController? {
            var current = webView.window?.rootViewController
            while let presented = current?.presentedViewController { current = presented }
            return current is UIAlertController ? nil : current
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard mode == "message", scrollView === webView?.scrollView, scrollView.contentOffset != .zero else { return }
            let messageView = webView as? MessageHTMLWebView
            let next = CGPoint(x: messageView?.allowsRootHorizontalScrolling == true ? scrollView.contentOffset.x : 0,
                               y: messageView?.allowsRootVerticalScrolling == true ? scrollView.contentOffset.y : 0)
            if scrollView.contentOffset != next { scrollView.setContentOffset(next, animated: false) }
        }

        private func notifyContentReady() {
            guard !isContentReady, !hasContentFailure, !isProcessTerminated else { return }
            isContentReady = true
            hasContentFailure = false
            contentDeadline?.cancel(); contentDeadline = nil
            let value = pendingHeight ?? lastMeasuredHeight ?? height.wrappedValue
            cancelHeightUpdate()
            // Confirmation must reach the cache even if its first ready height
            // equals the seed or a height published before readiness.
            publishHeight(value, confirmed: true)
            publishContentReady()
        }

        private func publishContentReady() {
            let receipt = messagePresentationReceipt
            guard publishedMessageReady != receipt, onContentReady != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.webView != nil, self.messagePresentationReceipt == receipt,
                      self.publishedMessageReady != receipt,
                      self.confirmedMeasurementRevision == receipt.measurementRevision,
                      self.acceptsMessageMeasurement, self.isContentReady,
                      !self.isResumingRetainedRuntime, !self.hasContentFailure else { return }
                self.publishedMessageReady = receipt
                self.onContentReady?()
            }
        }

        private func notifyContentFailure() {
            guard mode == "message", !hasContentFailure else { return }
            isContentReady = false
            hasContentFailure = true
            contentDeadline?.cancel(); contentDeadline = nil
            let callback = onContentFailure
            let attachment = attachmentRevision
            let document = documentID
            DispatchQueue.main.async { [weak self] in
                guard let self, self.webView != nil, self.documentID == document, self.attachmentRevision == attachment, self.hasContentFailure else { return }
                callback?()
            }
        }

        func startContentDeadline() {
            guard mode == "message", !isContentReady, !hasContentFailure, !isLoadingSlow, !isAwaitingResourceConsent, !isProcessTerminated else { return }
            contentDeadline?.cancel()
            let expectedDocument = documentID
            let clock = ContinuousClock()
            let started = clock.now
            contentDeadline = Task { @MainActor [weak self] in
                var deadline = started.advanced(by: .seconds(15))
                while !Task.isCancelled {
                    do { try await Task.sleep(until: deadline, tolerance: .milliseconds(200), clock: clock) }
                    catch { return }
                    guard !Task.isCancelled, let self, self.documentID == expectedDocument, !self.isContentReady else { return }
                    guard !self.isAwaitingResourceConsent, self.acceptsMessageMeasurement else { self.contentDeadline = nil; return }
                    let elapsed = started.duration(to: clock.now)
                    // Slow parsing/resources are pending work, not evidence of
                    // navigation failure. Keep the original page and DOM alive.
                    let isLoading = !self.isReady || self.webView?.isLoading == true
                    if isLoading && elapsed < .seconds(45) {
                        deadline = min(started.advanced(by: .seconds(45)), clock.now.advanced(by: .seconds(2)))
                        continue
                    }
                    self.contentDeadline = nil
                    self.isLoadingSlow = true
                    self.onContentLoadingSlow?()
                    self.documentCache?.onSlowDocument?()
                    return
                }
            }
        }

        func replayContentState() {
            let document = documentID, attachment = attachmentRevision, measurement = measurementRevision
            DispatchQueue.main.async { [weak self] in
                guard let self, self.webView != nil, self.documentID == document,
                      self.attachmentRevision == attachment, self.measurementRevision == measurement,
                      !self.isMessageRuntimeParked else { return }
                if self.hasContentFailure { self.onContentFailure?() }
                else if self.isContentReady {
                    if self.confirmedMeasurementRevision == measurement, self.lastMeasuredRevision == measurement,
                       self.acceptsMessageMeasurement, let height = self.lastMeasuredHeight {
                        self.publishHeight(height, confirmed: true)
                        self.publishContentReady()
                    } else { self.refreshMessageHeight() }
                } else if self.isLoadingSlow { self.onContentLoadingSlow?() }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard let navigation, navigation === self.navigation, (error as NSError).code != NSURLErrorCancelled else { return }
            bridge.store?.appendHelperLog(error.localizedDescription)
            reportRuntimeError(String(localized: "脚本页面加载失败，请关闭窗口后重试。"))
            notifyContentFailure()
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard let navigation, navigation === self.navigation, (error as NSError).code != NSURLErrorCancelled else { return }
            bridge.store?.appendHelperLog(error.localizedDescription)
            reportRuntimeError(String(localized: "脚本页面加载失败，请关闭窗口后重试。"))
            notifyContentFailure()
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let navigation, navigation === self.navigation else { return }
            guard mode == "message" else {
                webView.evaluateJavaScript(documentScript("window.__tpStart?.()"), completionHandler: nil)
                return
            }
            guard !isAwaitingResourceConsent, !isReady else { return }
            let document = documentID
            webView.evaluateJavaScript("""
                if (window.__tpDocumentID === \(JSONValue.string(document).helperCompactJSON) && typeof window.__tpStart === 'function') {
                    window.__tpStart() === true;
                } else { false; }
                """) { [weak self] value, _ in
                guard let self, self.documentID == document, navigation === self.navigation,
                      !self.isReady, (value as? Bool) == false else { return }
                self.notifyContentFailure()
            }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let wasParked = isMessageRuntimeParked
            invalidateDocument()
            if wasParked {
                isProcessTerminated = true
                stopObservation()
                return
            }
            if mode == "message" {
                // A shared WebKit process can take several large pages down
                // together. Re-executing all of them recreates the same pressure
                // and author side effects. Only explicit Retry restarts a page.
                isProcessTerminated = true
                stopObservation()
                bridge.store?.appendHelperLog(String(localized: "HTML 运行进程已退出，请手动重新加载。"))
                notifyContentFailure()
                return
            }
            if recoveryAttempts == 0 {
                recoveryAttempts += 1
                HelperBrowserView.loadDocument(webView, coordinator: self)
            } else {
                isProcessTerminated = true
                stopObservation()
                reportRuntimeError(String(localized: "脚本运行进程已退出，请关闭窗口后重试。"))
            }
        }
    }
}

/// Each representable owns a distinct native container. The shared document is
/// transferred with a lease, so late dismantles can only clean their own host.
private struct ChatMessagePreparationKey: EnvironmentKey {
    nonisolated static let defaultValue = false
}

extension EnvironmentValues {
    nonisolated var chatMessagePreparation: Bool {
        get { self[ChatMessagePreparationKey.self] }
        set { self[ChatMessagePreparationKey.self] = newValue }
    }
}

private struct HelperMessageBrowserView: UIViewRepresentable {
    @Environment(\.chatMessagePreparation) private var isPreparation
    let browser: HelperBrowserView

    func makeUIView(context: Context) -> HelperMessageDocumentHost {
        HelperMessageDocumentHost()
    }

    func updateUIView(_ host: HelperMessageDocumentHost, context: Context) {
        // Diffable reconfiguration may arrive after the session revoked this
        // row. Never create an unretained replacement page during that gap.
        if browser.mode == "message", let cache = browser.documentCache,
           !cache.allowsInteraction(in: browser.context) {
            Self.detach(host)
            return
        }
        let key = browser.retainedDocumentKey
        let resolution = key.flatMap { browser.documentCache?.resolve($0, store: browser.store) }
        if case .obsolete? = resolution {
            Self.detach(host)
            return
        }
        let document: ChatMessageDocumentCache.Document
        if case .retained(let existing)? = resolution {
            document = existing
        } else if let existing = host.document, existing.coordinator.retainedDocumentKey == key,
                  existing.coordinator.webView === existing.webView {
            document = existing
        } else {
            let coordinator = browser.makeCoordinator()
            document = .init(webView: browser.makeWebView(coordinator: coordinator), coordinator: coordinator)
            if let key { browser.documentCache?.insert(document, for: key, store: browser.store) }
        }
        let documentChanged = host.document !== document
        let priorityChanged = host.isPreparation != isPreparation
        if documentChanged {
            Self.detach(host)
            host.document = document
        }
        host.isPreparation = isPreparation
        if isPreparation { document.coordinator.messagePreparationHost = host }
        if documentChanged || priorityChanged {
            // A retained preparation view may update after the list has taken
            // the page. It cannot replace that list's preferred attachment.
            let preferred = document.presentationHost as? HelperMessageDocumentHost
            let current = document.webView.superview as? HelperMessageDocumentHost
            if !isPreparation || (preferred?.isPreparation != false && current?.isPreparation != false) {
                document.presentationHost = host
            }
        }
        host.documentPresentationRevision = document.presentationRevision
        let browser = browser
        host.configureDocument = { browser.updateDocument($0.webView, coordinator: $0.coordinator) }
        host.presentDocumentIfPossible(updateBindings: true)
    }

    static func dismantleUIView(_ host: HelperMessageDocumentHost, coordinator: ()) {
        detach(host)
    }

    private static func detach(_ host: HelperMessageDocumentHost) {
        guard let document = host.document else { return }
        host.configureDocument = nil
        host.document = nil
        if document.coordinator.messagePreparationHost === host { document.coordinator.messagePreparationHost = nil }
        if document.presentationHost === host { document.presentationHost = nil }
        host.releasePresentation(of: document)
        if !document.isSessionRetained, document.coordinator.documentCache?.contains(document) != true {
            HelperBrowserView.destroyDocument(document.webView, coordinator: document.coordinator)
        }
    }
}

private final class HelperMessageDocumentHost: UIView {
    let attachmentID = UUID()
    var document: ChatMessageDocumentCache.Document?
    var isPreparation = false
    var documentPresentationRevision: UInt64 = 0
    var configureDocument: ((ChatMessageDocumentCache.Document) -> Void)?
    private struct PresentationLayout: Equatable {
        let documentID: String
        let attachmentRevision: UInt64
        let isPreparation: Bool
        let hostSize: CGSize
        let viewportSize: CGSize
    }
    private var lastPresentationLayout: PresentationLayout?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // The retained WebView keeps its complete viewport while a replacement
        // cell adopts its height. Confine that intermediate drawing to this
        // message instead of letting it cover neighbouring rows and controls.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { return nil }

    private var hasPresentationViewport: Bool {
        // A preconfigured cell can enter the visible rect without another
        // layout of this child. Visibility intersection must not gate loading:
        // page eligibility and the preferred-host lease already bound it.
        window != nil && bounds.width.isFinite && bounds.height.isFinite
            && bounds.width > 1 && bounds.height > 1
    }

    func presentDocumentIfPossible(updateBindings: Bool = false) {
        guard let document, hasPresentationViewport,
              !document.isSessionRetained,
              documentPresentationRevision == document.presentationRevision,
              document.coordinator.documentCache.map({
                  $0.contains(document) && $0.allowsInteraction(in: document.coordinator.bridge.context)
              }) != false,
              document.coordinator.webView === document.webView else { return }
        if isPreparation {
            if let preferred = document.presentationHost as? HelperMessageDocumentHost,
               !preferred.isPreparation, preferred.hasPresentationViewport { return }
            if let current = document.webView.superview as? HelperMessageDocumentHost,
               !current.isPreparation, current.hasPresentationViewport { return }
        } else {
            let preferred = document.presentationHost as? HelperMessageDocumentHost
            let current = document.webView.superview as? HelperMessageDocumentHost
            if preferred?.isPreparation == true || (preferred == nil && current?.isPreparation == true) {
                // A list cell returning to its existing document must reclaim
                // priority after preparation borrowed it. Its former preferred
                // list host may already have dismantled and cleared that slot.
                document.presentationHost = self
            }
        }
        let takesOwnership = document.attachmentID != attachmentID
        if takesOwnership {
            if let preferred = document.presentationHost as? HelperMessageDocumentHost,
               preferred !== self, preferred.hasPresentationViewport { return }
            if document.presentationHost !== self,
               let current = document.webView.superview as? HelperMessageDocumentHost,
               current.hasPresentationViewport { return }
            document.coordinator.suspendMessagePresentation()
            document.attachmentID = attachmentID
            document.coordinator.attachmentRevision &+= 1
            document.webView.removeFromSuperview()
            // Preserve the retained viewport until this host has actual bounds.
            document.webView.autoresizingMask = []
            addSubview(document.webView)
            setNeedsLayout()
        }
        // Parking clears the preference even when UIKit retains this host.
        // Reclaiming the same document must restore its actual owner as well.
        if document.presentationHost == nil { document.presentationHost = self }
        // Parser-time author code must see the real width on first load, and
        // a retained page must leave its old host's width before rebinding.
        let viewport = CGRect(origin: .zero, size: document.coordinator.messagePresentationSize(in: bounds.size))
        if document.webView.frame != viewport { document.webView.frame = viewport }
        HelperBrowserView.enforceMessageScrollOwnership(document.webView)
        if takesOwnership || updateBindings { configureDocument?(document) }
    }

    func releasePresentation(of document: ChatMessageDocumentCache.Document) {
        guard document.attachmentID == attachmentID else { return }
        lastPresentationLayout = nil
        document.attachmentID = nil
        document.coordinator.attachmentRevision &+= 1
        document.coordinator.suspendMessagePresentation()
        document.coordinator.detachPresentation()
        document.webView.removeFromSuperview()
        document.presentationHost?.setNeedsLayout()
        // A not-yet-ready row may leave the list after a slow-load/generation
        // bypass. Return its one WebView to the still-mounted preparation host
        // so real layout and readiness can finish outside the visible rows.
        if let preparation = document.coordinator.messagePreparationHost as? HelperMessageDocumentHost,
           preparation !== self, preparation.document === document {
            preparation.presentDocumentIfPossible(updateBindings: true)
            preparation.setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        presentDocumentIfPossible()
        guard let document, document.attachmentID == attachmentID,
              window != nil, bounds.width > 1, bounds.height > 1 else { return }
        let viewport = CGRect(origin: .zero, size: document.coordinator.messagePresentationSize(in: bounds.size))
        if document.webView.frame != viewport { document.webView.frame = viewport }
        document.coordinator.messagePresentationDidLayout()
        let layout = PresentationLayout(documentID: document.coordinator.documentID,
                                        attachmentRevision: document.coordinator.attachmentRevision,
                                        isPreparation: isPreparation,
                                        hostSize: bounds.size, viewportSize: document.webView.bounds.size)
        if lastPresentationLayout != layout {
            lastPresentationLayout = layout
            // A host can adopt its confirmed height without changing the
            // enclosing row's total height. Wake the native confirmation gate
            // from that real layout rather than waiting for a cell resize.
            document.coordinator.onMessagePresentationLayout?()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let document else { return }
        if window == nil { releasePresentation(of: document) }
        else { presentDocumentIfPossible(updateBindings: true); setNeedsLayout() }
    }
}

struct HelperMessageView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatTranscriptLayoutContext) private var layoutContext
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    let content: String
    var originalContent: String? = nil
    let conversationID: UUID
    let messageID: UUID
    var variantID: UUID? = nil
    var renderingPolicy = MessageRenderingPolicy(renderCodeBlocks: false, scriptsEnabled: false)
    var onContentReady: (() -> Void)? = nil
    var onContentFailure: (() -> Void)? = nil
    var onContentLoadingSlow: ((@escaping () -> Void) -> Void)? = nil

    var body: some View {
        let settings = store.runtimeConfiguration
        let runtimeContext = HelperRuntimeContext(conversationID: conversationID, messageID: messageID,
                                                  messageVariantID: variantID)
        // Observe eligibility in SwiftUI's body, before the representable is
        // created. A returning transcript can bind after its first body pass;
        // that bind must refresh a document initially loaded without scripts.
        let scriptsEnabled = renderingPolicy.scriptsEnabled
            && layoutContext?.messageDocuments.allowsInteraction(in: runtimeContext) == true
        let identity = HelperMessageIdentity(conversationID: conversationID, messageID: messageID,
                                             variantID: variantID, content: content,
                                             originalContent: originalContent ?? content,
                                             enabled: settings.enabled, scriptsEnabled: scriptsEnabled,
                                             renderCodeBlocks: renderingPolicy.renderCodeBlocks, renderMarkdown: renderingPolicy.renderMarkdown,
                                             sessionID: layoutContext?.presentationID)
        let key = layoutContext.map { context in
            ChatTranscriptLayoutContext.HTMLHeightKey(
                conversationID: conversationID, messageID: messageID, variantID: variantID, source: content,
                themeJSON: store.chatAppearanceCompactJSON, dynamicType: String(describing: dynamicType),
                colorScheme: colorScheme == .dark ? "dark" : "light",
                colorContrast: colorContrast == .increased ? "increased" : "standard",
                scriptsEnabled: scriptsEnabled, renderCodeBlocks: renderingPolicy.renderCodeBlocks, externalResourcesEnabled: settings.mayLoadExternalResources,
                containerWidth: context.containerWidth, windowHeight: context.windowHeight, renderMarkdown: renderingPolicy.renderMarkdown)
        }
        let seed = key.flatMap {
            layoutContext?.messageDocuments.retainedHeight(for: $0) ?? layoutContext?.cachedHeight(for: $0)
        }
        HelperMessageContent(identity: identity, layoutContext: layoutContext, layoutKey: key,
                             initialHeight: seed, onContentReady: onContentReady, onContentFailure: onContentFailure,
                             onContentLoadingSlow: onContentLoadingSlow)
    }

    static func containsHTML(_ content: String) -> Bool { MessageHTMLContent.containsHTML(content) }
}

/// State owns its initial seed. Subsequent cache writes must not change the
/// displayed frame until the transcript has approved that instance's update.
private struct HelperMessageContent: View {
    @Environment(AppStore.self) private var store
    let identity: HelperMessageIdentity
    let layoutContext: ChatTranscriptLayoutContext?
    let layoutKey: ChatTranscriptLayoutContext.HTMLHeightKey?
    let onContentReady: (() -> Void)?
    let onContentFailure: (() -> Void)?
    let onContentLoadingSlow: ((@escaping () -> Void) -> Void)?
    @State private var height: CGFloat
    @State private var retainsSeededHeight: Bool
    @State private var ownerID = UUID()
    @State private var activeLayoutKey: ChatTranscriptLayoutContext.HTMLHeightKey?
    @State private var appliedConfirmedKey: ChatTranscriptLayoutContext.HTMLHeightKey?
    @State private var appliedConfirmedOwner: UUID?
    @State private var activeIdentity: HelperMessageIdentity?
    @State private var readyIdentity: HelperMessageIdentity?
    @State private var notifiedReadyIdentity: HelperMessageIdentity?
    @State private var failedIdentity: HelperMessageIdentity?
    @State private var browserID = UUID()
    @State private var isRetrying = false
    @State private var loadingSlowIdentity: HelperMessageIdentity?

    init(identity: HelperMessageIdentity, layoutContext: ChatTranscriptLayoutContext?,
         layoutKey: ChatTranscriptLayoutContext.HTMLHeightKey?, initialHeight: CGFloat?,
         onContentReady: (() -> Void)?, onContentFailure: (() -> Void)?,
         onContentLoadingSlow: ((@escaping () -> Void) -> Void)?) {
        self.identity = identity
        self.layoutContext = layoutContext
        self.layoutKey = layoutKey
        self.onContentReady = onContentReady
        self.onContentFailure = onContentFailure
        self.onContentLoadingSlow = onContentLoadingSlow
        _height = State(initialValue: initialHeight ?? 100)
        _retainsSeededHeight = State(initialValue: initialHeight != nil)
        _activeLayoutKey = State(initialValue: layoutKey)
        _activeIdentity = State(initialValue: identity)
    }

    var body: some View {
        let identity = identity
        let owner = ownerID
        ZStack(alignment: .topLeading) {
            // Keep a real nonzero viewport alive beneath the readable fallback.
            // A late resource/DOMContentLoaded can still finish this document.
            HelperMessageBrowserView(browser: HelperBrowserView(store: store, context: .init(conversationID: identity.conversationID,
                                                         messageID: identity.messageID, messageVariantID: identity.variantID),
                              source: identity.content, height: $height,
                              onContentReady: { if ownerID == owner { contentDidBecomeReady(identity) } },
                              onContentFailure: { if ownerID == owner { showReadableFallback(identity) } },
                              onContentLoadingSlow: {
                                  guard ownerID == owner, activeIdentity == identity else { return }
                                  loadingSlowIdentity = identity
                                  isRetrying = false
                                  onContentLoadingSlow? {
                                      guard ownerID == owner else { return }
                                      reloadContent(identity)
                                  }
                              },
                              onMessageHeightChange: layoutContext == nil ? nil : { value, confirmed in
                                  if ownerID == owner { messageHeightDidChange(value, confirmed: confirmed, expected: identity, key: layoutKey) }
                              },
                              onMessagePresentationLayout: { layoutContext?.didLayoutHTMLPresentation?() },
                              onMessageFocusChange: { view, rect in layoutContext?.revealHTMLFocus?(view, rect) },
                              retainsSeededHeightUntilReady: retainsSeededHeight,
                              messageHeightKey: layoutKey, messageHeightOwnerID: ownerID, documentCache: layoutContext?.messageDocuments,
                              originalMessageContent: identity.originalContent))
                .id(browserID)
                .frame(maxWidth: .infinity)
                .frame(height: failedIdentity == identity ? min(100, max(2, height)) : max(1, height))
                .opacity(failedIdentity == identity ? 0 : 1)
                .allowsHitTesting(failedIdentity != identity)
                .accessibilityHidden(failedIdentity == identity)
            if loadingSlowIdentity == identity, readyIdentity != identity, failedIdentity != identity {
                MessageHTMLLoadingStatus { reloadContent(identity) }
                    .padding(8)
                    .background(.regularMaterial)
            }
            if failedIdentity == identity {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: identity.content)
                        .textSelection(.enabled)
                        .scrollDisabled(true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(isRetrying ? String(localized: "正在重新加载 HTML，暂时显示原文")
                         : loadingSlowIdentity == identity ? String(localized: "HTML 仍在加载，正在等待页面内容…")
                         : String(localized: "HTML 页面加载失败，已显示原文"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(String(localized: "重新加载 HTML")) { reloadContent(identity) }
                        .font(.caption)
                        .disabled(isRetrying)
                }
            }
        }
        .onAppear { activeLayoutKey = layoutKey; monitorContent(identity) }
        .onChange(of: identity) { _, current in monitorContent(current) }
        .onChange(of: layoutKey) { _, current in
            cancelPendingHeight()
            activeLayoutKey = current
            appliedConfirmedKey = nil
            appliedConfirmedOwner = nil
            notifiedReadyIdentity = nil
        }
        .onDisappear {
            cancelPendingHeight()
            // The document and this SwiftUI identity survive scrolling. Its
            // attachment revision rejects late native receipts while hidden;
            // keep the completed ready/height state for the next appearance.
        }
    }

    private func monitorContent(_ expected: HelperMessageIdentity) {
        if activeIdentity != expected {
            cancelPendingHeight()
            ownerID = UUID()
            retainsSeededHeight = layoutKey.flatMap { layoutContext?.cachedHeight(for: $0) } != nil
            // Returning A -> B -> A creates a new document owner even when the
            // source matches an earlier page. Its old ready/failure receipt
            // must not suppress this owner's fresh measurement and handoff.
            readyIdentity = nil
            notifiedReadyIdentity = nil
            failedIdentity = nil
            loadingSlowIdentity = nil
            isRetrying = false
            appliedConfirmedKey = nil
            appliedConfirmedOwner = nil
        }
        activeIdentity = expected
    }

    private func contentDidBecomeReady(_ expected: HelperMessageIdentity) {
        guard activeIdentity == expected, expected.sessionID == layoutContext?.presentationID,
              layoutContext?.messageDocuments.allowsInteraction(in: .init(
            conversationID: expected.conversationID, messageID: expected.messageID, messageVariantID: expected.variantID)) != false else { return }
        readyIdentity = expected
        loadingSlowIdentity = nil
        isRetrying = false
        revealRecoveredContent(expected, owner: ownerID)
        notifyReadyAfterHeightApplied(expected, owner: ownerID)
    }

    private func revealRecoveredContent(_ expected: HelperMessageIdentity, owner: UUID) {
        guard activeIdentity == expected, failedIdentity == expected, readyIdentity == expected, ownerID == owner else { return }
        if let layoutContext {
            guard appliedConfirmedOwner == owner, appliedConfirmedKey == activeLayoutKey,
                  !layoutContext.hasPendingHeightUpdate(messageID: expected.messageID, ownerID: owner) else { return }
        }
        layoutContext?.willApplyHTMLHeight?(expected.messageID)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            failedIdentity = nil
            isRetrying = false
        }
    }

    private func showReadableFallback(_ expected: HelperMessageIdentity) {
        guard activeIdentity == expected, expected.sessionID == layoutContext?.presentationID else { return }
        isRetrying = false
        loadingSlowIdentity = nil
        guard failedIdentity != expected else { return }
        cancelPendingHeight()
        // Readable fallback releases the cover without a ready receipt. The
        // failed document remains stable until the user explicitly retries.
        layoutContext?.willApplyHTMLHeight?(expected.messageID)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            failedIdentity = expected
            readyIdentity = nil
            notifiedReadyIdentity = nil
            layoutContext?.messageDocuments.onSlowDocument?()
            onContentFailure?()
        }
    }

    private func reloadContent(_ expected: HelperMessageIdentity) {
        guard activeIdentity == expected, !isRetrying else { return }
        cancelPendingHeight()
        layoutContext?.messageDocuments.invalidateMessage(conversationID: expected.conversationID,
                                                         messageID: expected.messageID, variantID: expected.variantID)
        ownerID = UUID()
        appliedConfirmedKey = nil
        appliedConfirmedOwner = nil
        readyIdentity = nil
        notifiedReadyIdentity = nil
        loadingSlowIdentity = nil
        isRetrying = true
        browserID = UUID()
    }

    private func cancelPendingHeight() {
        guard let messageID = activeLayoutKey?.messageID else { return }
        layoutContext?.cancelHeightUpdate(messageID: messageID, ownerID: ownerID)
    }

    private func messageHeightDidChange(_ value: CGFloat, confirmed: Bool, expected: HelperMessageIdentity,
                                       key: ChatTranscriptLayoutContext.HTMLHeightKey?) {
        guard activeIdentity == expected, expected.sessionID == layoutContext?.presentationID, activeLayoutKey == key,
              let layoutContext, let key else { return }
        if confirmed { retainsSeededHeight = true }
        let owner = ownerID
        layoutContext.updateHeight(value, confirmed: confirmed, key: key, ownerID: owner,
                                   needsApply: abs(height - value) > 1) { updated in
            guard activeIdentity == expected,
                  activeLayoutKey == key, ownerID == owner else { return }
            if abs(height - updated) > 1 { height = updated }
            if confirmed { appliedConfirmedKey = key; appliedConfirmedOwner = owner }
            revealRecoveredContent(expected, owner: owner)
            notifyReadyAfterHeightApplied(expected, owner: owner)
        }
        if confirmed, abs(height - value) <= 1 {
            appliedConfirmedKey = key
            appliedConfirmedOwner = owner
        }
        revealRecoveredContent(expected, owner: owner)
        notifyReadyAfterHeightApplied(expected, owner: owner)
    }

    private func notifyReadyAfterHeightApplied(_ expected: HelperMessageIdentity, owner: UUID) {
        guard activeIdentity == expected, expected.sessionID == layoutContext?.presentationID,
              readyIdentity == expected, ownerID == owner,
              failedIdentity != expected, notifiedReadyIdentity != expected else { return }
        if let layoutContext {
            guard appliedConfirmedOwner == owner, appliedConfirmedKey == activeLayoutKey,
                  !layoutContext.hasPendingHeightUpdate(messageID: expected.messageID, ownerID: owner) else { return }
        }
        notifiedReadyIdentity = expected
        onContentReady?()
    }
}

struct MessageHTMLLoadingStatus: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
                .accessibilityHidden(true)
            Text(String(localized: "HTML 仍在加载，正在等待页面内容…"))
                .font(.caption).foregroundStyle(.secondary)
            Button(String(localized: "重新加载 HTML"), action: retry)
                .font(.caption)
        }
    }
}

nonisolated private struct HelperMessageIdentity: Equatable {
    let conversationID: UUID
    let messageID: UUID
    let variantID: UUID?
    let content: String
    let originalContent: String
    let enabled: Bool
    let scriptsEnabled: Bool
    let renderCodeBlocks: Bool
    var renderMarkdown = true
    var sessionID: UUID? = nil
}

struct HelperScriptHost: View {
    let conversationID: UUID
    var body: some View {
        CharacterScriptOverlay(conversationID: conversationID)
    }
}

struct HelperScriptRuntimeView: View {
    @Environment(AppStore.self) private var store
    let script: TavernScript
    let conversationID: UUID
    var body: some View {
        ScriptRuntimePage(request: ScriptWindowSession.request(store: store, context: .init(conversationID: conversationID),
                                                               scripts: [script], title: script.name))
    }
}

/// Native entry for buttons declared by Tavern Helper scripts. Their handlers
/// remain in the script's browser context; no host webpage DOM is synthesized.
struct HelperScriptButtonsMenu: View {
    @Environment(AppStore.self) private var store
    @State private var surfaceID = UUID()
    @State private var awaitingFeedback = false
    @State private var showingFeedback = false
    @State private var completedFeedback: ScriptActionFeedback?
    let context: HelperRuntimeContext
    let scriptIDs: Set<String>?

    private var execution: ScriptActionExecutionController { .shared(store: store, context: context) }

    init(context: HelperRuntimeContext, scriptIDs: Set<String>? = nil) {
        self.context = context
        self.scriptIDs = scriptIDs
    }
    init(conversationID: UUID) { context = .init(conversationID: conversationID); scriptIDs = nil }

    private var scriptsWithButtons: [(script: TavernScript, buttons: [JSONValue])] {
        guard store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else { return [] }
        let controls = HelperScriptControls.shared(store: store)
        let scripts = context.presetID.map { store.activePresetScripts(presetID: $0) } ?? store.activeScripts
        return scripts.filter(\.isRunnable).compactMap { script in
            guard scriptIDs?.contains(script.id) != false else { return nil }
            guard script.raw["button"]?["enabled"]?.boolValue != false else { return nil }
            let buttons = controls.buttons(for: script, conversationID: context.conversationID).filter { $0["visible"]?.boolValue == true }
            return buttons.isEmpty ? nil : (script, buttons)
        }
    }

    var body: some View {
        let entries = scriptsWithButtons
        let execution = execution
        if !entries.isEmpty || execution.isRunning || awaitingFeedback || completedFeedback != nil {
            Menu {
                ForEach(entries, id: \.script.id) { entry in
                    Section(entry.script.name) {
                        ForEach(Array(entry.buttons.enumerated()), id: \.offset) { _, button in
                            if let name = button["name"]?.stringValue {
                                Button(name) {
                                    awaitingFeedback = execution.perform(scriptID: entry.script.id, name: name)
                                }
                            }
                        }
                    }
                }
            } label: {
                if execution.isRunning { ProgressView().controlSize(.small) }
                else { Image(systemName: "bolt.circle") }
            }
            .disabled(execution.isRunning)
            .accessibilityLabel(String(localized: "脚本按钮"))
            .onAppear { execution.attach(surfaceID) }
            .onDisappear { execution.detach(surfaceID); awaitingFeedback = false }
            .onChange(of: execution.feedbackRevision) {
                guard awaitingFeedback, let feedback = execution.feedback(for: surfaceID) else { return }
                awaitingFeedback = false
                completedFeedback = feedback
                showingFeedback = true
            }
            .alert(completedFeedback?.title ?? String(localized: "脚本按钮"), isPresented: $showingFeedback) {
                Button(String(localized: "好"), role: .cancel) { completedFeedback = nil }
            } message: {
                if let feedback = completedFeedback {
                    Text(feedback.message)
                }
            }
        }
    }
}

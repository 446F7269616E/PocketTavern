import SwiftUI
import WebKit

/// Background scripts report only their overlay regions. The same host in a
/// native script sheet receives ordinary WebKit hit testing across its viewport.
@MainActor final class ScriptOverlayWebView: WKWebView, UIGestureRecognizerDelegate {
    private var scriptWindowIDs: [String]?
    var onScriptWindowDocumentReady: (() -> Void)?
    var onScriptWindowContentChange: ((Bool) -> Void)?
    var allowsOverlayGestures = false {
        didSet { if !allowsOverlayGestures { detachOverlayGestures() } }
    }
    var isPresentedInScriptWindow: Bool { scriptWindowIDs != nil }
    private var interactionRegions: [CGRect] = []
    private var lastLayoutSize: CGSize = .zero
    private var dragRegions: [CGRect] = []
    private var dragBlocked: [CGRect] = []
    private var sourceViewport: CGRect = .zero
    private var sourceScale: CGFloat = 1
    private var layoutRevision = 0
    var interactionLayoutRevision: Int { layoutRevision }
    private weak var gestureWindow: UIWindow?
    private var holdGesture: UILongPressGestureRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        detachOverlayGestures()
        guard let window, allowsOverlayGestures, !isPresentedInScriptWindow else { return }
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(holdMoved(_:)))
        gesture.minimumPressDuration = 0.45
        gesture.allowableMovement = 10
        gesture.delegate = self
        gesture.cancelsTouchesInView = true
        window.addGestureRecognizer(gesture)
        gestureWindow = window
        holdGesture = gesture
    }

    func detachOverlayGestures() {
        if let holdGesture { gestureWindow?.removeGestureRecognizer(holdGesture) }
        holdGesture = nil
        gestureWindow = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard allowsOverlayGestures, isUserInteractionEnabled,
              let window, touch.view?.window === window, !isHidden, alpha > 0.01,
              !sourceViewport.isEmpty, !hasPresentation(in: window.rootViewController) else { return false }
        // A window recognizer also sees sheets, navigation controls and native
        // inputs. A stale overlay rectangle must never steal their long press.
        var touchedView = touch.view
        while let view = touchedView {
            if view is UIControl || view is UITextView || view is UITextField { return false }
            touchedView = view.superview
        }
        let point = touch.location(in: self)
        return bounds.contains(point) && dragRegions.contains { $0.contains(point) }
            && !dragBlocked.contains { $0.contains(point) }
    }

    private func hasPresentation(in controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        if let presented = controller.presentedViewController, !presented.isBeingDismissed { return true }
        return controller.children.contains { hasPresentation(in: $0) }
    }

    @objc private func holdMoved(_ gesture: UILongPressGestureRecognizer) {
        let action: String
        switch gesture.state {
        case .began: action = "begin"
        case .changed: action = "move"
        case .ended: action = "end"
        case .cancelled, .failed: action = "cancel"
        default: return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = gesture.location(in: self)
        let x = point.x / sourceScale + sourceViewport.minX
        let y = point.y / sourceScale + sourceViewport.minY
        guard x.isFinite, y.isFinite else { return }
        evaluateJavaScript("window.__tpOverlayRuntime?.drag?.('\(action)',\(x),\(y))", completionHandler: nil)
    }

    func clearInteractionRegions() {
        interactionRegions.removeAll(keepingCapacity: true)
        dragRegions.removeAll(keepingCapacity: true)
        dragBlocked.removeAll(keepingCapacity: true)
        sourceViewport = .zero
        if let holdGesture, holdGesture.state == .began || holdGesture.state == .changed {
            holdGesture.isEnabled = false
            holdGesture.isEnabled = true
        }
    }

    func updateInteractionRegions(_ payload: [String: Any]) {
        // CSS reflow is asynchronous. Never stretch rectangles measured before
        // rotation/keyboard resize over the new native viewport.
        guard let revision = payload["layoutRevision"] as? Int, revision == layoutRevision else { return }
        if let hasContent = payload["hasVisibleContent"] as? Bool,
           let selected = payload["presentationScriptIDs"] as? [String],
           let scriptWindowIDs, Set(selected) == Set(scriptWindowIDs) {
            onScriptWindowContentChange?(hasContent)
        }
        guard let width = payload["width"] as? Double, let height = payload["height"] as? Double,
              width.isFinite, height.isFinite, width > 0, height > 0,
              let regions = payload["rects"] as? [[String: Double]] else {
            clearInteractionRegions()
            return
        }
        let viewport = payload["viewport"] as? [String: Double]
        let viewportX = viewport?["x"] ?? 0, viewportY = viewport?["y"] ?? 0
        let viewportWidth = viewport?["width"] ?? width, viewportHeight = viewport?["height"] ?? height
        guard [viewportX, viewportY, viewportWidth, viewportHeight].allSatisfy(\.isFinite),
              viewportWidth > 0, viewportHeight > 0, bounds.width > 0 else { clearInteractionRegions(); return }
        sourceViewport = CGRect(x: viewportX, y: viewportY, width: viewportWidth, height: viewportHeight)
        sourceScale = bounds.width / CGFloat(viewportWidth)
        func convert(_ values: [[String: Double]]) -> [CGRect] {
            values.prefix(512).compactMap { value in
                guard let x = value["x"], let y = value["y"], let width = value["width"], let height = value["height"],
                      x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
                let region = CGRect(x: (CGFloat(x) - sourceViewport.minX) * sourceScale,
                                    y: (CGFloat(y) - sourceViewport.minY) * sourceScale,
                                    width: CGFloat(width) * sourceScale, height: CGFloat(height) * sourceScale).intersection(bounds)
                return region.isNull || region.isEmpty ? nil : region
            }
        }
        interactionRegions = convert(regions)
        dragRegions = convert(payload["dragRects"] as? [[String: Double]] ?? [])
        dragBlocked = convert(payload["dragBlocked"] as? [[String: Double]] ?? [])
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        !isHidden && alpha > 0.01 && isUserInteractionEnabled && bounds.contains(point)
            && (isPresentedInScriptWindow || interactionRegions.contains { $0.contains(point) })
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        layoutRevision &+= 1
        clearInteractionRegions()
        // The hidden host retains the author's real viewport and automatic
        // logic. Native layout must not wake window-only DOM measurements.
        guard isPresentedInScriptWindow else { return }
        evaluateJavaScript("window.__tpOverlayLayoutRevision=\(layoutRevision);window.__tpOverlayRuntime?.refresh?.()", completionHandler: nil)
        applyScriptWindowPresentation()
    }

    func setScriptWindowPresentation(scriptIDs: [String]?) {
        // Disabling WebKit's root scroll view also blocks native touch pans in
        // nested CSS overflow panels. Only the transparent background host
        // suppresses scrolling; a visible script window owns its viewport.
        let allowsScrolling = scriptIDs != nil
        if scrollView.isScrollEnabled != allowsScrolling {
            scrollView.isScrollEnabled = allowsScrolling
        }
        guard scriptWindowIDs != scriptIDs else { return }
        layoutRevision &+= 1
        clearInteractionRegions()
        scriptWindowIDs = scriptIDs
        detachOverlayGestures()
        applyScriptWindowPresentation()
    }

    /// Called by the bridge's actual document-ready notification, including
    /// process recovery. Calls made against the previous blank page cannot
    /// consume the pending modal presentation.
    func synchronizeScriptWindowPresentation() {
        applyScriptWindowPresentation()
        onScriptWindowDocumentReady?()
    }

    private func applyScriptWindowPresentation() {
        let selection = scriptWindowIDs.map { JSONValue.array($0.map(JSONValue.string)).helperCompactJSON } ?? "null"
        evaluateJavaScript("window.__tpOverlayLayoutRevision=\(layoutRevision);window.__tpScriptWindowActive=\(isPresentedInScriptWindow);window.__tpOverlayRuntime?.setPresentation?.(\(selection));", completionHandler: nil)
    }
}

struct CharacterScriptOverlay: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatPresentationActive) private var presentationActive
    let conversationID: UUID
    var windowSession: ScriptWindowSession? = nil
    @State private var isVisible = false
    @State private var ownedWindowSession = ScriptWindowSession()

    private var session: ScriptWindowSession { windowSession ?? ownedWindowSession }
    private var execution: ScriptActionExecutionController {
        .shared(store: store, context: .init(conversationID: conversationID))
    }

    var body: some View {
        let demand = execution.runtimeDemand
        let scripts = ScriptWindowSession.availableScripts(store: store, context: .init(conversationID: conversationID))
        Color.clear
        .background {
            if presentationActive,
               HelperExternalResourceConsent.shared.shouldRequestInitialAccess(store: store),
               scripts.contains(where: { MessageHTMLContent.hasExternalResourceReferences($0.content) }) {
                ChatScriptConsentAnchor(store: store, conversationID: conversationID)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { isVisible = true; synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: presentationActive) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.state.selectedConversationID) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.state.selectedCharacterID) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: scripts) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.runtimeConfiguration) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.selectedPresetID) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.chatAppearance) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: store.theme) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onChange(of: demand?.id) { _, _ in synchronize(requestedScriptID: demand?.scriptID) }
        .onDisappear {
            isVisible = false
            store.conversationScriptRuntime.setVisible(false, store: store, conversationID: conversationID)
            session.stop(context: .init(conversationID: conversationID))
        }
    }

    private func synchronize(requestedScriptID: String?) {
        guard isVisible else { return }
        guard presentationActive else {
            store.conversationScriptRuntime.setVisible(false, store: store, conversationID: conversationID)
            return
        }
        store.conversationScriptRuntime.setVisible(true, store: store, conversationID: conversationID,
                                                  requestedScriptID: requestedScriptID)
    }
}

private struct ChatScriptConsentAnchor: UIViewRepresentable {
    let store: AppStore
    let conversationID: UUID

    func makeCoordinator() -> String { UUID().uuidString }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let revision = store.recoveryRevision
        HelperExternalResourceConsent.shared.requestInitialAccess(
            documentID: context.coordinator, store: store, from: view, allowsTransparentView: true,
            isCurrent: { [weak store, conversationID] in
                guard let store else { return false }
                return !store.isRecovering && store.recoveryRevision == revision
                    && store.state.selectedConversationID == conversationID
                    && store.runtimeConfiguration.enabled && store.runtimeConfiguration.runScripts
            }, reload: {})
    }

    static func dismantleUIView(_ view: UIView, coordinator: String) {
        HelperExternalResourceConsent.shared.cancel(documentID: coordinator)
    }
}

/// A single tap opens the selected source in a native script sheet.
struct ScriptFloatingWindowButton: View {
    @Environment(AppStore.self) private var store
    let context: HelperRuntimeContext
    let title: String
    let windowSession: ScriptWindowSession

    var body: some View {
        Button {
            openWindows()
        } label: {
            Label(title, systemImage: "macwindow.on.rectangle")
        }
        .disabled(!store.hasAvailableRuntimeScripts(context: context, excludingPresentedSource: true))
        .accessibilityLabel(title)
        .accessibilityHint(String(localized: "在独立窗口中打开当前来源的脚本界面"))
    }

    private func openWindows() {
        let scripts = ScriptWindowSession.runnableScripts(store: store, context: context)
        windowSession.present(store: store, context: context, scripts: scripts, title: title)
    }
}

import UIKit
import WebKit

/// The document itself grows with the transcript. A real nested overflow surface
/// or an explicitly author-cropped root may consume a drag; other drags continue
/// to the transcript table.
/// This boundary never navigates, evaluates author code or changes the DOM.
@MainActor final class MessageHTMLWebView: WKWebView {
    private var messageScrollGate: MessageHTMLScrollAxisGate?
    /// Set only from this document's validated layout report. Default document
    /// growth belongs to the transcript; an author-cropped root may opt in.
    var allowsRootHorizontalScrolling = false
    var allowsRootVerticalScrolling = false

    func allowsRootContentScrolling(on axis: MessageHTMLScrollAxis) -> Bool {
        axis == .horizontal ? allowsRootHorizontalScrolling : allowsRootVerticalScrolling
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        messageScrollGate = MessageHTMLScrollAxisGate(webView: self)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        messageScrollGate = MessageHTMLScrollAxisGate(webView: self)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        if event?.type == .touches { messageScrollGate?.prepareHit(target) }
        return target
    }
}

nonisolated enum MessageHTMLScrollAxis: Equatable, Sendable {
    case horizontal, vertical

    static func intended(by translation: CGPoint, threshold: CGFloat = 6) -> Self? {
        guard translation.x.isFinite, translation.y.isFinite, threshold.isFinite, threshold > 0 else { return nil }
        let x = abs(translation.x), y = abs(translation.y)
        guard max(x, y) >= threshold else { return nil }
        return x > y ? .horizontal : .vertical
    }
}

/// Insets and offsets use UIScrollView's content coordinates. Finger movement
/// has the opposite sign to content offset movement. Bounce alone is not a
/// scroll range and must not trap a transcript drag in a short HTML panel.
nonisolated struct MessageHTMLScrollRange {
    let minimum: CGFloat
    let maximum: CGFloat
    let offset: CGFloat

    init?(viewport: CGFloat, content: CGFloat, leadingInset: CGFloat, trailingInset: CGFloat, offset: CGFloat) {
        guard viewport.isFinite, viewport > 0, content.isFinite, content >= 0,
              leadingInset.isFinite, trailingInset.isFinite, offset.isFinite else { return nil }
        let minimum = -leadingInset
        let maximum = max(minimum, content - viewport + trailingInset)
        guard minimum.isFinite, maximum.isFinite, (maximum - minimum).isFinite else { return nil }
        self.minimum = minimum
        self.maximum = maximum
        self.offset = offset
    }

    func canConsume(fingerTranslation: CGFloat) -> Bool {
        let tolerance: CGFloat = 0.5
        guard fingerTranslation.isFinite, fingerTranslation != 0, maximum - minimum > tolerance else { return false }
        return fingerTranslation < 0 ? offset < maximum - tolerance : offset > minimum + tolerance
    }
}

/// A child pan waits for one initial axis/range decision. If an inner surface
/// has room in the requested direction, this recognizer fails and WebKit keeps
/// its normal scrolling. Otherwise it recognizes without cancelling touches,
/// letting the enclosing transcript own the drag. It cannot prevent that table,
/// text selection, taps or author control recognizers.
@MainActor final class MessageHTMLScrollAxisGate: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var webView: WKWebView?
    private var managedPans: [ObjectIdentifier: WeakPan] = [:]
    private var registrationCount = 0
    private var activeTouches: Set<UITouch> = []
    private var firstTouch: UITouch?
    private var initialLocation: CGPoint?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        webView.addGestureRecognizer(self)
        register(webView.scrollView.panGestureRecognizer)
    }

    required init?(coder: NSCoder) { return nil }

    func prepareHit(_ target: UIView?) {
        guard let webView else { return }
        for scroll in Self.scrollCandidates(from: target, in: webView) { register(scroll.panGestureRecognizer) }
    }

    /// Inspect only the actual native hit chain. No view-tree scan on layout
    /// and no private WebKit class names. Root scrolling requires an explicit
    /// current-document author-overflow report, rather than content size alone.
    static func scrollCandidates(from target: UIView?, in webView: WKWebView,
                                 allowsRootContentScrolling: Bool = false) -> [UIScrollView] {
        var result: [UIScrollView] = []
        var current = target
        while let view = current, view !== webView {
            if let scroll = view as? UIScrollView,
               scroll !== webView.scrollView || allowsRootContentScrolling { result.append(scroll) }
            current = view.superview
        }
        return current === webView ? result : []
    }

    private func register(_ pan: UIPanGestureRecognizer) {
        let id = ObjectIdentifier(pan)
        guard managedPans[id]?.value !== pan else { return }
        managedPans[id] = WeakPan(pan)
        pan.require(toFail: self)
        registrationCount += 1
        if registrationCount >= 32 {
            managedPans = managedPans.filter { $0.value.value != nil }
            registrationCount = 0
        }
    }

    private func manages(_ recognizer: UIGestureRecognizer) -> Bool {
        guard managedPans[ObjectIdentifier(recognizer)]?.value === recognizer,
              let webView, let view = recognizer.view else { return false }
        return view === webView || view.isDescendant(of: webView)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let webView, let target = touch.view else { return false }
        return target === webView || target.isDescendant(of: webView)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        !manages(otherGestureRecognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.formUnion(touches)
        guard activeTouches.count == 1 else { releaseMultipleTouches(); return }
        guard firstTouch == nil, let touch = touches.first else { return }
        firstTouch = touch
        initialLocation = touch.location(in: webView)
        prepareHit(touch.view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard activeTouches.count == 1 else { releaseMultipleTouches(); return }
        if state == .began || state == .changed { state = .changed; return }
        guard state == .possible, let firstTouch, touches.contains(firstTouch),
              let initialLocation, let webView else { return }
        let location = firstTouch.location(in: webView)
        let translation = CGPoint(x: location.x - initialLocation.x, y: location.y - initialLocation.y)
        guard let axis = MessageHTMLScrollAxis.intended(by: translation) else { return }
        let amount = axis == .horizontal ? translation.x : translation.y
        let rootAllowed = (webView as? MessageHTMLWebView)?.allowsRootContentScrolling(on: axis) == true
        let canConsume = Self.scrollCandidates(from: firstTouch.view, in: webView,
                                              allowsRootContentScrolling: rootAllowed).contains { scroll in
            guard scroll.isScrollEnabled, scroll.panGestureRecognizer.isEnabled,
                  scroll.isUserInteractionEnabled, !scroll.isHidden, scroll.alpha > 0.01 else { return false }
            let insets = scroll.adjustedContentInset
            let range: MessageHTMLScrollRange?
            if axis == .horizontal {
                range = .init(viewport: scroll.bounds.width, content: scroll.contentSize.width,
                              leadingInset: insets.left, trailingInset: insets.right, offset: scroll.contentOffset.x)
            } else {
                range = .init(viewport: scroll.bounds.height, content: scroll.contentSize.height,
                              leadingInset: insets.top, trailingInset: insets.bottom, offset: scroll.contentOffset.y)
            }
            return range?.canConsume(fingerTranslation: amount) == true
        }
        state = canConsume ? .failed : .began
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        activeTouches.subtract(touches)
        guard activeTouches.isEmpty else { return }
        state = state == .began || state == .changed ? (cancelled ? .cancelled : .ended) : .failed
    }

    private func releaseMultipleTouches() {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
        firstTouch = nil
        initialLocation = nil
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { manages(preventedGestureRecognizer) }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    private final class WeakPan {
        weak var value: UIPanGestureRecognizer?
        init(_ value: UIPanGestureRecognizer) { self.value = value }
    }
}

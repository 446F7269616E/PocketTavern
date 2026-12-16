import SwiftUI
import UIKit

/// Observe upward movement independently of content height. This observer never
/// recognizes or cancels a gesture, so row swipes and button taps stay native.
struct CollapsibleSearchPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let hasQuery: Bool

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .gesture(SearchCollapseGesture {
                if isPresented { isPresented = false }
            })
    }
}

private struct SearchCollapseGesture: UIGestureRecognizerRepresentable {
    let collapse: () -> Void

    func makeUIGestureRecognizer(context: Context) -> SearchCollapseObserver {
        let observer = SearchCollapseObserver()
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.collapse = collapse
        return observer
    }

    func updateUIGestureRecognizer(_ recognizer: SearchCollapseObserver, context: Context) {
        recognizer.collapse = collapse
    }
}

private final class SearchCollapseObserver: UIGestureRecognizer {
    var collapse: (() -> Void)?
    private var origin: CGPoint?
    private var observedTouch: UITouch?
    private var delivered = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard observedTouch == nil, touches.count == 1, let touch = touches.first else { state = .failed; return }
        observedTouch = touch
        origin = touch.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !delivered, let touch = observedTouch, touches.contains(touch), let origin else { return }
        let current = touch.location(in: view)
        let horizontal = current.x - origin.x, vertical = current.y - origin.y
        if abs(horizontal) > 18 && abs(horizontal) > abs(vertical) { state = .failed; return }
        if vertical < -20 && -vertical > abs(horizontal) * 1.5 {
            delivered = true
            collapse?()
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() {
        super.reset()
        origin = nil; observedTouch = nil; delivered = false
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

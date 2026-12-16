import SwiftUI
import UIKit
import WebKit

/// An optional root-page shortcut layered on the system TabView. This never
/// replaces its tab bar, installs a global drag overlay, or drives page offsets.
struct RootTabSwipeGesture: UIViewControllerRepresentable {
    let canMove: (Int) -> Bool
    let onMove: (Int) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.canMove = canMove
        controller.onMove = onMove
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.canMove = canMove
        controller.onMove = onMove
        controller.installIfNeeded()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.uninstall()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var canMove: ((Int) -> Bool)?
        var onMove: ((Int) -> Void)?
        private weak var tabController: UITabBarController?
        private weak var initialTouchView: UIView?
        private weak var initialContentView: UIView?
        private var initialPoint: CGPoint?
        private var initialTabIndex: Int?
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.minimumNumberOfTouches = 1
            recognizer.maximumNumberOfTouches = 1
            // This shortcut accepts only noninteractive root-page whitespace.
            // It never cancels a row tap or competes for row swipe actions.
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        override func loadView() {
            view = UIView(frame: .zero)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil { uninstall() } else { installIfNeeded() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfNeeded()
        }

        func installIfNeeded() {
            var ancestor: UIViewController? = parent
            while let current = ancestor {
                if let found = findTabController(in: current) {
                    guard tabController !== found else { return }
                    uninstall()
                    tabController = found
                    found.view.addGestureRecognizer(pan)
                    return
                }
                ancestor = current.parent
            }
        }

        func uninstall() {
            pan.view?.removeGestureRecognizer(pan)
            tabController = nil
            resetTouch()
        }

        private func findTabController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let result = findTabController(in: child) { return result }
            }
            return nil
        }

        private func rootIsAvailable() -> Bool {
            guard !UIAccessibility.isVoiceOverRunning,
                  let tabs = tabController, let selected = tabs.selectedViewController,
                  !hasPushedNavigation(in: selected), !hasFirstResponder(in: selected.view) else { return false }
            var ancestor: UIViewController? = selected
            while let controller = ancestor {
                if controller.presentedViewController != nil || controller.isBeingDismissed || controller.isBeingPresented { return false }
                ancestor = controller.parent
            }
            return true
        }

        private func hasPushedNavigation(in controller: UIViewController) -> Bool {
            if let navigation = controller as? UINavigationController,
               navigation.viewControllers.count > 1 || navigation.transitionCoordinator != nil { return true }
            return controller.children.contains { hasPushedNavigation(in: $0) }
        }

        private func hasFirstResponder(in view: UIView) -> Bool {
            view.isFirstResponder || view.subviews.contains { hasFirstResponder(in: $0) }
        }

        private func isExcluded(_ view: UIView?) -> Bool {
            var ancestor = view
            while let current = ancestor {
                if current is UIControl || current is UITextView || current is WKWebView || current is UILabel ||
                    current is UITableViewCell || current is UICollectionViewCell ||
                    current is UINavigationBar || current is UITabBar || current is UIToolbar { return true }
                let traits = current.accessibilityTraits
                if !traits.intersection([.adjustable, .link, .keyboardKey, .searchField, .toggleButton, .allowsDirectInteraction]).isEmpty { return true }
                if traits.contains(.button) { return true }
                if let scroll = current as? UIScrollView,
                   scroll.contentSize.width > scroll.bounds.width + 1 || scroll.isDecelerating { return true }
                if let table = current as? UITableView, table.isEditing { return true }
                if let collection = current as? UICollectionView, collection.isEditing { return true }
                ancestor = current.superview
            }
            return false
        }

        /// SwiftUI's hit view need not be the row's UIKit cell. Query the
        /// selected page's public list geometry before accepting any shortcut,
        /// including the horizontal padding around the visible row content.
        private func isProtectedRegion(_ point: CGPoint, in view: UIView, host: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0.01, view.window != nil else { return false }
            let local = view.convert(point, from: host)
            guard view.bounds.contains(local) else { return false }
            if view is UIControl || view is UITextView || view is WKWebView || view is UILabel ||
                view is UINavigationBar || view is UITabBar || view is UIToolbar { return true }
            if let table = view as? UITableView {
                if table.isEditing || table.indexPathForRow(at: local) != nil { return true }
                let rows = table.indexPathsForVisibleRows ?? []
                if rows.contains(where: { containsRowBand(table.rectForRow(at: $0), y: local.y) }) { return true }
                let sections = Set(rows.map(\.section))
                if sections.contains(where: {
                    containsRowBand(table.rectForHeader(inSection: $0), y: local.y)
                        || containsRowBand(table.rectForFooter(inSection: $0), y: local.y)
                }) { return true }
                if [table.tableHeaderView, table.tableFooterView].compactMap({ $0 }).contains(where: {
                    containsRowBand($0.frame, y: local.y)
                }) { return true }
            }
            if let collection = view as? UICollectionView {
                if collection.isEditing || collection.indexPathForItem(at: local) != nil { return true }
                let band = CGRect(x: collection.bounds.minX, y: local.y, width: collection.bounds.width, height: 1)
                let attributes = collection.collectionViewLayout.layoutAttributesForElements(in: band) ?? []
                if attributes.contains(where: {
                    $0.representedElementCategory != .decorationView && containsRowBand($0.frame, y: local.y)
                }) { return true }
            }
            if let scroll = view as? UIScrollView,
               scroll.contentSize.width > scroll.bounds.width + 1 || scroll.isDecelerating { return true }
            return view.subviews.contains { isProtectedRegion(point, in: $0, host: host) }
        }

        private func containsRowBand(_ frame: CGRect, y: CGFloat) -> Bool {
            !frame.isNull && !frame.isInfinite && frame.height > 0 && y >= frame.minY && y <= frame.maxY
        }

        private func resetTouch() {
            initialTouchView = nil
            initialContentView = nil
            initialPoint = nil
            initialTabIndex = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            resetTouch()
            guard rootIsAvailable(), let tabs = tabController, let host = tabs.view,
                  let content = tabs.selectedViewController?.view else { return false }
            let point = touch.location(in: host)
            let leadingEdge = max(28, host.safeAreaInsets.left + 16)
            let trailingEdge = max(28, host.safeAreaInsets.right + 16)
            guard point.x > leadingEdge, point.x < host.bounds.width - trailingEdge,
                  point.y > host.safeAreaInsets.top + 44,
                  point.y < host.bounds.height - host.safeAreaInsets.bottom - 72 else { return false }
            guard !isExcluded(touch.view), !isProtectedRegion(point, in: content, host: host) else { return false }
            initialTouchView = touch.view
            initialContentView = content
            initialPoint = point
            initialTabIndex = tabs.selectedIndex
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard rootIsAvailable(), !isExcluded(initialTouchView), let host = pan.view,
                  let point = initialPoint, let content = initialContentView,
                  initialTabIndex == tabController?.selectedIndex,
                  content === tabController?.selectedViewController?.view,
                  !isProtectedRegion(point, in: content, host: host) else { return false }
            let velocity = pan.velocity(in: host)
            let translation = pan.translation(in: host)
            let direction = velocity.x < 0 ? 1 : -1
            guard abs(velocity.x) > 180, abs(velocity.x) > abs(velocity.y) * 2,
                  abs(translation.x) > abs(translation.y) * 1.8,
                  canMove?(direction) == true else { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            // The system's interactive navigation gesture always wins, even
            // while a navigation transition is settling between controllers.
            other is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard initialPoint != nil, let scroll = other.view as? UIScrollView,
                  other === scroll.panGestureRecognizer,
                  scroll.contentSize.width <= scroll.bounds.width + 1 else { return false }
            // Only a touch already accepted as blank space waits for our axis
            // decision. A vertical gesture fails immediately in shouldBegin;
            // touches in any row never enter this competition at all.
            return true
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .cancelled || recognizer.state == .failed {
                resetTouch()
                return
            }
            guard recognizer.state == .ended else { return }
            defer { resetTouch() }
            guard rootIsAvailable(), initialTabIndex == tabController?.selectedIndex,
                  let host = recognizer.view else { return }
            let translation = recognizer.translation(in: host)
            let velocity = recognizer.velocity(in: host)
            guard abs(translation.x) > abs(translation.y) * 1.8,
                  abs(translation.x) >= 64 || (abs(translation.x) >= 36 && abs(velocity.x) >= 500),
                  velocity.x == 0 || velocity.x * translation.x > 0 else { return }
            let direction = translation.x < 0 ? 1 : -1
            if canMove?(direction) == true { onMove?(direction) }
        }
    }
}

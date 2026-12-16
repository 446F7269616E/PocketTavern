import XCTest
import UIKit
import WebKit
@testable import TavernPocket

final class MessageHTMLScrollTests: XCTestCase {
    func testInnerPanelOnlyConsumesFingerDirectionWithAvailableContent() throws {
        let top = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 600,
            leadingInset: 12, trailingInset: 8, offset: -12))
        XCTAssertTrue(top.canConsume(fingerTranslation: -10))
        XCTAssertFalse(top.canConsume(fingerTranslation: 10))
        let bottom = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 600,
            leadingInset: 12, trailingInset: 8, offset: 408))
        XCTAssertFalse(bottom.canConsume(fingerTranslation: -10))
        XCTAssertTrue(bottom.canConsume(fingerTranslation: 10))
        let middle = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 600,
            leadingInset: 0, trailingInset: 0, offset: 100))
        XCTAssertTrue(middle.canConsume(fingerTranslation: -10))
        XCTAssertTrue(middle.canConsume(fingerTranslation: 10))
        XCTAssertFalse(middle.canConsume(fingerTranslation: 0))
    }

    func testShortContentAndBounceDoNotClaimTranscriptDrags() throws {
        for offset: CGFloat in [-30, 0, 40] {
            let range = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 100,
                leadingInset: 0, trailingInset: 0, offset: offset))
            XCTAssertFalse(range.canConsume(fingerTranslation: -10))
            XCTAssertFalse(range.canConsume(fingerTranslation: 10))
        }
        let noRoom = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 200.25,
            leadingInset: 0, trailingInset: 0, offset: 0))
        XCTAssertFalse(noRoom.canConsume(fingerTranslation: -10))
    }

    func testInvalidGeometryAndMovementCannotCreateScrollConsumption() throws {
        XCTAssertNil(MessageHTMLScrollRange(viewport: 0, content: 600, leadingInset: 0, trailingInset: 0, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: .infinity, content: 600, leadingInset: 0, trailingInset: 0, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: 200, content: .nan, leadingInset: 0, trailingInset: 0, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: 200, content: -1, leadingInset: 0, trailingInset: 0, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: 200, content: 600, leadingInset: .nan, trailingInset: 0, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: 200, content: 600, leadingInset: 0, trailingInset: .infinity, offset: 0))
        XCTAssertNil(MessageHTMLScrollRange(viewport: 200, content: 600, leadingInset: 0, trailingInset: 0, offset: .nan))
        let range = try XCTUnwrap(MessageHTMLScrollRange(viewport: 200, content: 600,
            leadingInset: 0, trailingInset: 0, offset: 100))
        XCTAssertFalse(range.canConsume(fingerTranslation: .infinity))
        XCTAssertFalse(range.canConsume(fingerTranslation: .nan))
    }

    func testAxisDecisionWaitsForIntentAndKeepsHorizontalPanelsIndependent() {
        XCTAssertNil(MessageHTMLScrollAxis.intended(by: CGPoint(x: 3, y: 4)))
        XCTAssertEqual(MessageHTMLScrollAxis.intended(by: CGPoint(x: 12, y: 3)), .horizontal)
        XCTAssertEqual(MessageHTMLScrollAxis.intended(by: CGPoint(x: 3, y: -12)), .vertical)
        XCTAssertNil(MessageHTMLScrollAxis.intended(by: CGPoint(x: CGFloat.nan, y: 10)))
        XCTAssertNil(MessageHTMLScrollAxis.intended(by: CGPoint(x: 10, y: 10), threshold: 0))
    }

    @MainActor func testHitChainUsesOnlyNestedSurfacesAndNeverTheWholeHTMLPage() {
        let webView = MessageHTMLWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 600),
                                         configuration: WKWebViewConfiguration())
        let panel = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let inner = UIScrollView(frame: panel.bounds)
        let target = UIView(frame: inner.bounds)
        webView.scrollView.addSubview(panel)
        panel.addSubview(inner)
        inner.addSubview(target)
        let chain = MessageHTMLScrollAxisGate.scrollCandidates(from: target, in: webView)
        XCTAssertEqual(chain.count, 2)
        XCTAssertTrue(chain.first === inner)
        XCTAssertTrue(chain.last === panel)
        XCTAssertFalse(chain.contains { $0 === webView.scrollView })
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: webView.scrollView, in: webView).isEmpty)
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: UIView(), in: webView).isEmpty)
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: nil, in: webView).isEmpty)
        // Native selection/control gestures retain their original delegates.
        XCTAssertTrue(webView.gestureRecognizers?.contains { $0 is MessageHTMLScrollAxisGate } == true)
    }

    @MainActor func testWholePageScrollingRequiresExplicitAuthorOverflowPermission() {
        let webView = MessageHTMLWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 600),
                                         configuration: WKWebViewConfiguration())
        let content = UIView(frame: webView.bounds)
        webView.scrollView.addSubview(content)
        XCTAssertFalse(webView.allowsRootHorizontalScrolling)
        XCTAssertFalse(webView.allowsRootVerticalScrolling)
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: content, in: webView,
            allowsRootContentScrolling: webView.allowsRootContentScrolling(on: .vertical)).isEmpty)
        webView.allowsRootHorizontalScrolling = true
        let allowed = MessageHTMLScrollAxisGate.scrollCandidates(from: content, in: webView,
            allowsRootContentScrolling: webView.allowsRootContentScrolling(on: .horizontal))
        XCTAssertEqual(allowed.count, 1)
        XCTAssertTrue(allowed.first === webView.scrollView)
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: content, in: webView,
            allowsRootContentScrolling: webView.allowsRootContentScrolling(on: .vertical)).isEmpty)
        webView.allowsRootHorizontalScrolling = false
        webView.allowsRootVerticalScrolling = true
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: content, in: webView,
            allowsRootContentScrolling: webView.allowsRootContentScrolling(on: .horizontal)).isEmpty)
        XCTAssertTrue(MessageHTMLScrollAxisGate.scrollCandidates(from: content, in: webView,
            allowsRootContentScrolling: webView.allowsRootContentScrolling(on: .vertical)).first === webView.scrollView)
    }
}

import Foundation
import CoreGraphics
import XCTest
#if canImport(TavernPocketCore)
@testable import TavernPocketCore
#else
@testable import TavernPocket
#endif

final class TranscriptPolicyTests: XCTestCase {
    func testShortSendMovesUserAboveAnswerWithBoundedSpace() {
        let result = layout(user: CGRect(x: 0, y: 1000, width: 360, height: 70), end: 1160)
        XCTAssertLessThan(result.anchor, 1000)
        XCTAssertGreaterThan(result.anchor, 950)
        XCTAssertGreaterThan(result.tailSpace, 0)
        XCTAssertLessThanOrEqual(result.tailSpace, 600)
        XCTAssertEqual(result.anchor, result.followOffset)
    }
    func testLongUserKeepsTailAndReplyEntranceVisible() {
        let result = layout(user: CGRect(x: 0, y: 1000, width: 360, height: 1400), end: 2500)
        XCTAssertGreaterThan(result.anchor, 1900)
        XCTAssertLessThan(result.anchor, 2400)
        XCTAssertLessThanOrEqual(result.tailSpace, 600)
    }
    func testSpaceShrinksAsAnswerGrowsWithoutMovingAnchorEarly() {
        let user = CGRect(x: 0, y: 1000, width: 360, height: 70)
        let first = layout(user: user, end: 1160), middle = layout(user: user, end: 1400), last = layout(user: user, end: 2200)
        XCTAssertEqual(first.anchor, middle.anchor)
        XCTAssertEqual(first.followOffset, middle.followOffset)
        XCTAssertGreaterThan(first.tailSpace, middle.tailSpace)
        XCTAssertEqual(last.tailSpace, 0)
        XCTAssertGreaterThan(last.followOffset, last.anchor)
    }
    func testEmptyHistoryKeyboardAndRotationUseActualViewport() {
        for height: CGFloat in [240, 420, 600, 900] {
            let result = ChatTranscriptScrollPolicy.submittedTurn(userRect: CGRect(x: 0, y: 8, width: 360, height: 70), contentEnd: 160, viewportHeight: height, topInset: 8, bottomInset: 8)
            XCTAssertGreaterThanOrEqual(result.anchor, -8)
            XCTAssertGreaterThanOrEqual(result.tailSpace, 0)
            XCTAssertLessThanOrEqual(result.tailSpace, height - 16)
        }
    }
    func testManualReadingRemainsUntilExplicitResume() {
        var state = ChatTranscriptFollowState.submittedTurn(UUID())
        XCTAssertTrue(state.isFollowing)
        state.userTookControl()
        for _ in 0..<1000 { XCTAssertFalse(state.isFollowing) }
        state.resumeLatest()
        XCTAssertTrue(state.isFollowing)
    }
    func testWindowsDoNotChangeDataAt20Through1000Messages() {
        for total in [20, 100, 500, 1000] {
            let messages = Array(0..<total)
            let window = ChatTranscriptRenderWindow(totalCount: total, limit: 50, requestedCount: 0)
            XCTAssertEqual(window.visibleRange.count, min(total, 50))
            XCTAssertEqual(messages[window.visibleRange].last, total - 1)
            XCTAssertEqual(messages.count, total)
            XCTAssertEqual(window.hiddenCount + window.visibleRange.count, total)
        }
    }
    func testHistoryExpansionAllAndInvalidLimits() {
        XCTAssertEqual(ChatTranscriptRenderWindow.expandedCount(current: 0, limit: 50, total: 1000), 100)
        XCTAssertEqual(ChatTranscriptRenderWindow.expandedCount(current: 950, limit: 50, total: 980), 980)
        XCTAssertEqual(ChatTranscriptRenderWindow(totalCount: 1000, limit: 0, requestedCount: 0).visibleRange, 0..<1000)
        XCTAssertEqual(ChatTranscriptRenderWindow(totalCount: -1, limit: 50, requestedCount: 0).visibleRange, 0..<0)
    }
    func testLatestTwoModelWindowAndPendingGenerationHandoff() {
        let ids = (0..<4).map { _ in UUID() }
        let archived = ChatMessageExpansionWindow(assistantMessageIDs: Array(ids.prefix(3)))
        XCTAssertEqual(archived.automaticMessageIDs, Set([ids[1], ids[2]]))
        let pending = ChatMessageExpansionWindow(assistantMessageIDs: Array(ids.prefix(3)), generationID: ids[3])
        XCTAssertEqual(pending.automaticMessageIDs, Set([ids[2], ids[3]]))
        XCTAssertEqual(ChatMessageExpansionWindow(assistantMessageIDs: ids).automaticMessageIDs, pending.automaticMessageIDs)
        let regeneration = ChatMessageExpansionWindow(assistantMessageIDs: ids, generationID: UUID(), replacingMessageID: ids[3])
        XCTAssertEqual(regeneration.automaticMessageIDs, pending.automaticMessageIDs)
        XCTAssertEqual(regeneration.assistantMessageIDs, Set(ids))
    }

    func testEmptyAndSingleModelWindows() {
        XCTAssertTrue(ChatMessageExpansionWindow(assistantMessageIDs: []).automaticMessageIDs.isEmpty)
        let id = UUID()
        XCTAssertEqual(ChatMessageExpansionWindow(assistantMessageIDs: [id]).automaticMessageIDs, [id])
        XCTAssertEqual(ChatMessageExpansionWindow(assistantMessageIDs: [], generationID: id).automaticMessageIDs, [id])
    }

    func testNonModelMessagesNeverConsumeAutomaticReplySlots() {
        let replies = (0..<4).map { _ in UUID() }
        let nonModels = (0..<8).map { _ in UUID() }
        let window = ChatMessageExpansionWindow(assistantMessageIDs: replies, nonAssistantMessageIDs: nonModels)
        XCTAssertEqual(window.automaticOrderedMessageIDs, Array(replies.suffix(2)))
        XCTAssertEqual(window.nonAssistantMessageIDs, Set(nonModels))
        let pending = ChatMessageExpansionWindow(assistantMessageIDs: replies, nonAssistantMessageIDs: nonModels,
                                                 generationID: UUID(), automaticExpandedMessageCount: 3)
        XCTAssertEqual(pending.automaticMessageIDs.count, 3)
        XCTAssertEqual(pending.nonAssistantMessageIDs, Set(nonModels))
    }

    func testCompleteMessageHeightSurvivesDetachedAndZeroSizeHosts() {
        var viewport = ChatMessageViewportState()
        let size = CGSize(width: 320, height: 1200)
        XCTAssertTrue(viewport.attach(size: size))
        viewport.confirm(height: 1200)
        XCTAssertEqual(viewport.presentationSize(in: CGSize(width: 320, height: 80)).height, 1200)
        XCTAssertTrue(viewport.acceptsMeasurement(size: size, isInWindow: true))
        viewport.detach()
        XCTAssertFalse(viewport.acceptsMeasurement(size: size, isInWindow: true))
        XCTAssertFalse(viewport.attach(size: .zero))
        viewport.confirm(height: 36)
        XCTAssertEqual(viewport.retainedHeight, 1200)
        XCTAssertTrue(viewport.attach(size: size))
        XCTAssertEqual(viewport.retainedHeight, 1200)
        XCTAssertFalse(viewport.acceptsMeasurement(size: .zero, isInWindow: true))
        XCTAssertFalse(viewport.acceptsMeasurement(size: size, isInWindow: false))
        XCTAssertFalse(viewport.acceptsMeasurement(size: CGSize(width: 100, height: 1200), isInWindow: true))
        // Genuine author interaction can still shrink an attached document.
        viewport.confirm(height: 600)
        XCTAssertEqual(viewport.retainedHeight, 600)
        XCTAssertEqual(viewport.presentationSize(in: CGSize(width: 320, height: 1200)).height, 600)
        XCTAssertFalse(viewport.attach(size: CGSize(width: 320, height: 600)))
        viewport.resetContent()
        XCTAssertNil(viewport.retainedHeight)
    }
    private func layout(user: CGRect, end: CGFloat) -> ChatTranscriptScrollPolicy.TurnLayout {
        ChatTranscriptScrollPolicy.submittedTurn(userRect: user, contentEnd: end, viewportHeight: 600, topInset: 8, bottomInset: 8)
    }
}

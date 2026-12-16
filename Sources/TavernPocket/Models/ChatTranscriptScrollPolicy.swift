import Foundation
import CoreGraphics

/// Pure geometry shared by the native scroll owner and regression fixtures.
/// The turn gets at most one viewport of temporary space. As the answer grows,
/// real content replaces that space; no per-token scroll command is created.
nonisolated enum ChatTranscriptScrollPolicy {
    struct TurnLayout: Equatable {
        let anchor: CGFloat
        let tailSpace: CGFloat
        let followOffset: CGFloat
    }

    static func submittedTurn(userRect: CGRect, contentEnd: CGFloat, viewportHeight: CGFloat,
                              topInset: CGFloat, bottomInset: CGFloat) -> TurnLayout {
        let height = max(1, viewportHeight - topInset - bottomInset)
        let margin = min(24, height * 0.04)
        // Long user messages keep their last readable portion and leave room
        // for the answer; short messages enter the upper reading area.
        let userStart = max(userRect.minY, userRect.maxY - height * 0.55)
        let anchor = max(-topInset, userStart - topInset - margin)
        let tail = min(height, max(0, anchor + viewportHeight - bottomInset - contentEnd))
        let follow = max(anchor, contentEnd - viewportHeight + bottomInset)
        return TurnLayout(anchor: anchor, tailSpace: tail, followOffset: follow)
    }
}

nonisolated enum ChatTranscriptFollowState: Equatable {
    case latest
    case submittedTurn(UUID)
    case reading

    var isFollowing: Bool { self != .reading }
    mutating func userTookControl() { self = .reading }
    mutating func resumeLatest() { self = .latest }
}

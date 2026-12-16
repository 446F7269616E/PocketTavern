import SwiftUI
import UIKit

/// Reasoning stays native and inert. Toggling only changes the requested
/// disclosure state; it never starts a height animation in the transcript.
struct ReasoningView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    let buffer: GenerationTextBuffer?
    var streamSession: GenerationStreamSession? = nil
    var isReceiving = false
    var revealsIncrementally = true
    var outputSpeed: StreamingOutputSpeed = .followResponse
    var onRevealFinished: (() -> Void)? = nil
    @Binding var isExpanded: Bool

    init(text: String, isReceiving: Bool = false, isExpanded: Binding<Bool>) {
        self.text = text
        buffer = nil
        self.isReceiving = isReceiving
        _isExpanded = isExpanded
    }

    init(buffer: GenerationTextBuffer, isReceiving: Bool = false, isExpanded: Binding<Bool>,
         streamSession: GenerationStreamSession? = nil,
         revealsIncrementally: Bool = true,
         outputSpeed: StreamingOutputSpeed = .followResponse,
         onRevealFinished: (() -> Void)? = nil) {
        text = ""
        self.buffer = buffer
        self.streamSession = streamSession
        self.revealsIncrementally = revealsIncrementally
        self.outputSpeed = outputSpeed
        self.isReceiving = isReceiving
        self.onRevealFinished = onRevealFinished
        _isExpanded = isExpanded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    if isReceiving {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else { Image(systemName: "text.alignleft") }
                    Text(isReceiving ? String(localized: "思考中") : String(localized: "思考过程"))
                    Spacer(minLength: 8)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? String(localized: "已展开") : String(localized: "已收起"))
            .accessibilityHint(String(localized: "展开或收起模型返回的思考内容"))
            if isExpanded {
                if let buffer {
                    IncrementalStreamingText(buffer: buffer, font: .preferredFont(forTextStyle: .subheadline),
                                             color: .secondaryLabel, streamSession: streamSession, streamChannel: .thought,
                                             revealsIncrementally: !reduceMotion && revealsIncrementally,
                                             outputSpeed: outputSpeed,
                                             onRevealFinished: onRevealFinished)
                } else {
                    Text(verbatim: text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .scrollDisabled(true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

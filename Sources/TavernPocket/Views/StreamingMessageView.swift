import SwiftUI
import UIKit

/// A mounted row owns an explicit stream subscription. Observable text
/// presentations subscribe independently of hosted-cell reconfiguration.
struct ChatGenerationRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatPresentationActive) private var presentationActive
    let conversationID: UUID
    let character: ImportedCharacter?
    @Binding var reasoningExpansions: [UUID: Bool]
    var displayMessageID: UUID? = nil
    var fallbackDraft: GenerationDraft? = nil
    var isFinalizing = false
    var retryHTML: (() -> Void)? = nil
    var onRevealFinished: (() -> Void)? = nil
    var onSnapshot: ((GenerationDraft) -> Void)? = nil
    @State private var retention = StreamingDraftRetention()
    @State private var publishedDraft: GenerationDraft?
    @State private var subscription = StreamingRowSubscription()
    @State private var isVisible = false

    private var streamSession: GenerationStreamSession? {
        guard let operation = store.generation(for: conversationID),
              operation.conversationID == conversationID,
              displayMessageID == nil || operation.id == displayMessageID else { return nil }
        return operation.streamSession
    }

    private var displayedDraft: GenerationDraft? {
        let fallback = fallbackDraft.flatMap { $0.conversationID == conversationID ? $0 : nil }
        let retained = retention.draft.flatMap { $0.conversationID == conversationID ? $0 : nil }
        if let session = streamSession,
           !isFinalizing || (fallback ?? retained).map({ $0.id == session.id }) != false {
            return publishedDraft.flatMap { $0.id == session.id ? $0 : nil } ?? session.draft
        }
        return fallback ?? retained
    }

    var body: some View {
        Group {
            if let draft = displayedDraft {
                StreamingMessageView(draft: draft, character: character, isReasoningExpanded: Binding(
                    get: { reasoningExpansions[displayMessageID ?? draft.id] ?? false },
                    set: { reasoningExpansions[displayMessageID ?? draft.id] = $0 }
                ), streamSession: streamSession, isFinalizing: isFinalizing, retryHTML: retryHTML,
                   onRevealFinished: onRevealFinished)
                    .id(draft.id)
            }
        }
        .onAppear { isVisible = true; subscribe() }
        .onChange(of: streamSession?.id) { subscribe() }
        .onChange(of: presentationActive) { subscribe() }
        .onDisappear { isVisible = false; subscription.disconnect() }
    }

    private func subscribe() {
        guard isVisible, presentationActive else { subscription.disconnect(); return }
        let destination = $publishedDraft
        let retained = retention
        let snapshot = onSnapshot
        subscription.connect(streamSession) { draft in
            // Capture only these locations, rather than the entire View and its
            // subscription. Every publication also updates the handoff cache.
            retained.draft = draft
            snapshot?(draft)
            // The text leaves subscribe to the session themselves. Publishing
            // each text revision here also rebuilt the avatar, bubble and
            // disclosure hierarchy for the same batch. Only structural changes
            // need to invalidate this row; retain every batch for final handoff.
            // Finalization also carries exact reveal checkpoints; do not fold
            // together its last raw/regex snapshots merely because both are
            // nonempty and have the same phase.
            guard draft.phase == .finalizing ||
                    (destination.wrappedValue.map({ !Self.hasSameStructure($0, draft) }) ?? true) else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { destination.wrappedValue = draft }
        }
    }

    private static func hasSameStructure(_ lhs: GenerationDraft, _ rhs: GenerationDraft) -> Bool {
        lhs.id == rhs.id && lhs.conversationID == rhs.conversationID &&
        lhs.phase == rhs.phase && lhs.outputSpeed == rhs.outputSpeed && lhs.modelName == rhs.modelName &&
        lhs.output.isEmpty == rhs.output.isEmpty && lhs.thought.isEmpty == rhs.thought.isEmpty
    }
}

@MainActor private final class StreamingRowSubscription {
    private weak var session: GenerationStreamSession?
    private var token: UUID?

    func connect(_ next: GenerationStreamSession?, receive: @escaping @MainActor (GenerationDraft) -> Void) {
        guard session !== next || token == nil else { return }
        disconnect()
        guard let next else { return }
        session = next
        let id = next.id
        token = next.observe { [weak self] draft in
            guard self?.session?.id == id else { return }
            receive(draft)
        }
    }

    func disconnect() {
        if let session, let token { session.removeObserver(token) }
        token = nil
        session = nil
    }
}

/// Retaining the shared buffers lets the final row use the latest accepted text
/// after the operation has left AppStore, without waiting for a SwiftUI pass.
@MainActor private final class StreamingDraftRetention {
    var draft: GenerationDraft?
}

struct StreamingMessageView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    let draft: GenerationDraft
    let character: ImportedCharacter?
    @Binding var isReasoningExpanded: Bool
    var streamSession: GenerationStreamSession? = nil
    var isFinalizing = false
    var retryHTML: (() -> Void)? = nil
    var onRevealFinished: (() -> Void)? = nil
    @State private var completion = StreamingMessageRevealCompletion()

    private var hasReasoning: Bool { !draft.thought.isEmpty }
    private var revealsIncrementally: Bool {
        !reduceMotion && !isFinalizing && draft.phase != .finalizing && draft.outputSpeed.animatesReceivedText
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            CharacterAvatar(data: character?.avatarData, name: character?.name ?? String(localized: "角色"), size: 32)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(character?.name ?? String(localized: "角色"))
                        .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    if let model = draft.modelName, !model.isEmpty {
                        Text(verbatim: model).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                            .textSelection(.enabled)
                    }
                }
                if hasReasoning {
                    ReasoningView(buffer: draft.thought, isReceiving: !isFinalizing && draft.output.isEmpty,
                                  isExpanded: $isReasoningExpanded,
                                  streamSession: streamSession,
                                  revealsIncrementally: revealsIncrementally, outputSpeed: draft.outputSpeed,
                                  onRevealFinished: isFinalizing ? {
                        completion.thought = StreamingRevealCheckpoint(bufferID: draft.thought.id, revision: draft.thought.revision)
                        reportRevealFinishedIfReady()
                    } : nil)
                }
                if !draft.output.isEmpty {
                    // Keep partial HTML and incomplete Markdown literal. The
                    // persisted completed message uses the normal display pipeline.
                    IncrementalStreamingText(
                        buffer: draft.output,
                        font: .systemFont(ofSize: store.chatAppearance.resolvedFontSize * textScale),
                        color: UIColor(store.chatAppearance.bodyColor?.color ?? Color.primary),
                        quoteColor: UIColor(store.chatAppearance.quoteColor?.color ?? store.theme.accent),
                        lineSpacing: store.chatAppearance.resolvedLineSpacing,
                        streamSession: streamSession,
                        // Default output follows received network batches. A
                        // character queue is only an explicit typing effect.
                        revealsIncrementally: revealsIncrementally,
                        outputSpeed: draft.outputSpeed,
                        onRevealFinished: isFinalizing ? {
                            completion.output = StreamingRevealCheckpoint(bufferID: draft.output.id, revision: draft.output.revision)
                            reportRevealFinishedIfReady()
                        } : nil
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if !hasReasoning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(draft.phase == .preparing ? String(localized: "正在准备提示词…") : String(localized: "等待模型响应…"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: UIFont.systemFont(ofSize: store.chatAppearance.resolvedFontSize * textScale).lineHeight, alignment: .leading)
                }
                if let retryHTML {
                    MessageHTMLLoadingStatus(retry: retryHTML)
                } else {
                    Text(isFinalizing || draft.phase == .finalizing ? String(localized: "正在整理回复…") : draft.output.isEmpty ? " " : String(localized: "正在输出…"))
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityHidden(draft.output.isEmpty)
                }
            }
            .font(.system(size: store.chatAppearance.resolvedFontSize * textScale))
            .foregroundStyle(store.chatAppearance.bodyColor?.color ?? Color.primary)
            .lineSpacing(store.chatAppearance.resolvedLineSpacing)
            .padding(14)
            .background(store.chatAppearance.assistantBubbleColor?.color ?? AppTheme.assistantBubble(dark: colorScheme == .dark), in: RoundedRectangle(cornerRadius: 17))
            .overlay {
                RoundedRectangle(cornerRadius: 17)
                    .strokeBorder(Color.primary.opacity(colorContrast == .increased ? 0.5 : 0.16),
                                  lineWidth: colorContrast == .increased ? 1.5 : 0.75)
            }
            Spacer(minLength: 20)
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onChange(of: isFinalizing, initial: true) {
            reportRevealFinishedIfReady()
        }
        .onChange(of: isReasoningExpanded) { reportRevealFinishedIfReady() }
        .onChange(of: draft) { reportRevealFinishedIfReady() }
    }

    private func reportRevealFinishedIfReady() {
        guard isFinalizing else { return }
        let output = draft.output.isEmpty ? nil : StreamingRevealCheckpoint(bufferID: draft.output.id, revision: draft.output.revision)
        let thought = hasReasoning && isReasoningExpanded
            ? StreamingRevealCheckpoint(bufferID: draft.thought.id, revision: draft.thought.revision) : nil
        completion.reportIfReady(output: output, thought: thought, callback: onRevealFinished)
    }
}

@MainActor private final class StreamingMessageRevealCompletion {
    var output: StreamingRevealCheckpoint?
    var thought: StreamingRevealCheckpoint?
    private var lastFinished: [StreamingRevealCheckpoint?]?

    func reportIfReady(output expectedOutput: StreamingRevealCheckpoint?, thought expectedThought: StreamingRevealCheckpoint?,
                       callback: (() -> Void)?) {
        guard expectedOutput == nil || output == expectedOutput,
              expectedThought == nil || thought == expectedThought else { return }
        let checkpoints = [expectedOutput, expectedThought]
        guard lastFinished != checkpoints, let callback else { return }
        lastFinished = checkpoints
        callback()
    }
}

/// A streaming surface has one layout owner: SwiftUI Text. Its observable
/// presentation receives real batches directly, without a second height cache
/// or a UIViewRepresentable proposing a stale one-line intrinsic size.
enum StreamingTextChannel: Equatable {
    case output, thought

    func buffer(in draft: GenerationDraft) -> GenerationTextBuffer {
        switch self {
        case .output: draft.output
        case .thought: draft.thought
        }
    }
}

struct IncrementalStreamingText: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    @Environment(\.chatPresentationActive) private var presentationActive
    let buffer: GenerationTextBuffer
    let font: UIFont
    let color: UIColor
    var quoteColor: UIColor? = nil
    var lineSpacing: CGFloat = 0
    var streamSession: GenerationStreamSession? = nil
    var streamChannel: StreamingTextChannel = .output
    var revealsIncrementally = false
    var outputSpeed: StreamingOutputSpeed = .followResponse
    var onRevealFinished: (() -> Void)? = nil
    @State private var presentation = StreamingTextPresentation()
    @State private var isVisible = false

    private var input: StreamingTextPresentation.Input {
        let traits = UITraitCollection {
            $0.userInterfaceStyle = colorScheme == .dark ? .dark : .light
            $0.accessibilityContrast = colorContrast == .increased ? .high : .normal
        }
        return .init(buffer: buffer, sessionID: streamSession?.id, channel: streamChannel,
                     quoteColor: quoteColor?.resolvedColor(with: traits),
                     animated: revealsIncrementally && outputSpeed.animatesReceivedText, speed: outputSpeed)
    }

    private var readyToFinish: Bool {
        onRevealFinished != nil && presentation.finishedCheckpoint == .init(bufferID: buffer.id, revision: buffer.revision)
    }

    var body: some View {
        Text(presentation.text)
            .font(Font(font))
            .foregroundStyle(Color(uiColor: color))
            .lineSpacing(lineSpacing)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            // Selection remains available, while the transcript owns every
            // vertical drag through the live text and expanded reasoning.
            .scrollDisabled(true)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .onAppear { isVisible = true; configurePresentation() }
            .onChange(of: input) { configurePresentation() }
            .onChange(of: presentationActive) { configurePresentation() }
            .onChange(of: readyToFinish, initial: true) {
                if readyToFinish { onRevealFinished?() }
            }
            .onDisappear { isVisible = false; presentation.disconnect() }
    }

    private func configurePresentation() {
        guard isVisible, presentationActive else { presentation.disconnect(); return }
        presentation.configure(input, session: streamSession)
    }
}

fileprivate struct StreamingRevealCheckpoint: Equatable {
    let bufferID: UUID
    let revision: UInt64
}

/// Only the displayed attributed text is observed. Buffer bookkeeping and the
/// optional typing clock never enter SwiftUI's sizing or observation graph.
@MainActor @Observable private final class StreamingTextPresentation {
    struct Input: Equatable {
        let buffer: GenerationTextBuffer
        let sessionID: UUID?
        let channel: StreamingTextChannel
        let quoteColor: UIColor?
        let animated: Bool
        let speed: StreamingOutputSpeed
    }

    private(set) var text = AttributedString()
    private(set) var finishedCheckpoint: StreamingRevealCheckpoint?
    @ObservationIgnored private weak var session: GenerationStreamSession?
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var input: Input?
    @ObservationIgnored private var bufferID: UUID?
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var replacementRevision: UInt64 = 0
    @ObservationIgnored private var lastBuffer: GenerationTextBuffer?
    @ObservationIgnored private var lastLayout: ContinuousClock.Instant?
    @ObservationIgnored private var layoutTask: Task<Void, Never>?
    @ObservationIgnored private var quoteColor: UIColor?
    @ObservationIgnored private var quoteState = ChatQuoteStreamState()
    @ObservationIgnored private var pendingFragments: [String] = []
    @ObservationIgnored private var pendingFragmentIndex = 0
    @ObservationIgnored private var pendingCharacterIndex: String.Index?
    @ObservationIgnored private var pendingGraphemeCount = 0
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var previousFrameTime: CFTimeInterval?
    @ObservationIgnored private var revealCredit = 0.0

    func configure(_ input: Input, session next: GenerationStreamSession?) {
        self.input = input
        if session !== next || token == nil {
            disconnect()
            session = next
            if let next {
                apply(input.channel.buffer(in: next.draft), animated: false)
                let id = next.id
                token = next.observe { [weak self] draft in
                    guard let self, self.session?.id == id else { return }
                    self.receive(draft, coalescing: true)
                }
            }
        }
        if let draft = next?.draft {
            receive(draft)
            // A mounted row deliberately keeps an older structural snapshot.
            // Session replay wins over that snapshot, while a newer final
            // snapshot for the same buffer can still advance the presentation.
            let received = input.channel.buffer(in: draft)
            if input.buffer.id == received.id, input.buffer.revision > received.revision {
                apply(input.buffer, animated: input.animated && draft.phase != .finalizing)
            }
        } else { apply(input.buffer, animated: input.animated) }
    }

    func disconnect() {
        if let session, let token { session.removeObserver(token) }
        session = nil
        token = nil
        layoutTask?.cancel()
        layoutTask = nil
        lastLayout = nil
        stopRevealing()
    }

    private func receive(_ draft: GenerationDraft, coalescing: Bool = false) {
        guard let input else { return }
        let buffer = input.channel.buffer(in: draft)
        let animated = input.animated && draft.phase != .finalizing
        guard lastBuffer != buffer || quoteColor != input.quoteColor || (!animated && pendingGraphemeCount > 0) else { return }
        // Only coalesce visible text layout. The session and handoff cache
        // continue to receive every accepted snapshot immediately.
        if coalescing, !animated, draft.phase == .streaming, let lastLayout,
           lastBuffer?.isEmpty == false, buffer.id == bufferID, buffer.replacementRevision == replacementRevision {
            if layoutTask != nil { return }
            let deadline = lastLayout.advanced(by: .milliseconds(16))
            if ContinuousClock.now < deadline {
                layoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    self.layoutTask = nil
                    if let latest = self.session?.draft { self.receive(latest) }
                }
                return
            }
        }
        layoutTask?.cancel()
        layoutTask = nil
        apply(buffer, animated: animated)
    }

    private func apply(_ buffer: GenerationTextBuffer, animated: Bool) {
        guard let input, bufferID != buffer.id ||
                (buffer.revision >= revision && buffer.replacementRevision >= replacementRevision) else { return }
        let newDocument = bufferID != buffer.id
        let changed = newDocument || buffer.revision != revision
        let styleChanged = quoteColor != input.quoteColor
        quoteColor = input.quoteColor
        if newDocument || replacementRevision != buffer.replacementRevision {
            resetDocument()
            let full = buffer.fullText
            // Re-entry restores the received prefix at once, even in a typing
            // mode. Never replay an entire old response from its first letter.
            let start = animated && newDocument
                ? full.index(full.endIndex, offsetBy: -96, limitedBy: full.startIndex) ?? full.startIndex
                : full.endIndex
            appendVisible(String(full[..<start]))
            accept(String(full[start...]), animated: animated)
        } else {
            if styleChanged {
                let visible = String(text.characters)
                quoteState.reset()
                text = AttributedString()
                appendVisible(visible)
            }
            if changed {
                if let lastBuffer, let fragment = buffer.appendedText(since: lastBuffer) {
                    accept(fragment, animated: animated)
                } else {
                    resetDocument()
                    appendVisible(buffer.fullText)
                }
            }
        }
        bufferID = buffer.id
        revision = buffer.revision
        replacementRevision = buffer.replacementRevision
        lastBuffer = buffer
        if changed { lastLayout = .now }
        if !animated {
            appendVisible(dequeueCharacters(Int.max))
            stopRevealing()
        } else if pendingGraphemeCount > 0 { startRevealing() }
        updateCompletion()
    }

    private func resetDocument() {
        stopRevealing()
        pendingFragments.removeAll(keepingCapacity: true)
        pendingFragmentIndex = 0
        pendingCharacterIndex = nil
        pendingGraphemeCount = 0
        quoteState.reset()
        text = AttributedString()
        finishedCheckpoint = nil
    }

    private func appendVisible(_ fragment: String) {
        guard !fragment.isEmpty else { return }
        guard let quoteColor else {
            text.append(AttributedString(fragment))
            return
        }
        let styled = ChatTextStyler.attributedFragment(fragment, state: &quoteState,
                                                       quoteColor: quoteColor, baseAttributes: [:])
        var appended = AttributedString()
        styled.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: styled.length)) { color, range, _ in
            var span = AttributedString((fragment as NSString).substring(with: range))
            if let color = color as? UIColor { span.foregroundColor = Color(uiColor: color) }
            appended.append(span)
        }
        text.append(appended)
    }

    private func enqueue(_ fragment: String) {
        guard !fragment.isEmpty else { return }
        pendingFragments.append(fragment)
        pendingGraphemeCount += fragment.count
    }

    private func accept(_ fragment: String, animated: Bool) {
        // Server-paced output has no character queue. Avoid counting and
        // slicing every Unicode grapheme only to drain it in the same batch.
        if animated { enqueue(fragment) }
        else {
            // Switching out of a typing mode must preserve the queued prefix.
            appendVisible(dequeueCharacters(Int.max) + fragment)
        }
    }

    private func dequeueCharacters(_ count: Int) -> String {
        var remaining = count
        var result = ""
        while remaining > 0, pendingFragmentIndex < pendingFragments.count {
            let fragment = pendingFragments[pendingFragmentIndex]
            let start = pendingCharacterIndex ?? fragment.startIndex
            let end = fragment.index(start, offsetBy: remaining, limitedBy: fragment.endIndex) ?? fragment.endIndex
            let part = fragment[start..<end]
            result.append(contentsOf: part)
            let count = part.count
            remaining -= count
            pendingGraphemeCount -= count
            if end == fragment.endIndex {
                pendingFragmentIndex += 1
                pendingCharacterIndex = nil
            } else { pendingCharacterIndex = end }
        }
        if pendingFragmentIndex == pendingFragments.count {
            pendingFragments.removeAll(keepingCapacity: true)
            pendingFragmentIndex = 0
            pendingCharacterIndex = nil
        } else if pendingFragmentIndex >= 64, pendingFragmentIndex * 2 >= pendingFragments.count {
            pendingFragments.removeFirst(pendingFragmentIndex)
            pendingFragmentIndex = 0
        }
        return result
    }

    private func startRevealing() {
        guard displayLink == nil else { return }
        let target = StreamingRevealTarget(presentation: self)
        let link = CADisplayLink(target: target, selector: #selector(StreamingRevealTarget.advance(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        previousFrameTime = nil
        revealCredit = 0
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopRevealing() {
        displayLink?.invalidate()
        displayLink = nil
        previousFrameTime = nil
        revealCredit = 0
    }

    fileprivate func revealNextCharacters(at frameTime: CFTimeInterval, interval: CFTimeInterval) {
        guard let input, pendingGraphemeCount > 0 else {
            stopRevealing()
            updateCompletion()
            return
        }
        let elapsed = min(0.08, max(0, previousFrameTime.map { frameTime - $0 } ?? interval))
        previousFrameTime = frameTime
        revealCredit += elapsed * input.speed.charactersPerSecond(pendingCount: pendingGraphemeCount)
        let budget = min(pendingGraphemeCount, max(Int(revealCredit), pendingGraphemeCount - 512))
        guard budget > 0 else { return }
        revealCredit = max(0, revealCredit - Double(budget))
        appendVisible(dequeueCharacters(budget))
        if pendingGraphemeCount == 0 { stopRevealing() }
        updateCompletion()
    }

    private func updateCompletion() {
        let checkpoint = pendingGraphemeCount == 0
            ? bufferID.map { StreamingRevealCheckpoint(bufferID: $0, revision: revision) } : nil
        if finishedCheckpoint != checkpoint { finishedCheckpoint = checkpoint }
    }
}

private final class StreamingRevealTarget: NSObject {
    private weak var presentation: StreamingTextPresentation?

    init(presentation: StreamingTextPresentation) { self.presentation = presentation }

    @objc func advance(_ link: CADisplayLink) {
        presentation?.revealNextCharacters(at: link.timestamp, interval: link.duration)
    }
}

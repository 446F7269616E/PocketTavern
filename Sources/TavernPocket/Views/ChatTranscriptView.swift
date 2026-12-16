import SwiftUI
import UIKit
import Observation

private struct ChatPresentationActiveKey: EnvironmentKey {
    nonisolated static let defaultValue = true
}

extension EnvironmentValues {
    nonisolated var chatPresentationActive: Bool {
        get { self[ChatPresentationActiveKey.self] }
        set { self[ChatPresentationActiveKey.self] = newValue }
    }
}

/// Message presentation stays in SwiftUI. The native list is the sole owner of
/// scrolling, cell reuse and reading-position preservation.
struct ChatTranscriptView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatBranchNavigation) private var branchNavigation
    @Environment(\.displayScale) private var displayScale
    @Environment(\.chatPresentationActive) private var presentationActive
    let conversation: Conversation
    let character: ImportedCharacter?
    let operation: ActiveChatGeneration?
    let navigationRequest: ChatTranscriptNavigationRequest?
    let automaticExpandedMessageCount: Int
    @StateObject private var lifetime: ChatTranscriptLifetime
    @State private var requestedHistoryStart: HistoryStart?
    @State private var historyLoadRequest = 0
    @State private var historyLoaderID = UUID()
    @State private var automaticLatestRequest = 0
    @State private var interactionLatestRequest = 0
    @State private var presentationState = ChatTranscriptPresentationState()
    @State private var isVisible = false
    @State private var previewedConversationID: UUID?
    private var expansionSession: ChatMessageExpansionSession { lifetime.expansionSession }
    private var layoutContext: ChatTranscriptLayoutContext { lifetime.layoutContext }
    private var entryState: ChatTranscriptEntryState { lifetime.entryState }
    private var expansionWindow: ChatMessageExpansionWindow {
        lifetime.expansionWindow(conversation: conversation, operation: operation, expandedCount: automaticExpandedMessageCount)
    }

    private struct HistoryStart {
        let messageID: UUID
        let index: Int
    }

    init(conversation: Conversation, character: ImportedCharacter?, operation: ActiveChatGeneration?,
         navigationRequest: ChatTranscriptNavigationRequest?,
         automaticExpandedMessageCount: Int = ChatMessageExpansionPolicy.defaultCount) {
        self.conversation = conversation
        self.character = character
        self.operation = operation
        self.navigationRequest = navigationRequest?.conversationID == conversation.id ? navigationRequest : nil
        let expandedCount = ChatMessageExpansionPolicy.normalizedCount(automaticExpandedMessageCount)
        self.automaticExpandedMessageCount = expandedCount
        // StateObject's autoclosure creates the page lifetime once. A parent
        // refresh must not eagerly classify history or construct/discard another
        // expansion session, document cache, and entry-preparation graph.
        _lifetime = StateObject(wrappedValue: ChatTranscriptLifetime(conversation: conversation,
                                                                    operation: operation, expandedCount: expandedCount))
    }

    private var selection: ChatTranscriptSelection {
        ChatTranscriptSelection(
            rowID: operation.map { $0.replacingMessageID ?? $0.id } ?? conversation.messages.last?.id,
            userID: conversation.messages.last(where: { $0.role == .user })?.id,
            variantID: conversation.messages.last?.activeVariantID,
            greetingID: conversation.selectedGreetingID,
            generationID: operation?.id
        )
    }

    var body: some View {
        // Read display eligibility in this view's observation scope, before
        // GeometryReader's deferred content. A manual expansion must submit a
        // new row snapshot even when geometry and archive data are unchanged.
        let window = expansionWindow
        let isActive = presentationActive && isVisible && lifetime.isActive(conversationID: conversation.id)
        let displayedMessageIDs = isActive ? expansionSession.displayedMessageIDs(in: window) : []
        let messagesToPrepare = lifetime.entryMessages(in: conversation, displaying: displayedMessageIDs)
        let isReady = isActive && entryState.isReady && !layoutContext.messageDocuments.isRestoringSessionCache
        let canPrepare = isActive && layoutContext.containerWidth > 0 && !layoutContext.messageDocuments.isRestoringSessionCache
        let rows = isReady ? transcriptRows(displaying: displayedMessageIDs) : []
        let preparingRows = preparationRows(displaying: displayedMessageIDs, includingReady: !isReady)
        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if canPrepare, !preparingRows.isEmpty {
                    ZStack(alignment: .topLeading) {
                        ForEach(preparingRows) { row in
                            cellContent(row, isPreparation: true)
                                .padding(.horizontal, 16).padding(.vertical, 8.5)
                                .frame(width: geometry.size.width)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .environment(\.chatTranscriptLayoutContext, layoutContext)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                if isReady {
                    transcript(rows: rows, window: window)
                        .background {
                            ChatBackgroundView().background(Color(uiColor: .systemGroupedBackground))
                        }
                }
                // Slow-load/generation bypass reveals the list without revoking
                // the unfinished automatic replies' attached preparation hosts.
                if !isActive || !entryState.hasPositionedContent {
                    ChatTranscriptLoadingView(entryState: entryState,
                                              isRestoringSessionCache: layoutContext.messageDocuments.isRestoringSessionCache)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .onChange(of: geometry.size, initial: true) { _, size in
                layoutContext.updateViewport(size, displayScale: displayScale)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isVisible = true
            if presentationActive { activateTranscript() }
        }
        .onDisappear {
            isVisible = false
            previewedConversationID = nil
            lifetime.deactivate()
            presentationState.reasoningExpansions.removeAll()
        }
        .onChange(of: presentationActive) { _, active in
            if active, isVisible { activateTranscript() }
            else { lifetime.deactivate() }
        }
        .onChange(of: store.conversationSessionCache.isAvailableForCaching) { _, available in
            if available, isVisible, presentationActive {
                activateTranscript()
                commitPreparedTranscript()
            } else if !available {
                lifetime.deactivate()
            }
        }
        .onChange(of: layoutContext.hasCurrentSessionCacheLease) { _, isCurrent in
            guard !isCurrent, isVisible, presentationActive, lifetime.isActive(conversationID: conversation.id) else { return }
            // Foreground resource refresh can invalidate the live lease after
            // the page has already returned from an inactive scene.
            lifetime.deactivate()
            activateTranscript()
        }
        .onChange(of: conversation.id) {
            guard isVisible, presentationActive else { return }
            activateTranscript()
        }
        .onChange(of: entryState.hasPreparedContent) { _, prepared in
            if prepared { commitPreparedTranscript() }
        }
        .onChange(of: layoutContext.messageDocuments.isRestoringSessionCache) { _, restoring in
            if !restoring { commitPreparedTranscript() }
        }
        .onChange(of: store.runtimeConfiguration.transcriptMessageLimit) { requestedHistoryStart = nil }
        .onChange(of: messagesToPrepare) {
            // Do not replay the hidden body's captured empty set after
            // onAppear has activated this transcript and begun preparation.
            guard isVisible, lifetime.isActive(conversationID: conversation.id),
                  let current = store.state.conversations.first(where: { $0.id == conversation.id }) else { return }
            reconcileEntryRequirements(in: current)
        }
        .onChange(of: window) { _, window in
            guard isVisible, lifetime.isActive(conversationID: conversation.id) else { return }
            expansionSession.synchronize(conversationID: conversation.id, window: window)
        }
        .onChange(of: selection) { previous, current in
            guard isVisible, lifetime.isActive(conversationID: conversation.id) else { return }
            let newUser = previous.userID != current.userID && current.userID != nil
                && (previous.userID == nil || conversation.messages.contains(where: { $0.id == previous.userID }))
            let startedGeneration = current.generationID != nil && previous.generationID != current.generationID
            let switchedVersion = previous.generationID == nil && current.generationID == nil
                && ((previous.rowID == current.rowID && previous.variantID != current.variantID)
                    || (conversation.isAtOpening && previous.greetingID != current.greetingID))
            if startedGeneration && !entryState.isReady { entryState.finish() }
            // The list receives the user UUID with the same row snapshot and
            // chooses the send anchor before applying it. Scheduling a second
            // state change here first let that snapshot follow the old bottom.
            if newUser { return }
            if switchedVersion || (startedGeneration && operation?.replacingMessageID != nil) {
                interactionLatestRequest &+= 1
            } else if startedGeneration {
                automaticLatestRequest &+= 1
            }
        }
    }

    private func activateTranscript() {
        guard store.conversationSessionCache.isAvailableForCaching,
              let current = store.state.conversations.first(where: { $0.id == conversation.id }) else { return }
        if previewedConversationID != current.id, current.id == store.state.selectedConversationID {
            previewedConversationID = current.id
            store.refreshConversationPreviewOnEntry(id: current.id)
        }
        lifetime.activate(conversation: current, operation: store.generation(for: current.id),
                          expandedCount: store.runtimeConfiguration.automaticExpandedMessageCount, store: store)
    }

    private func transcript(rows: [ChatTranscriptItem], window: ChatMessageExpansionWindow) -> some View {
        let visibilityID = lifetime.visibilityID
        return ChatTranscriptList(conversationID: conversation.id, rows: rows,
                           expansionSession: expansionSession, expansionWindow: window, layoutContext: layoutContext,
                           initialSubmittedUserID: entryState.bypassedForGeneration ? selection.userID : nil,
                           automaticLatestRequest: automaticLatestRequest,
                           submittedUserID: selection.userID,
                           archivedUserIDs: lifetime.userMessageIDs,
                           interactionLatestRequest: interactionLatestRequest,
                           navigationRequest: navigationRequest, historyLoaderID: historyLoaderID,
                           historyLoadRequest: historyLoadRequest,
                           onInitialPosition: {
            guard isVisible, lifetime.visibilityID == visibilityID,
                  lifetime.isActive(conversationID: conversation.id) else { return }
            entryState.markPositioned()
            commitPreparedTranscript()
            markVisibleRepliesRead()
        }, onPresentationConfirmed: {
            guard isVisible, lifetime.visibilityID == visibilityID,
                  lifetime.isActive(conversationID: conversation.id) else { return }
            commitPreparedTranscript()
        }, onVisibleRowsChange: { visibleRows in
            guard isVisible, lifetime.visibilityID == visibilityID, lifetime.isActive(conversationID: conversation.id) else { return }
            lifetime.setVisibleMessages(visibleRows.compactMap { $0.generationID == nil ? $0.message : nil })
            markVisibleRepliesRead()
        }) { row in
            cellContent(row)
        }
        .id(visibilityID)
    }

    private func cellContent(_ row: ChatTranscriptItem, isPreparation: Bool = false) -> some View {
        let visibilityID = lifetime.visibilityID
        return ChatTranscriptCellContent(conversationID: conversation.id, characterID: character?.id,
                                      row: row, presentationState: presentationState, expansionSession: expansionSession,
                                      onContentReady: {
                                          guard isVisible, lifetime.visibilityID == visibilityID,
                                                lifetime.isActive(conversationID: conversation.id), let message = row.message,
                                                let current = store.state.conversations.first(where: { $0.id == conversation.id }),
                                                current.messages.contains(where: {
                                                    $0.id == message.id && $0.activeVariantID == message.activeVariantID && $0.content == message.content
                                                }) == true else { return }
                                          // A native row may deliver its only ready receipt before
                                          // the parent's archive-change observer updates this gate.
                                          reconcileEntryRequirements(in: current)
                                          entryState.markReady(ChatTranscriptEntryMessage(message))
                                          commitPreparedTranscript()
                                      }, onContentDisplayed: {
                                          guard isVisible, lifetime.visibilityID == visibilityID,
                                                lifetime.isActive(conversationID: conversation.id), let message = row.message else { return }
                                          lifetime.recordDisplayedMessage(message)
                                          if !isPreparation { markVisibleRepliesRead() }
                                      }, loadEarlier: loadEarlierMessages)
                .environment(store)
                .environment(\.chatBranchNavigation, branchNavigation)
                .environment(\.chatPresentationActive, presentationActive && isVisible && lifetime.isActive(conversationID: conversation.id))
                .environment(\.chatMessagePreparation, isPreparation)
                .tint(store.theme.accent)
    }

    private func markVisibleRepliesRead() {
        guard isVisible, entryState.isReady, entryState.hasPositionedContent,
              lifetime.isActive(conversationID: conversation.id),
              let current = store.state.conversations.first(where: { $0.id == conversation.id }) else { return }
        let replies = lifetime.visibleDisplayedReplyIDs(in: current)
        if !replies.isEmpty { store.markAssistantRepliesRead(conversationID: conversation.id, replyIDs: replies) }
    }

    private func commitPreparedTranscript() {
        guard isVisible, presentationActive, store.state.selectedConversationID == conversation.id,
              lifetime.isActive(conversationID: conversation.id),
              layoutContext.messageDocuments.needsSessionPreparationCommit,
              let current = store.state.conversations.first(where: { $0.id == conversation.id }) else { return }
        reconcileEntryRequirements(in: current)
        guard entryState.hasPreparedContent, entryState.hasPositionedContent,
              layoutContext.canCommitPresentation,
              layoutContext.messageDocuments.hasReadyEntryHTML(
                for: entryState.preparingMessages.map(\.message), conversation: current, store: store) else { return }
        layoutContext.messageDocuments.markSessionPrepared()
    }

    private func reconcileEntryRequirements(in current: Conversation) {
        let window = lifetime.expansionWindow(conversation: current, operation: store.generation(for: current.id),
                                              expandedCount: store.runtimeConfiguration.automaticExpandedMessageCount)
        entryState.reconcile(lifetime.entryMessages(in: current,
            displaying: expansionSession.displayedMessageIDs(in: window)))
    }

    private func preparationRows(displaying messageIDs: Set<UUID>, includingReady: Bool) -> [ChatTranscriptItem] {
        // Render the exact snapshots whose receipts EntryState is awaiting.
        // Reading newer archive content here could emit its only native-ready
        // receipt before the parent reconciles the corresponding identity.
        let messages = includingReady ? entryState.preparingMessages : entryState.unpreparedMessages
        return messages.compactMap { pending in
            guard messageIDs.contains(pending.id), let index = lifetime.index(for: pending.id) else { return nil }
            return ChatTranscriptItem(id: pending.id, message: pending.message, generationID: nil,
                                      index: index, isLast: index == conversation.messages.count - 1)
        }
    }

    private func renderWindow(in conversation: Conversation, limit: Int) -> ChatTranscriptRenderWindow {
        func index(for id: UUID) -> Int? {
            if let index = lifetime.index(for: id), conversation.messages.indices.contains(index),
               conversation.messages[index].id == id { return index }
            return conversation.messages.firstIndex { $0.id == id }
        }
        // Explicit tools can target any archived message, even outside the
        // current presentation window. Keep any earlier history loaded by hand.
        let historyIndex = requestedHistoryStart.map { index(for: $0.messageID) ?? $0.index }
        var startIndex = historyIndex
        if case .message(let id) = navigationRequest?.destination, let targetIndex = index(for: id) {
            startIndex = min(historyIndex ?? targetIndex, targetIndex)
        }
        return ChatTranscriptRenderWindow(totalCount: conversation.messages.count, limit: limit,
                                          requestedCount: 0, including: startIndex)
    }

    private func loadEarlierMessages(capturePosition: () -> Void) {
        guard isVisible, lifetime.isActive(conversationID: conversation.id),
              let current = store.state.conversations.first(where: { $0.id == conversation.id }) else { return }
        let limit = store.runtimeConfiguration.transcriptMessageLimit
        let window = renderWindow(in: current, limit: limit)
        guard window.hiddenCount > 0 else { return }
        let count = ChatTranscriptRenderWindow.expandedCount(current: window.visibleRange.count, limit: limit,
                                                             total: current.messages.count)
        let index = current.messages.count - count
        capturePosition()
        requestedHistoryStart = HistoryStart(messageID: current.messages[index].id, index: index)
        historyLoadRequest &+= 1
    }

    private func transcriptRows(displaying fullMessageIDs: Set<UUID>) -> [ChatTranscriptItem] {
        let window = renderWindow(in: conversation, limit: store.runtimeConfiguration.transcriptMessageLimit)
        var rows = window.visibleRange.map { index in
            let message = conversation.messages[index]
            let isExpanded = message.role != .assistant || fullMessageIDs.contains(message.id)
            return ChatTranscriptItem(id: message.id, message: isExpanded ? message : nil,
                               generationID: operation?.replacingMessageID == message.id ? operation?.id : nil,
                               index: index, isLast: false,
                               isExpanded: isExpanded,
                               collapsedMessage: isExpanded ? nil : ChatTranscriptCollapsedMessage(message))
        }
        if window.hiddenCount > 0 {
            rows.insert(ChatTranscriptItem(id: historyLoaderID, message: nil, generationID: nil,
                                           index: -1, isLast: false, hiddenCount: window.hiddenCount), at: 0)
        }
        if let operation, operation.replacingMessageID == nil {
            rows.append(ChatTranscriptItem(id: operation.id, message: nil, generationID: operation.id,
                                           index: conversation.messages.count, isLast: false))
        }
        if rows.isEmpty {
            rows.append(ChatTranscriptItem(id: conversation.id, message: nil, generationID: nil,
                                           index: 0, isLast: true))
        } else { rows[rows.count - 1].isLast = true }
        return rows
    }
}

/// Own the page models and publish only explicit visibility transitions. Derived
/// inputs retain COW message storage and validate complete values, so variable,
/// source, and version edits are never hidden by a count/date-only shortcut.
@MainActor private final class ChatTranscriptLifetime: ObservableObject {
    let expansionSession: ChatMessageExpansionSession
    let layoutContext: ChatTranscriptLayoutContext
    let entryState: ChatTranscriptEntryState

    private struct Inputs: Equatable {
        let conversationID: UUID
        let messages: [ChatMessage]
        let generationID: UUID?
        let replacingMessageID: UUID?
        let expandedCount: Int
    }

    private struct Projection {
        let window: ChatMessageExpansionWindow
        let indices: [UUID: Int]
        let userMessageIDs: Set<UUID>
        let assistantMessageIDs: [UUID]
        let nonAssistantMessageIDs: [UUID]

        func entryMessages(in conversation: Conversation, displaying messageIDs: Set<UUID>? = nil) -> [ChatTranscriptEntryMessage] {
            // Only the configured latest model replies are preloaded. User and
            // system rows render normally when the native list displays them.
            window.automaticOrderedMessageIDs.compactMap { id in
                guard messageIDs?.contains(id) != false, id != window.generationMessageID,
                      let index = indices[id], conversation.messages.indices.contains(index),
                      conversation.messages[index].id == id else { return nil }
                return ChatTranscriptEntryMessage(conversation.messages[index])
            }
        }
    }

    private var inputs: Inputs
    private var projection: Projection
    private var active = false
    @Published private(set) var visibilityID = UUID()
    private var visibleMessages: [UUID: ChatTranscriptEntryMessage] = [:]
    private var displayedMessages: [UUID: ChatTranscriptEntryMessage] = [:]
    var userMessageIDs: Set<UUID> { projection.userMessageIDs }

    init(conversation: Conversation, operation: ActiveChatGeneration?, expandedCount: Int) {
        let inputs = Inputs(conversationID: conversation.id, messages: conversation.messages,
                            generationID: operation?.id, replacingMessageID: operation?.replacingMessageID,
                            expandedCount: expandedCount)
        let projection = Self.project(inputs)
        self.inputs = inputs
        self.projection = projection
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: conversation.id, window: projection.window)
        session.end()
        expansionSession = session
        let layout = ChatTranscriptLayoutContext()
        layout.messageDocuments.bind(session)
        layoutContext = layout
        let entry = ChatTranscriptEntryState(messages: projection.entryMessages(in: conversation))
        entry.end()
        entryState = entry
        layout.messageDocuments.onSlowDocument = { [weak entry] in entry?.showPendingContent() }
    }

    func isActive(conversationID: UUID) -> Bool { active && inputs.conversationID == conversationID }

    func activate(conversation: Conversation, operation: ActiveChatGeneration?, expandedCount: Int, store: AppStore) {
        if active, inputs.conversationID != conversation.id { deactivate() }
        let window = expansionWindow(conversation: conversation, operation: operation, expandedCount: expandedCount, activating: true)
        guard !active else { return }
        active = true
        visibilityID = UUID()
        visibleMessages.removeAll()
        displayedMessages.removeAll()
        expansionSession.activate(conversationID: conversation.id, window: window)
        layoutContext.messageDocuments.bind(expansionSession)
        layoutContext.prepareSessionCache(conversationID: conversation.id, store: store)
        entryState.begin(messages: entryMessages(in: conversation, displaying: expansionSession.displayedMessageIDs(in: window)))
        if operation != nil { entryState.finish() }
    }

    func deactivate() {
        guard active else { return }
        active = false
        visibilityID = UUID()
        layoutContext.retainSessionArtifacts()
        layoutContext.parkSessionDocuments()
        entryState.end()
        expansionSession.end()
        layoutContext.invalidate()
        layoutContext.detachScrollOwner()
    }

    func expansionWindow(conversation: Conversation, operation: ActiveChatGeneration?, expandedCount: Int,
                         activating: Bool = false) -> ChatMessageExpansionWindow {
        guard active || activating else { return projection.window }
        let next = Inputs(conversationID: conversation.id, messages: conversation.messages,
                          generationID: operation?.id, replacingMessageID: operation?.replacingMessageID,
                          expandedCount: expandedCount)
        if inputs.conversationID != next.conversationID, !activating { return Self.project(next).window }
        if inputs != next {
            let sameStructure = inputs.conversationID == next.conversationID
                && inputs.messages.count == next.messages.count
                && zip(inputs.messages, next.messages).allSatisfy { previous, current in
                    previous.id == current.id && previous.role == current.role
                }
            let controlsChanged = inputs.generationID != next.generationID
                || inputs.replacingMessageID != next.replacingMessageID || inputs.expandedCount != next.expandedCount
            inputs = next
            if !sameStructure {
                projection = Self.project(next)
            } else if controlsChanged {
                // Variable/body/version writes do not rebuild the UUID/role
                // projection. Only actual membership or window controls do.
                projection = Projection(window: ChatMessageExpansionWindow(
                    assistantMessageIDs: projection.assistantMessageIDs,
                    nonAssistantMessageIDs: projection.nonAssistantMessageIDs,
                    generationID: next.generationID, replacingMessageID: next.replacingMessageID,
                    automaticExpandedMessageCount: next.expandedCount),
                    indices: projection.indices, userMessageIDs: projection.userMessageIDs,
                    assistantMessageIDs: projection.assistantMessageIDs,
                    nonAssistantMessageIDs: projection.nonAssistantMessageIDs)
            }
        }
        return projection.window
    }

    func index(for messageID: UUID) -> Int? { projection.indices[messageID] }

    func entryMessages(in conversation: Conversation, displaying messageIDs: Set<UUID>) -> [ChatTranscriptEntryMessage] {
        guard inputs.conversationID == conversation.id else { return [] }
        return projection.entryMessages(in: conversation, displaying: messageIDs)
    }

    func setVisibleMessages(_ messages: [ChatMessage]) {
        visibleMessages = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, ChatTranscriptEntryMessage($0)) })
    }

    func recordDisplayedMessage(_ message: ChatMessage) {
        displayedMessages[message.id] = ChatTranscriptEntryMessage(message)
    }

    func visibleDisplayedReplyIDs(in conversation: Conversation) -> Set<UUID> {
        guard isActive(conversationID: conversation.id) else { return [] }
        return Set(visibleMessages.compactMap { id, receipt in
            guard receipt.message.role == .assistant, displayedMessages[id] == receipt,
                  let index = projection.indices[id], conversation.messages.indices.contains(index) else { return nil }
            let message = conversation.messages[index]
            guard message.id == id, ChatTranscriptEntryMessage(message) == receipt else { return nil }
            return message.activeVariantID
        })
    }

    private static func project(_ input: Inputs) -> Projection {
        var assistantIDs: [UUID] = []
        var nonAssistantIDs: [UUID] = []
        var indices: [UUID: Int] = [:]
        var userMessageIDs: Set<UUID> = []
        assistantIDs.reserveCapacity(input.messages.count)
        indices.reserveCapacity(input.messages.count)
        for (index, message) in input.messages.enumerated() {
            if message.role == .assistant { assistantIDs.append(message.id) }
            else { nonAssistantIDs.append(message.id) }
            indices[message.id] = index
            if message.role == .user { userMessageIDs.insert(message.id) }
        }
        return Projection(window: ChatMessageExpansionWindow(assistantMessageIDs: assistantIDs, nonAssistantMessageIDs: nonAssistantIDs,
                                                             generationID: input.generationID,
                                                             replacingMessageID: input.replacingMessageID,
                                                             automaticExpandedMessageCount: input.expandedCount),
                          indices: indices, userMessageIDs: userMessageIDs,
                          assistantMessageIDs: assistantIDs, nonAssistantMessageIDs: nonAssistantIDs)
    }
}

/// Entry preparation is a one-way gate, not a recurring loading condition.
@MainActor @Observable final class ChatTranscriptEntryState {
    private var messages: [ChatTranscriptEntryMessage]
    private var readyMessages: [UUID: ChatTranscriptEntryMessage] = [:]
    private var active = true
    private var finished = false
    private(set) var bypassedForGeneration = false
    private(set) var hasPositionedContent = false
    var messageIDs: Set<UUID> { Set(messages.map(\.id)) }
    var preparingMessages: [ChatTranscriptEntryMessage] { messages }
    var unpreparedMessages: [ChatTranscriptEntryMessage] { messages.filter { readyMessages[$0.id] != $0 } }
    var isReady: Bool { !active || finished || messages.allSatisfy { readyMessages[$0.id] == $0 } }
    var hasPreparedContent: Bool { active && messages.allSatisfy { readyMessages[$0.id] == $0 } }
    var requiredMessageCount: Int { messages.count }
    var completedMessageCount: Int { messages.reduce(0) { $0 + (readyMessages[$1.id] == $1 ? 1 : 0) } }

    init(messages: [ChatTranscriptEntryMessage]) {
        self.messages = messages
        finished = messages.isEmpty
    }
    func begin(messages: [ChatTranscriptEntryMessage]) {
        if active { reconcile(messages); return }
        active = true
        finished = messages.isEmpty
        bypassedForGeneration = false
        hasPositionedContent = false
        readyMessages.removeAll()
        self.messages = messages
    }
    func reconcile(_ messages: [ChatTranscriptEntryMessage]) {
        guard active, self.messages != messages else { return }
        self.messages = messages
        readyMessages = readyMessages.filter { messages.contains($0.value) }
        if !finished, isReady { finished = true }
    }
    func markReady(_ message: ChatTranscriptEntryMessage) {
        guard active, messages.contains(message), readyMessages[message.id] != message else { return }
        readyMessages[message.id] = message
        if isReady { finished = true }
    }
    /// Show the list with its still-loading retained documents. This ends only
    /// the entry cover; it never marks a message/HTML handoff as content-ready.
    func showPendingContent() { if active { finished = true } }
    func finish() { finished = true; bypassedForGeneration = true }
    func markPositioned() { if active { hasPositionedContent = true } }
    func end() { active = false }
}

private struct ChatTranscriptLoadingView: View {
    let entryState: ChatTranscriptEntryState
    let isRestoringSessionCache: Bool

    var body: some View {
        let total = entryState.requiredMessageCount + 2
        let completed = entryState.completedMessageCount + (isRestoringSessionCache ? 0 : 1)
            + (entryState.hasPositionedContent ? 1 : 0)
        ProgressView(value: Double(completed), total: Double(total)) {
            Text(String(localized: "正在准备最新回复…"))
        }
        .progressViewStyle(.linear)
        .frame(maxWidth: 260)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

nonisolated struct ChatTranscriptEntryMessage: Equatable {
    let message: ChatMessage
    let id: UUID
    let variantID: UUID
    let content: String
    @MainActor init(_ message: ChatMessage) {
        self.message = message
        id = message.id
        variantID = message.activeVariantID
        content = message.content
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.variantID == rhs.variantID && lhs.content == rhs.content
    }
}

nonisolated private struct ChatTranscriptSelection: Equatable {
    let rowID: UUID?
    let userID: UUID?
    let variantID: UUID?
    let greetingID: String?
    let generationID: UUID?
}

/// Observation crosses the hosting boundary directly; expanding a thought never
/// needs a table snapshot or a reload of unrelated messages.
@MainActor @Observable private final class ChatTranscriptPresentationState {
    var reasoningExpansions: [UUID: Bool] = [:]
}

private struct ChatTranscriptCellContent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.captureChatTranscriptPosition) private var capturePosition
    let conversationID: UUID
    let characterID: UUID?
    let row: ChatTranscriptItem
    let presentationState: ChatTranscriptPresentationState
    let expansionSession: ChatMessageExpansionSession
    let onContentReady: () -> Void
    let onContentDisplayed: () -> Void
    let loadEarlier: (() -> Void) -> Void

    private var character: ImportedCharacter? {
        store.state.characters.first { $0.id == characterID }
    }

    // Appending a reply changes depth, not the identity/content of every older
    // row. Derive it inside visible hosts instead of reconfiguring all history.
    private var depth: Int {
        let count = store.state.conversations.first { $0.id == conversationID }?.messages.count ?? 0
        return max(0, count - 1 - row.index)
    }

    var body: some View {
        let isExpanded = row.message.map { $0.role != .assistant } == true
            || expansionSession.expandedMessageIDs.contains(row.id)
        VStack(spacing: 17) {
            if row.hiddenCount > 0 {
                Button(String(localized: "加载更早消息（\(row.hiddenCount) 条）")) {
                    loadEarlier { capturePosition(.prependHistory) }
                }
                    .font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .accessibilityIdentifier("chat.loadEarlier")
            } else if let message = row.collapsedMessage, row.generationID == nil {
                CollapsedTranscriptMessage(conversationID: conversationID, message: message) {
                    expandMessage()
                }
            } else if (row.message != nil || row.generationID != nil), isExpanded {
                ChatTranscriptRow(conversationID: conversationID, row: row, character: character,
                                  depth: depth,
                                  reasoningExpansions: Binding(get: { presentationState.reasoningExpansions },
                                                               set: { presentationState.reasoningExpansions = $0 }),
                                  onContentReady: onContentReady, onContentDisplayed: onContentDisplayed)
            } else if let message = row.message {
                // Session revocation can precede a diffable cell's reconfigure
                // completion. Its stale full row must stop rendering at once.
                CollapsedTranscriptMessage(conversationID: conversationID, message: ChatTranscriptCollapsedMessage(message)) {
                    expandMessage()
                }
            } else if row.generationID != nil {
                ProgressView().controlSize(.small)
            } else {
                LibraryEmptyStateView(title: String(localized: "从一句话开始"), systemImage: "bubble.left.and.bubble.right",
                                      description: String(localized: "消息只会保存在这个角色的当前会话中。"))
            }
            if row.isLast { ChatResponseControls(conversationID: conversationID) }
        }
        .frame(maxWidth: .infinity)
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { store.chatComposer.setFocused(false) }
        }
    }

    private func expandMessage() {
        capturePosition(.expandMessage)
        expansionSession.expand(row.id)
    }
}

/// Folded rows carry metadata only. Complete content is looked up when an
/// explicit message action runs; no avatar, regex, Markdown or HTML is prepared.
private struct CollapsedTranscriptMessage: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    let conversationID: UUID
    let message: ChatTranscriptCollapsedMessage
    let expand: () -> Void

    var body: some View {
        let accent = store.theme.accent
        let bubble = store.chatAppearance.assistantBubbleColor?.color
            ?? AppTheme.assistantBubble(dark: colorScheme == .dark)
        let surface = bubble.mix(with: accent, by: colorScheme == .dark ? 0.16 : 0.08)
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: message.role == .user ? "person.crop.circle" : message.role == .system ? "gearshape" : "bubble.left")
                .font(.subheadline).foregroundStyle(accent).frame(width: 32, height: 32)
            Button(action: expand) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(message.role == .user ? String(localized: "你") : message.role == .system ? String(localized: "系统") : String(localized: "角色"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        if message.role == .assistant, let model = message.modelName, !model.isEmpty {
                            Text(verbatim: model).font(.caption2).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                        }
                        if message.isPinned { Image(systemName: "star.fill").font(.caption2).foregroundStyle(accent).accessibilityLabel(String(localized: "已收藏")) }
                        Spacer()
                        Text(message.createdAt, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(.secondary)
                    }
                    Label(String(localized: "展开消息"), systemImage: "chevron.down")
                        .font(.subheadline).foregroundStyle(accent)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 17))
                .overlay {
                    RoundedRectangle(cornerRadius: 17)
                        .strokeBorder(accent.opacity(colorContrast == .increased ? 0.8 : 0.35),
                                      lineWidth: colorContrast == .increased ? 1.5 : 0.75)
                }
                .contentShape(RoundedRectangle(cornerRadius: 17))
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "加载这条消息的完整内容和交互"))
            .accessibilityIdentifier("chat.expandMessage.\(message.id.uuidString)")
            .chatMessageActions(conversationID: conversationID, messageID: message.id, isPinned: message.isPinned)
            Spacer(minLength: 20)
        }
    }
}

nonisolated private struct ChatTranscriptCollapsedMessage: Equatable {
    let id: UUID
    let role: ChatMessage.Role
    let createdAt: Date
    let isPinned: Bool
    let modelName: String?

    @MainActor init(_ message: ChatMessage) {
        id = message.id
        role = message.role
        createdAt = message.createdAt
        isPinned = message.isPinned
        modelName = message.modelName
    }
}

private struct MessageBubble: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatTranscriptLayoutContext) private var layoutContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0
    let conversationID: UUID
    let message: ChatMessage
    let presentation: MessagePresentation
    let character: ImportedCharacter?
    @Binding var isReasoningExpanded: Bool
    var loadingDraft: GenerationDraft? = nil
    var onContentReady: (() -> Void)? = nil
    var onContentFailure: (() -> Void)? = nil
    var onContentLoadingSlow: ((@escaping () -> Void) -> Void)? = nil
    @State private var readyContent: ChatMessageRenderIdentity?

    private var renderingPolicy: MessageRenderingPolicy {
        layoutContext?.messageDocuments.renderingPolicy(for: message, characterID: character?.id,
            conversationID: conversationID, store: store)
            ?? store.messageRenderingPolicy(for: message, characterID: character?.id, conversationID: conversationID)
    }

    private var hasRenderableHTML: Bool {
        store.runtimeConfiguration.enabled && store.runtimeConfiguration.renderHTML && presentation.containsHTML
    }

    private var renderIdentity: ChatMessageRenderIdentity {
        .init(message: message, presentation: presentation, policy: renderingPolicy, htmlEnabled: hasRenderableHTML,
              documentCache: layoutContext?.messageDocuments, conversationID: conversationID)
    }

    private var htmlIsReady: Bool { readyContent == renderIdentity }

    var body: some View {
        let renderIdentity = renderIdentity
        HStack(alignment: .top, spacing: 9) {
            if message.role == .user { Spacer(minLength: 34) }
            else if message.role == .assistant {
                CharacterAvatar(data: character?.avatarData, name: character?.name ?? String(localized: "角色"), size: 32)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(message.role == .user ? String(localized: "你") : message.role == .system ? String(localized: "系统") : character?.name ?? String(localized: "角色"))
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.primary)
                    if message.role == .assistant, let model = message.modelName, !model.isEmpty {
                        Text(verbatim: model).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                            .textSelection(.enabled)
                    }
                    if message.isPinned {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.tint).accessibilityLabel(String(localized: "已收藏"))
                    }
                }
                if let reasoning = presentation.reasoning, !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReasoningView(text: reasoning, isExpanded: $isReasoningExpanded)
                }
                if hasRenderableHTML {
                    ZStack(alignment: .topLeading) {
                        if !htmlIsReady, let loadingDraft, !loadingDraft.output.isEmpty {
                            IncrementalStreamingText(buffer: loadingDraft.output,
                                                     font: .systemFont(ofSize: store.chatAppearance.resolvedFontSize * textScale),
                                                     color: UIColor(store.chatAppearance.bodyColor?.color ?? Color.primary),
                                                     quoteColor: UIColor(store.chatAppearance.quoteColor?.color ?? store.theme.accent),
                                                     lineSpacing: store.chatAppearance.resolvedLineSpacing)
                        }
                        HelperMessageView(content: presentation.text, originalContent: message.content,
                                          conversationID: conversationID, messageID: message.id,
                                          variantID: message.activeVariantID, renderingPolicy: renderingPolicy, onContentReady: {
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                readyContent = renderIdentity
                                onContentReady?()
                            }
                        }, onContentFailure: onContentFailure, onContentLoadingSlow: onContentLoadingSlow)
                        .opacity(htmlIsReady || loadingDraft == nil ? 1 : 0)
                        .allowsHitTesting(htmlIsReady || loadingDraft == nil)
                        .id(message.activeVariantID)
                    }
                } else if let markdown = presentation.nativeMarkdown {
                    NativeMarkdownView(content: markdown, fontSize: store.chatAppearance.resolvedFontSize * textScale,
                                       runtimeContext: .init(conversationID: conversationID, messageID: message.id,
                                                             messageVariantID: message.activeVariantID))
                } else {
                    Text(presentation.markdown)
                        .textSelection(.enabled)
                        .scrollDisabled(true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if message.generationState == .stopped {
                    Label(String(localized: "已停止"), systemImage: "stop.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                } else if message.generationState == .failed {
                    Label(String(localized: "输出未完成，已保留收到的内容"), systemImage: "exclamationmark.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let failure = message.generationError, !failure.isEmpty {
                        Text(verbatim: failure)
                            .font(.footnote).foregroundStyle(Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .scrollDisabled(true)
                    }
                }
                Text(message.createdAt, format: .dateTime.hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: store.chatAppearance.resolvedFontSize * textScale))
            .lineSpacing(store.chatAppearance.resolvedLineSpacing)
            .padding(14)
            .background(message.role == .user
                        ? store.chatAppearance.userBubbleColor?.color ?? store.theme.userBubble(dark: colorScheme == .dark)
                        : store.chatAppearance.assistantBubbleColor?.color ?? AppTheme.assistantBubble(dark: colorScheme == .dark), in: RoundedRectangle(cornerRadius: 17))
            .overlay {
                RoundedRectangle(cornerRadius: 17)
                    .strokeBorder(message.role == .user ? store.theme.accent.opacity(colorContrast == .increased ? 0.75 : 0.35) : Color.primary.opacity(colorContrast == .increased ? 0.5 : 0.16),
                                  lineWidth: colorContrast == .increased ? 1.5 : 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 17))
            .chatMessageActions(conversationID: conversationID, message: message)
            if message.role != .user { Spacer(minLength: 20) }
        }
        .onChange(of: renderIdentity, initial: true) {
            if !hasRenderableHTML { onContentReady?() }
        }
    }
}

private struct ChatTranscriptItem: Identifiable, Equatable {
    let id: UUID
    let message: ChatMessage?
    let generationID: UUID?
    let index: Int
    var isLast: Bool
    var hiddenCount: Int = 0
    // Make expansion an explicit UIKit snapshot input, rather than relying on
    // a hosting cell noticing an external session change on its first mount.
    var isExpanded = true
    var collapsedMessage: ChatTranscriptCollapsedMessage?
}

/// A stable row survives the temporary→archived transition, including same-turn
/// regeneration. Its lightweight cache is not observable during network batches.
private struct ChatTranscriptRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatTranscriptLayoutContext) private var layoutContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let conversationID: UUID
    let row: ChatTranscriptItem
    let character: ImportedCharacter?
    let depth: Int
    @Binding var reasoningExpansions: [UUID: Bool]
    var onContentReady: (() -> Void)? = nil
    var onContentDisplayed: (() -> Void)? = nil
    @State private var transition = ChatMessageTransition()
    @State private var readyContent: ChatMessageRenderIdentity?
    @State private var revealedVariantID: UUID?
    @State private var handedOffContent: ChatMessageRenderIdentity?
    @State private var fadingContent: ChatMessageRenderIdentity?
    @State private var handoffOpacity = 0.0
    @State private var slowHTMLRetry: (content: ChatMessageRenderIdentity, action: () -> Void)?

    var body: some View {
        let message = row.generationID == nil ? row.message : nil
        let presentation = message.map {
            layoutContext?.messageDocuments.presentation(for: $0, characterID: character?.id, depth: depth,
                conversationID: conversationID, store: store)
                ?? store.presentation(for: $0, characterID: character?.id, depth: depth, conversationID: conversationID)
        }
        let renderIdentity = message.flatMap { message in
            presentation.map {
                ChatMessageRenderIdentity(message: message, presentation: $0,
                                          policy: layoutContext?.messageDocuments.renderingPolicy(for: message, characterID: character?.id,
                                              depth: depth, conversationID: conversationID, store: store)
                                              ?? store.messageRenderingPolicy(for: message, characterID: character?.id, conversationID: conversationID),
                                          htmlEnabled: store.runtimeConfiguration.enabled && store.runtimeConfiguration.renderHTML && $0.containsHTML,
                                          documentCache: layoutContext?.messageDocuments, conversationID: conversationID)
            }
        }
        let archivedDraft = message.flatMap { message in
            presentation.flatMap { transition.finalizedDraft(for: message, presentation: $0) }
        }
        let needsHandoff = archivedDraft != nil && handedOffContent != renderIdentity
        let usesFinalLayout = needsHandoff && fadingContent == renderIdentity
        let retry = needsHandoff && slowHTMLRetry?.content == renderIdentity ? slowHTMLRetry?.action : nil
        let request = ChatMessageHandoff(content: renderIdentity, isPending: needsHandoff,
                                         isReady: readyContent == renderIdentity
                                            && revealedVariantID == message?.activeVariantID)
        ChatMessageHandoffLayout(usesFinalContent: row.generationID == nil && (!needsHandoff || usesFinalLayout)) {
            // Keep this node at the same position while its final characters
            // drain. Clearing the store draft must never empty a visible cell.
            if row.generationID != nil || needsHandoff {
                ChatGenerationRow(conversationID: conversationID, character: character,
                                  reasoningExpansions: $reasoningExpansions,
                                  displayMessageID: row.generationID ?? archivedDraft?.id,
                                  fallbackDraft: archivedDraft, isFinalizing: needsHandoff,
                                  retryHTML: retry.map { action in
                    {
                        slowHTMLRetry = nil
                        action()
                    }
                },
                                  onRevealFinished: {
                    if let message { revealedVariantID = message.activeVariantID }
                },
                                  onSnapshot: { transition.draft = $0 })
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(needsHandoff ? 1 - handoffOpacity : 1)
                    .allowsHitTesting(!needsHandoff || retry != nil)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        if !needsHandoff { transition.height = $0 }
                    }
            }
            if let message, let presentation {
                MessageBubble(conversationID: conversationID, message: message, presentation: presentation,
                              character: character,
                              isReasoningExpanded: Binding(get: { reasoningExpansions[message.activeVariantID] ?? false },
                                                           set: { reasoningExpansions[message.activeVariantID] = $0 }),
                              onContentReady: {
                    if slowHTMLRetry?.content == renderIdentity { slowHTMLRetry = nil }
                    readyContent = renderIdentity
                    onContentReady?()
                    if !needsHandoff { onContentDisplayed?() }
                }, onContentFailure: {
                    if slowHTMLRetry?.content == renderIdentity { slowHTMLRetry = nil }
                    guard needsHandoff, let renderIdentity else { return }
                    // Present the retry control when the final document
                    // fails. Only a successful render reports ready/read.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        handedOffContent = renderIdentity
                        transition.clear()
                    }
                }, onContentLoadingSlow: { action in
                    guard needsHandoff, let renderIdentity else { return }
                    slowHTMLRetry = (renderIdentity, action)
                })
                    .id(message.activeVariantID)
                    // The layout gives this host its real viewport while the
                    // outgoing text alone determines the row's occupied height.
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(nil, value: fadingContent)
                    .opacity(needsHandoff ? handoffOpacity : 1)
                    .allowsHitTesting(!needsHandoff)
            }
        }
        .frame(maxWidth: .infinity, minHeight: needsHandoff && !usesFinalLayout ? transition.height : nil, alignment: .topLeading)
        .clipped()
        .onChange(of: row.generationID) { _, generationID in
            guard generationID != nil else { return }
            handoffOpacity = 0
            fadingContent = nil
            readyContent = nil
            revealedVariantID = nil
            handedOffContent = nil
            slowHTMLRetry = nil
        }
        .onChange(of: renderIdentity) { _, current in
            handoffOpacity = 0
            fadingContent = nil
            if slowHTMLRetry?.content != current { slowHTMLRetry = nil }
        }
        .onChange(of: message?.activeVariantID) { _, variantID in
            if let variantID, transition.draft?.id != variantID { transition.clear() }
        }
        .task(id: request) {
            guard request.isPending, request.isReady, let content = request.content else { return }
            // Adopt the prepared layer's actual size before showing it, so
            // taller HTML cannot overlap the controls during the opacity fade.
            var layoutTransaction = Transaction(animation: nil)
            layoutTransaction.disablesAnimations = true
            withTransaction(layoutTransaction) { fadingContent = content }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if !reduceMotion {
                // Animate only these two local opacity values. Row height and
                // the rest of the transcript never receive a layout animation.
                withAnimation(.easeOut(duration: 0.12)) { handoffOpacity = 1 }
                do { try await Task.sleep(for: .milliseconds(140)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                handedOffContent = content
                transition.clear()
            }
            onContentDisplayed?()
        }
    }
}

nonisolated private struct ChatMessageHandoff: Equatable {
    let content: ChatMessageRenderIdentity?
    let isPending: Bool
    let isReady: Bool
}

/// Readiness belongs to the exact rendered output, not only a reply UUID. A
/// same-version edit or display-rule change must not reuse another page's ready.
nonisolated private struct ChatMessageRenderIdentity: Equatable {
    let variantID: UUID
    let originalContent: String
    let displayed: String
    let policy: MessageRenderingPolicy
    let htmlEnabled: Bool
    let documentScriptsEnabled: Bool
    let documentSessionRevision: UInt64?

    @MainActor init(message: ChatMessage, presentation: MessagePresentation, policy: MessageRenderingPolicy, htmlEnabled: Bool,
                    documentCache: ChatMessageDocumentCache?, conversationID: UUID) {
        variantID = message.activeVariantID
        // Distinct source messages can have identical regex output. Readiness
        // must still acknowledge the source version awaited by entry loading.
        originalContent = message.content
        displayed = presentation.text
        self.htmlEnabled = htmlEnabled
        documentSessionRevision = documentCache?.presentationRevision
        documentScriptsEnabled = htmlEnabled && policy.scriptsEnabled && documentCache?.allowsInteraction(
            in: .init(conversationID: conversationID, messageID: message.id, messageVariantID: message.activeVariantID)) == true
        self.policy = .init(renderCodeBlocks: policy.renderCodeBlocks, scriptsEnabled: documentScriptsEnabled,
                            renderMarkdown: policy.renderMarkdown)
    }
}

/// Both layers receive a real nonzero viewport during pre-rendering. Only the
/// selected layer contributes height, so waiting for HTML ready cannot depend on
/// releasing a zero-height frame or reserve the hidden replacement's full size.
private struct ChatMessageHandoffLayout: Layout {
    let usesFinalContent: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let primary = usesFinalContent ? subviews.last : subviews.first else { return .zero }
        return primary.sizeThatFits(.init(width: proposal.width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measuring = ProposedViewSize(width: bounds.width, height: nil)
        for subview in subviews {
            let size = subview.sizeThatFits(measuring)
            subview.place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: size.height))
        }
    }
}

@MainActor private final class ChatMessageTransition {
    var draft: GenerationDraft?
    var height: CGFloat = 0
    private var finalized: GenerationDraft?
    private var finalOutput: String?
    private var finalThought: String?

    func finalizedDraft(for message: ChatMessage, presentation: MessagePresentation) -> GenerationDraft? {
        guard var draft, draft.id == message.activeVariantID else { return nil }
        let thought = presentation.reasoning ?? ""
        if let finalized, finalized.id == draft.id, finalOutput == presentation.text, finalThought == thought {
            return finalized
        }
        Self.finish(&draft.output, with: presentation.text)
        Self.finish(&draft.thought, with: thought)
        finalized = draft
        finalOutput = presentation.text
        finalThought = thought
        return draft
    }

    func clear() {
        draft = nil
        finalized = nil
        finalOutput = nil
        finalThought = nil
        height = 0
    }

    private static func finish(_ buffer: inout GenerationTextBuffer, with text: String) {
        let previous = buffer.fullText
        if text.utf16.starts(with: previous.utf16) {
            buffer.append((text as NSString).substring(from: buffer.utf16Count))
        }
        // Final source/display rules can replace prose with HTML. Keep the
        // visible document until that replacement is ready instead of briefly
        // typing generated markup into the outgoing native text view.
    }
}



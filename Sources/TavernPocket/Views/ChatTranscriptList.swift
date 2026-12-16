import SwiftUI
import UIKit
import WebKit

struct ChatTranscriptNavigationRequest {
    enum Destination {
        case latest
        case message(UUID)
    }

    let id = UUID()
    let conversationID: UUID
    let destination: Destination
}

nonisolated enum ChatTranscriptRowMutation {
    case prependHistory
    case expandMessage
}

private struct ChatTranscriptPositionCaptureKey: EnvironmentKey {
    nonisolated static let defaultValue: @MainActor (ChatTranscriptRowMutation) -> Void = { _ in }
}

extension EnvironmentValues {
    nonisolated var captureChatTranscriptPosition: @MainActor (ChatTranscriptRowMutation) -> Void {
        get { self[ChatTranscriptPositionCaptureKey.self] }
        set { self[ChatTranscriptPositionCaptureKey.self] = newValue }
    }
}

/// A single UIKit scroll owner for a self-sizing SwiftUI transcript. Message
/// identity belongs to the data source; streaming content updates inside cells.
struct ChatTranscriptList<Row: Identifiable & Equatable, Content: View>: UIViewControllerRepresentable where Row.ID == UUID {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let conversationID: UUID
    let rows: [Row]
    let expansionSession: ChatMessageExpansionSession
    let expansionWindow: ChatMessageExpansionWindow
    let layoutContext: ChatTranscriptLayoutContext
    let initialSubmittedUserID: UUID?
    let automaticLatestRequest: Int
    let submittedUserID: UUID?
    let archivedUserIDs: Set<UUID>
    let interactionLatestRequest: Int
    let navigationRequest: ChatTranscriptNavigationRequest?
    let historyLoaderID: UUID
    let historyLoadRequest: Int
    let onInitialPosition: () -> Void
    let onPresentationConfirmed: () -> Void
    let onVisibleRowsChange: ([Row]) -> Void
    let content: (Row) -> Content

    init(conversationID: UUID, rows: [Row], expansionSession: ChatMessageExpansionSession,
         expansionWindow: ChatMessageExpansionWindow, layoutContext: ChatTranscriptLayoutContext,
         initialSubmittedUserID: UUID?, automaticLatestRequest: Int,
         submittedUserID: UUID?, archivedUserIDs: Set<UUID>,
         interactionLatestRequest: Int, navigationRequest: ChatTranscriptNavigationRequest?, historyLoaderID: UUID,
         historyLoadRequest: Int,
         onInitialPosition: @escaping () -> Void = {},
         onPresentationConfirmed: @escaping () -> Void = {},
         onVisibleRowsChange: @escaping ([Row]) -> Void = { _ in },
         @ViewBuilder content: @escaping (Row) -> Content) {
        self.conversationID = conversationID
        self.rows = rows
        self.expansionSession = expansionSession
        self.expansionWindow = expansionWindow
        self.layoutContext = layoutContext
        self.initialSubmittedUserID = initialSubmittedUserID
        self.automaticLatestRequest = automaticLatestRequest
        self.submittedUserID = submittedUserID
        self.archivedUserIDs = archivedUserIDs
        self.interactionLatestRequest = interactionLatestRequest
        self.navigationRequest = navigationRequest
        self.historyLoaderID = historyLoaderID
        self.historyLoadRequest = historyLoadRequest
        self.onInitialPosition = onInitialPosition
        self.onPresentationConfirmed = onPresentationConfirmed
        self.onVisibleRowsChange = onVisibleRowsChange
        self.content = content
    }

    func makeUIViewController(context: Context) -> ChatTranscriptListController<Row, Content> {
        let controller = ChatTranscriptListController<Row, Content>(conversationID: conversationID, layoutContext: layoutContext,
                                                                  initialSubmittedUserID: initialSubmittedUserID, content: content)
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: ChatTranscriptListController<Row, Content>, context: Context) {
        controller.onVisibleRowsChange = onVisibleRowsChange
        controller.onInitialPosition = onInitialPosition
        controller.onPresentationConfirmed = onPresentationConfirmed
        controller.receive(conversationID: conversationID, rows: rows, reduceMotion: reduceMotion,
                           expansionSession: expansionSession, expansionWindow: expansionWindow,
                           automaticLatestRequest: automaticLatestRequest,
                           submittedUserID: submittedUserID, archivedUserIDs: archivedUserIDs,
                           interactionLatestRequest: interactionLatestRequest,
                           navigationRequest: navigationRequest, historyLoaderID: historyLoaderID,
                           historyLoadRequest: historyLoadRequest, content: content)
    }

    static func dismantleUIViewController(_ controller: ChatTranscriptListController<Row, Content>, coordinator: ()) {
        controller.invalidate()
    }
}

/// UIHostingConfiguration propagates SwiftUI intrinsic-size changes to native
/// self-sizing cells. Only this controller restores reading positions or scrolls.
final class ChatTranscriptListController<Row: Identifiable & Equatable, Content: View>: UIViewController,
    UITableViewDelegate where Row.ID == UUID {
    private let table = ChatTranscriptNativeTable(frame: .zero, style: .plain)
    private let initialPositionCover = UIView()
    private let htmlLayout: ChatTranscriptLayoutContext
    private let layoutOwnerID = UUID()
    private var conversationID: UUID
    private var content: (Row) -> Content
    private var rows: [Row] = []
    private var rowsByID: [UUID: Row] = [:]
    private var queuedRows: [Row]?
    private var snapshotInFlight = false
    private var receivingRows = false
    private var snapshotRevision: UInt64 = 0
    private var valid = true
    private var reduceMotion = false
    private var historyLoaderID: UUID?
    private var counters: RequestCounters?
    private var pendingCommand: Command? = Command(destination: .latest, animated: false, isExplicit: false)
    private var animatedCommand: Command?
    private var pendingNavigationRequestID: UUID?
    private var followState = ChatTranscriptFollowState.latest
    private var followsLatest: Bool { followState.isFollowing }
    private var activeGenerationID: UUID?
    private weak var expansionSession: ChatMessageExpansionSession?
    private var expansionWindow: ChatMessageExpansionWindow?
    private var followDisplayLink: CADisplayLink?
    private var followTarget: CGFloat?
    private var lastFollowTimestamp: CFTimeInterval?
    private let turnFooter = UIView()
    private var hasInitialPosition = false
    private var isPresentedOnScreen = false
    private var readingAnchor: ReadingAnchor?
    private var historyLoadAnchor: ReadingAnchor?
    private var needsReadingAnchorRestore = false
    private var measuredHeights: [UUID: MeasuredHeight] = [:]
    private var explicitRowHeights: [UUID: MeasuredHeight] = [:]
    private var measurementRevision: UInt64 = 0
    private var reconciledMeasurementRevision: UInt64 = 0
    private var previousLayout: LayoutSignature?
    private var reconciling = false
    private var layoutDepth = 0
    private var awaitingMeasuredLayout = false
    private var reconciliationQueued = false
    private var offsetBeforeAutomaticLayout: CGFloat?
    private var preservingAutomaticOffset = false
    private var restoringReadingOffset = false
    private var interruptingForCommand = false
    private weak var focusedHTMLView: UIView?
    private var focusedHTMLRect: CGRect?
    private weak var suppressedHTMLFocusView: UIView?
    private var needsHTMLFocusReveal = false
    var onVisibleRowsChange: (([Row]) -> Void)?
    var onInitialPosition: (() -> Void)?
    var onPresentationConfirmed: (() -> Void)?
    private var needsPresentationConfirmation = true
    private var presentationConfirmationScheduled = false
    private var visibleRowsPublicationScheduled = false
    private var lastVisibleRows: [Row] = []

    private lazy var source = UITableViewDiffableDataSource<Int, UUID>(tableView: table) { [weak self] table, indexPath, id in
        guard let self, let row = self.rowsByID[id],
              let cell = table.dequeueReusableCell(withIdentifier: ChatTranscriptHostingCell.reuseID,
                                                   for: indexPath) as? ChatTranscriptHostingCell else { return nil }
        let isReconfiguring = cell.representedID == id
        cell.representedID = id
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.onMeasuredHeight = { [weak self] id, width, height in
            self?.recordMeasuredHeight(id: id, width: width, height: height)
        }
        let revision = cell.prepareForHostedContentUpdate()
        cell.onHostedHeightChange = { [weak self] in
            self?.hostedHeightDidChange()
        }
        cell.contentConfiguration = UIHostingConfiguration {
            self.content(row)
                .id(id)
                .environment(\.chatTranscriptLayoutContext, self.htmlLayout)
                .environment(\.captureChatTranscriptPosition, { [weak self] mutation in self?.capturePosition(before: mutation) })
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8.5)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    Color.clear
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak cell] size in
                            cell?.updateHostedSize(size, revision: revision)
                        }
                        // Renew only the measurement observer for same-sized
                        // reconfigurations, preserving the existing row state.
                        .id(revision)
                }
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
        if isReconfiguring { cell.invalidateIntrinsicContentSize() }
        return cell
    }

    init(conversationID: UUID, layoutContext: ChatTranscriptLayoutContext, initialSubmittedUserID: UUID?, content: @escaping (Row) -> Content) {
        self.conversationID = conversationID
        self.htmlLayout = layoutContext
        if let initialSubmittedUserID {
            pendingCommand = Command(destination: .submittedTurn(initialSubmittedUserID), animated: false, isExplicit: true)
        }
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        let container = UIView()
        container.backgroundColor = .clear
        table.translatesAutoresizingMaskIntoConstraints = false
        initialPositionCover.translatesAutoresizingMaskIntoConstraints = false
        initialPositionCover.backgroundColor = .systemBackground
        container.addSubview(table)
        container.addSubview(initialPositionCover)
        NSLayoutConstraint.activate([
            table.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            table.topAnchor.constraint(equalTo: container.topAnchor),
            table.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            initialPositionCover.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            initialPositionCover.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            initialPositionCover.topAnchor.constraint(equalTo: container.topAnchor),
            initialPositionCover.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        table.accessibilityElementsHidden = true
        view = container
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 140
        table.selfSizingInvalidation = .enabledIncludingConstraints
        table.estimatedSectionHeaderHeight = 0
        table.estimatedSectionFooterHeight = 0
        table.sectionHeaderHeight = 0
        table.sectionFooterHeight = 0
        table.sectionHeaderTopPadding = 0
        table.contentInset = UIEdgeInsets(top: 7.5, left: 0, bottom: 7.5, right: 0)
        turnFooter.isUserInteractionEnabled = false
        turnFooter.accessibilityElementsHidden = true
        table.tableFooterView = turnFooter
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .interactive
        table.allowsSelection = false
        table.alwaysBounceVertical = true
        table.scrollsToTop = false
        table.delegate = self
        table.register(ChatTranscriptHostingCell.self, forCellReuseIdentifier: ChatTranscriptHostingCell.reuseID)
        htmlLayout.scrollOwnerID = layoutOwnerID
        htmlLayout.isUserScrolling = { [weak self] in
            guard let self else { return false }
            return self.userIsScrolling
        }
        htmlLayout.willApplyHTMLHeight = { [weak self] _ in
            guard let self, self.valid, !self.followsLatest,
                  self.pendingCommand == nil, self.animatedCommand == nil else { return }
            if self.readingAnchor == nil { self.captureReadingAnchor() }
            self.needsReadingAnchorRestore = true
        }
        htmlLayout.didApplyHTMLHeight = { [weak self] in
            guard let self, self.valid else { return }
            self.needsPresentationConfirmation = true
            self.table.setNeedsLayout()
            self.reconcileAfterLayout()
        }
        htmlLayout.hasConfirmedPresentationLayout = { [weak self] in
            self?.hasConfirmedVisiblePresentation() == true
        }
        htmlLayout.didLayoutHTMLPresentation = { [weak self] in
            guard let self, self.valid else { return }
            self.needsPresentationConfirmation = true
            self.reconcileAfterLayout()
        }
        htmlLayout.revealHTMLFocus = { [weak self] view, rect in
            self?.receiveHTMLFocus(in: view, rect: rect)
        }
        table.beforeLayout = { [weak self] in
            guard let self else { return }
            if self.layoutDepth == 0, !self.preservingAutomaticOffset,
               self.isPresentedOnScreen, self.hasInitialPosition, self.activeGenerationID != nil,
               self.followsLatest, !self.userIsScrolling,
               !self.snapshotInFlight, self.pendingCommand == nil, self.animatedCommand == nil {
                self.offsetBeforeAutomaticLayout = self.table.contentOffset.y
            }
            self.layoutDepth += 1
        }
        table.afterLayout = { [weak self] in
            guard let self else { return }
            self.layoutDepth = max(0, self.layoutDepth - 1)
            if self.layoutDepth == 0 {
                self.awaitingMeasuredLayout = false
                if let offset = self.offsetBeforeAutomaticLayout {
                    self.offsetBeforeAutomaticLayout = nil
                    let preserved = self.clampedOffset(offset)
                    if abs(self.table.contentOffset.y - preserved) > 0.5 {
                        // Self-sizing may compensate before our measured
                        // target is ready. Keep that intermediate jump out of
                        // the visible stream; the single follower moves later.
                        self.preservingAutomaticOffset = true
                        self.table.setContentOffset(CGPoint(x: self.table.contentOffset.x, y: preserved), animated: false)
                        self.preservingAutomaticOffset = false
                    }
                }
                self.reconcileAfterLayout()
                self.scheduleVisibleRowsPublication()
            }
        }
        table.onContact = { [weak self] in self?.userContactBegan() }
        table.onContactEnd = { [weak self] in self?.userContactEnded() }
        table.onVerticalPanIntent = { [weak self] in
            self?.suppressHTMLFocus()
            self?.userTookControl()
        }
        _ = source
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let expansionSession, expansionSession.allowsSessionCaching,
           expansionSession.conversationID == conversationID {
            htmlLayout.messageDocuments.bind(expansionSession)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isPresentedOnScreen = true
        table.setNeedsLayout()
        table.layoutIfNeeded()
        reconcileAfterLayout()
        scheduleVisibleRowsPublication()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reconcileAfterLayout()
        scheduleVisibleRowsPublication()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isPresentedOnScreen = false
        lastVisibleRows = []
        onVisibleRowsChange?([])
        stopFollowingMotion()
    }

    func receive(conversationID: UUID, rows incoming: [Row], reduceMotion: Bool,
                 expansionSession: ChatMessageExpansionSession, expansionWindow: ChatMessageExpansionWindow,
                 automaticLatestRequest: Int, submittedUserID: UUID?, archivedUserIDs: Set<UUID>,
                 interactionLatestRequest: Int, navigationRequest: ChatTranscriptNavigationRequest?,
                 historyLoaderID: UUID, historyLoadRequest: Int, content: @escaping (Row) -> Content) {
        guard valid else { return }
        receivingRows = true
        defer {
            receivingRows = false
            reconcileAfterLayout()
        }
        loadViewIfNeeded()
        self.content = content
        self.expansionSession = expansionSession
        self.expansionWindow = expansionWindow
        self.reduceMotion = reduceMotion
        if activeGenerationID != expansionWindow.generationID || reduceMotion { stopFollowingMotion() }
        activeGenerationID = expansionWindow.generationID
        self.historyLoaderID = historyLoaderID
        var seen = Set<UUID>()
        let uniqueRows = incoming.filter { seen.insert($0.id).inserted }
        if self.conversationID != conversationID {
            settleNavigationRequest()
            self.conversationID = conversationID
            stopFollowingMotion()
            animatedCommand = nil
            table.stopScrollingAndZooming()
            followState = .latest
            setTurnSpace(0)
            hasInitialPosition = false
            initialPositionCover.isHidden = false
            table.accessibilityElementsHidden = true
            readingAnchor = nil
            historyLoadAnchor = nil
            needsReadingAnchorRestore = false
            lastVisibleRows = []
            measuredHeights.removeAll()
            explicitRowHeights.removeAll()
            measurementRevision = 0
            reconciledMeasurementRevision = 0
            awaitingMeasuredLayout = false
            clearHTMLFocus()
            suppressedHTMLFocusView = nil
            previousLayout = nil
            counters = nil
            pendingCommand = Command(destination: .latest, animated: false, isExplicit: false)
        }
        // Revoke outgoing documents before applying the new generation row.
        // The same observable session controls both cell display and the bridge.
        htmlLayout.messageDocuments.bind(expansionSession)
        expansionSession.synchronize(conversationID: conversationID, window: expansionWindow)
        let next = RequestCounters(automatic: automaticLatestRequest, submittedUserID: submittedUserID,
                                   latest: interactionLatestRequest, historyLoad: historyLoadRequest)
        if let old = counters {
            if old.historyLoad != next.historyLoad {
                if let historyLoadAnchor {
                    readingAnchor = historyLoadAnchor
                } else {
                    userTookControl()
                    suppressHTMLFocus()
                }
                historyLoadAnchor = nil
                needsReadingAnchorRestore = readingAnchor != nil
            }
            if old.automatic != next.automatic, followState == .latest {
                enqueue(Command(destination: .latest, animated: false, isExplicit: false))
            }
            // Consume the new user identity before its rows are applied. A
            // deletion or history replacement is not an explicit send action.
            if old.submittedUserID != next.submittedUserID, let submittedUserID,
               old.submittedUserID.map({ archivedUserIDs.contains($0) }) ?? true {
                enqueue(Command(destination: .submittedTurn(submittedUserID), animated: true, isExplicit: true))
            }
            if old.latest != next.latest { enqueue(Command(destination: .latest, animated: true, isExplicit: true)) }
        }
        // A toolbar request can predate the first native host. An unfinished
        // request can reattach, but completed or superseded requests stay settled.
        if let navigationRequest, navigationRequest.conversationID == conversationID,
           navigationRequest.id != pendingNavigationRequestID,
           htmlLayout.canReceiveNavigationRequest(navigationRequest.id, ownerID: layoutOwnerID) {
            switch navigationRequest.destination {
            case .latest:
                enqueue(Command(destination: .latest, animated: true, isExplicit: true), navigationRequestID: navigationRequest.id)
            case .message(let id) where seen.contains(id):
                enqueue(Command(destination: .message(id), animated: true, isExplicit: true), navigationRequestID: navigationRequest.id)
            case .message:
                settleNavigationRequest()
                htmlLayout.settleNavigationRequest(navigationRequest.id, ownerID: layoutOwnerID)
            }
        }
        counters = next
        if snapshotInFlight {
            queuedRows = uniqueRows
        } else if rows != uniqueRows {
            applyRows(uniqueRows)
        } else {
            reconcileAfterLayout()
        }
    }

    func invalidate() {
        valid = false
        isPresentedOnScreen = false
        onVisibleRowsChange = nil
        onInitialPosition = nil
        onPresentationConfirmed = nil
        stopFollowingMotion()
        // The transcript owns prepared documents and heights. Disposing a list
        // host must not destroy pages that its replacement is about to mount.
        htmlLayout.detachScrollOwner(layoutOwnerID)
        snapshotRevision &+= 1
        pendingCommand = nil
        animatedCommand = nil
        queuedRows = nil
        awaitingMeasuredLayout = false
        clearHTMLFocus()
        suppressedHTMLFocusView = nil
        table.stopScrollingAndZooming()
        table.beforeLayout = nil
        table.afterLayout = nil
        table.onContact = nil
        table.onContactEnd = nil
        table.onVerticalPanIntent = nil
        table.delegate = nil
        table.dataSource = nil
    }

    private func applyRows(_ incoming: [Row]) {
        // Data-source application is serialized. A newer update replaces only
        // the queued snapshot and the latest navigation intent wins.
        if let animatedCommand, !animatedCommand.destination.isSubmittedTurn {
            self.animatedCommand = nil
            interruptingForCommand = true
            table.stopScrollingAndZooming()
            interruptingForCommand = false
            if pendingCommand == nil { pendingCommand = animatedCommand }
        }
        // UIHostingConfiguration buttons can update their row during the
        // tail of a tap. Only a real drag or deceleration owns the offset.
        if !followsLatest, !table.isDragging, !table.isDecelerating {
            if readingAnchor == nil { captureReadingAnchor() }
            needsReadingAnchorRestore = true
        }
        let previous = rowsByID
        needsPresentationConfirmation = true
        rows = incoming
        rowsByID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(incoming.map(\.id))
        let changed = incoming.compactMap { row in
            previous[row.id].map { $0 != row } == true ? row.id : nil
        }
        for id in changed {
            measuredHeights[id] = nil
            explicitRowHeights[id] = nil
        }
        snapshot.reconfigureItems(changed)
        snapshotInFlight = true
        snapshotRevision &+= 1
        let revision = snapshotRevision
        source.apply(snapshot, animatingDifferences: false) { [weak self] in
            guard let self, self.valid else { return }
            self.snapshotInFlight = false
            // Conversation replacement can obsolete the result; the latest
            // snapshot is still applied before any destination is consumed.
            if let queued = self.queuedRows {
                self.queuedRows = nil
                if queued != self.rows { self.applyRows(queued); return }
            }
            guard revision == self.snapshotRevision else { return }
            self.measuredHeights = self.measuredHeights.filter { self.rowsByID[$0.key] != nil }
            self.explicitRowHeights = self.explicitRowHeights.filter { self.rowsByID[$0.key] != nil }
            for case let cell as ChatTranscriptHostingCell in self.table.visibleCells {
                cell.invalidateHostedSizeIfNeeded()
            }
            self.table.setNeedsLayout()
            self.table.layoutIfNeeded()
            if self.needsReadingAnchorRestore, !self.userIsScrolling { self.performReconciliation() }
            self.reconcileAfterLayout()
        }
    }

    private func enqueue(_ command: Command, navigationRequestID: UUID? = nil) {
        if case .submittedTurn = command.destination { ChatDiagnostics.record("scroll.submittedTurn", count: rows.count) }
        // A delayed generation callback is not a new reading intent. Never
        // queue it to pull a history reader back after their gesture ends.
        // The initial command is already retained from construction. Once the
        // user takes control, even an unfinished initial layout cannot authorize
        // a later automatic request to take that control back.
        guard command.isExplicit || (followsLatest && !userIsScrolling) else { return }
        settleNavigationRequest()
        pendingNavigationRequestID = navigationRequestID
        stopFollowingMotion()
        if command.isExplicit { suppressHTMLFocus() }
        let hadAnimation = animatedCommand != nil
        animatedCommand = nil
        pendingCommand = command
        switch command.destination {
        case .latest: followState = .latest; setTurnSpace(0)
        case .submittedTurn(let id): followState = .submittedTurn(id)
        case .message: followState = .reading; setTurnSpace(0)
        }
        if command.isExplicit || hadAnimation {
            interruptingForCommand = true
            table.stopScrollingAndZooming()
            if command.isExplicit, table.isTracking || table.isDragging {
                // stopScrollingAndZooming stops momentum; cancelling this pan
                // also gives a toolbar request control while a finger is down.
                let pan = table.panGestureRecognizer
                let wasEnabled = pan.isEnabled
                pan.isEnabled = false
                pan.isEnabled = wasEnabled
            }
            interruptingForCommand = false
        }
        if command.isExplicit { htmlLayout.flushHeightUpdates() }
    }

    private func settleNavigationRequest() {
        guard let requestID = pendingNavigationRequestID else { return }
        pendingNavigationRequestID = nil
        htmlLayout.settleNavigationRequest(requestID, ownerID: layoutOwnerID)
    }

    private func receiveHTMLFocus(in focusedView: UIView, rect: CGRect?) {
        guard valid else { return }
        guard let rect else {
            if focusedHTMLView === focusedView { clearHTMLFocus() }
            if suppressedHTMLFocusView === focusedView { suppressedHTMLFocusView = nil }
            return
        }
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite, !rect.isEmpty,
              focusedView.isDescendant(of: table), suppressedHTMLFocusView !== focusedView else { return }
        // A viewport/measurement report from an already focused editor is not
        // a new navigation request. Explicit tools and a drag keep precedence.
        guard pendingCommand?.isExplicit != true, animatedCommand == nil,
              !table.isDragging, !table.isDecelerating else { return }
        let beginsFocus = focusedHTMLView !== focusedView || focusedHTMLRect == nil
        if beginsFocus { userTookControl() }
        guard beginsFocus || focusedHTMLRect != rect else { return }
        focusedHTMLView = focusedView
        focusedHTMLRect = rect
        needsHTMLFocusReveal = true
        table.setNeedsLayout()
    }

    private func clearHTMLFocus() {
        focusedHTMLView = nil
        focusedHTMLRect = nil
        needsHTMLFocusReveal = false
    }

    private func suppressHTMLFocus() {
        if let focusedHTMLView { suppressedHTMLFocusView = focusedHTMLView }
        clearHTMLFocus()
    }

    /// The editor reports a rectangle in its actual native WebView coordinates.
    /// Keyboard avoidance is provided by this table's resized viewport; there
    /// is no second keyboard-height estimate or nested WebKit scroll position.
    private func revealFocusedHTMLIfNeeded(layoutChanged: Bool) -> Bool {
        guard let focusedView = focusedHTMLView, let localRect = focusedHTMLRect else { return false }
        guard focusedView.window === table.window, focusedView.isDescendant(of: table) else {
            clearHTMLFocus()
            return false
        }
        needsReadingAnchorRestore = false
        guard needsHTMLFocusReveal || layoutChanged else { return true }
        needsHTMLFocusReveal = false
        let focusRect = focusedView.convert(localRect, to: table)
        let visibleRect = table.bounds.inset(by: table.adjustedContentInset)
        guard !visibleRect.isEmpty, focusRect.minY.isFinite, focusRect.maxY.isFinite else { return true }
        var target = table.contentOffset.y
        if focusRect.height <= visibleRect.height {
            if focusRect.minY < visibleRect.minY { target += focusRect.minY - visibleRect.minY }
            else if focusRect.maxY > visibleRect.maxY { target += focusRect.maxY - visibleRect.maxY }
        } else {
            // A large editor cannot fit in the viewport. Keep the visible part
            // stable, moving only when the whole editor is outside the viewport.
            if focusRect.maxY <= visibleRect.minY { target += focusRect.maxY - visibleRect.maxY }
            else if focusRect.minY >= visibleRect.maxY { target += focusRect.minY - visibleRect.minY }
        }
        target = clampedOffset(target)
        if abs(table.contentOffset.y - target) > 0.5 {
            restoringReadingOffset = true
            defer { restoringReadingOffset = false }
            table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: false)
        }
        captureReadingAnchor()
        return true
    }

    private func recordMeasuredHeight(id: UUID, width: CGFloat, height: CGFloat) {
        guard valid, rowsByID[id] != nil, width.isFinite, height.isFinite,
              width > 0, height > 0 else { return }
        let previous = measuredHeights[id]
        measuredHeights[id] = MeasuredHeight(width: width, height: height)
        if let previous, abs(previous.height - height) <= 0.5,
           abs(previous.width - width) <= 0.5 { return }
        hostedHeightDidChange()
    }

    private func hostedHeightDidChange() {
        guard valid else { return }
        needsPresentationConfirmation = true
        // Two rows may reflow in opposite directions without changing total
        // contentSize. Keep that real geometry change distinct from a scroll
        // frame whose only difference is contentOffset.
        measurementRevision &+= 1
        // All self-sizing content participates, including Markdown, reasoning
        // disclosure and generation handoff. A WebKit notification alone cannot
        // cover those changes, nor does it prove the native row has resized yet.
        if !followsLatest, !table.isDragging, !table.isDecelerating,
           pendingCommand == nil, animatedCommand == nil {
            needsReadingAnchorRestore = true
        }
        // A hosting cell can lay itself out outside UITableView.layoutSubviews.
        // Request one native pass so the row rect is current before reconciling.
        awaitingMeasuredLayout = true
        table.setNeedsLayout()
        reconcileAfterLayout()
    }

    /// A hosting row and its table can each complete several sizing passes for
    /// one received batch. Reconcile once after those passes, never once per
    /// intermediate contentSize or footer change.
    private func reconcileAfterLayout() {
        guard valid, isPresentedOnScreen, !reconciliationQueued, !reconciling else { return }
        // Ordinary scrolling lays out the table on every frame. It does not
        // need another main-loop layout/positioning pass: UIKit owns the pan,
        // didScroll records its reading anchor, and endDragging flushes HTML.
        // Keep explicit navigation eligible even while it cancels a gesture.
        guard !userIsScrolling || pendingCommand?.isExplicit == true else { return }
        let signature = LayoutSignature(size: table.bounds.size, contentSize: table.contentSize,
                                        insets: table.adjustedContentInset)
        // The follower's offset updates also run UITableView.layoutSubviews at
        // display cadence. If geometry and intent are unchanged, that pass has
        // no positioning work and must not enqueue another async layout pass.
        guard pendingCommand != nil || needsReadingAnchorRestore || needsHTMLFocusReveal
                || needsPresentationConfirmation
                || awaitingMeasuredLayout || measurementRevision != reconciledMeasurementRevision
                || previousLayout != signature else { return }
        reconciliationQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.valid, self.isPresentedOnScreen,
               !self.userIsScrolling || self.pendingCommand?.isExplicit == true {
                self.table.layoutIfNeeded()
                self.reconciliationQueued = false
                self.performReconciliation()
            } else {
                self.reconciliationQueued = false
            }
        }
    }

    /// This controller remains the sole owner of layout-driven positioning.
    /// All targets use completed row geometry, independently of token cadence.
    private func performReconciliation() {
        guard valid, isPresentedOnScreen, !reconciling, !snapshotInFlight, !receivingRows, !interruptingForCommand,
              !awaitingMeasuredLayout, layoutDepth == 0,
              table.window != nil, table.bounds.width > 1, table.bounds.height > 1 else { return }
        reconciling = true
        let measuredRevision = measurementRevision
        defer {
            reconciling = false
            // Footer updates below can finish another synchronous layout. Its
            // final geometry is part of this pass, not a second scroll request.
            previousLayout = LayoutSignature(size: table.bounds.size, contentSize: table.contentSize,
                                             insets: table.adjustedContentInset)
            reconciledMeasurementRevision = measuredRevision
            confirmPresentationIfNeeded()
            scheduleVisibleRowsPublication()
            // Restoring or navigating can mount another cell during this
            // pass. Handle its newly reported size on the next native pass.
            if measurementRevision != measuredRevision { reconcileAfterLayout() }
        }
        commitUnappliedHostedRowHeights()
        let signature = LayoutSignature(size: table.bounds.size, contentSize: table.contentSize,
                                        insets: table.adjustedContentInset)
        let layoutChanged = previousLayout != signature || measurementRevision != reconciledMeasurementRevision
        let viewportChanged = previousLayout.map { $0.size != signature.size || $0.insets != signature.insets } ?? false
        previousLayout = signature
        // Explicit navigation takes precedence over an active drag/deceleration.
        // The command already cancelled native scrolling when it was received.
        if let pendingCommand, pendingCommand.isExplicit {
            execute(pendingCommand)
            return
        }
        guard !userIsScrolling else {
            // Even a stationary contact precedes a possible pan. Focus/anchor
            // positioning waits for contactEnd or the native end-drag callback.
            return
        }
        if let pendingCommand {
            execute(pendingCommand)
            return
        }
        guard animatedCommand == nil else { return }
        if revealFocusedHTMLIfNeeded(layoutChanged: layoutChanged) { return }
        if followsLatest {
            needsReadingAnchorRestore = false
            if layoutChanged {
                if case .submittedTurn(let id) = followState {
                    alignDestinationAfterLayout(.submittedTurn(id), smoothly: activeGenerationID != nil, viewportChanged: viewportChanged)
                } else {
                    alignDestinationAfterLayout(.latest, smoothly: activeGenerationID != nil, viewportChanged: viewportChanged)
                }
            }
        } else {
            // UITableView already adjusts its offset as estimated heights become
            // real. Restore a snapshot only for a concrete data/viewport update,
            // never against UIKit's compensation on every ordinary layout pass.
            if needsReadingAnchorRestore || viewportChanged {
                needsReadingAnchorRestore = !restoreReadingAnchor()
            }
            // Passive HTML reflow can clamp UIKit's offset toward the end. It
            // is not a new reading intent: keep the last user-confirmed anchor.
        }
    }

    /// Cache preparation may finish after a slow-load bypass. Its old initial
    /// position receipt cannot stand in for today's actual visible attachments.
    private func hasConfirmedVisiblePresentation() -> Bool {
        guard valid, htmlLayout.scrollOwnerID == layoutOwnerID,
              isPresentedOnScreen, hasInitialPosition, initialPositionCover.isHidden,
              !snapshotInFlight, !receivingRows, !reconciling, !awaitingMeasuredLayout,
              historyLoadAnchor == nil, !needsReadingAnchorRestore, layoutDepth == 0,
              pendingCommand == nil, animatedCommand == nil,
              table.window != nil, table.bounds.width > 1, table.bounds.height > 1,
              let paths = table.indexPathsForVisibleRows, !paths.isEmpty else { return false }
        var visibleIDs = Set<UUID>()
        for path in paths {
            guard let id = confirmedRowID(at: path) else { return false }
            visibleIDs.insert(id)
        }
        return !htmlLayout.hasPendingHeightUpdates(in: visibleIDs)
            && !htmlLayout.messageDocuments.hasUnconfirmedPresentation(in: visibleIDs)
    }

    private func confirmedRowID(at path: IndexPath) -> UUID? {
        guard let id = source.itemIdentifier(for: path),
              let cell = table.cellForRow(at: path) as? ChatTranscriptHostingCell,
              cell.representedID == id, let measurement = measuredHeights[id],
              let hostedHeight = cell.currentHostedHeight,
              abs(measurement.width - table.bounds.width) <= 0.5,
              abs(measurement.height - hostedHeight) <= 1 else { return nil }
        let rect = table.rectForRow(at: path)
        let cellRect = cell.convert(cell.bounds, to: table)
        guard abs(cellRect.minY - rect.minY) <= 0.5,
              abs(measurement.height - rect.height) <= 0.5,
              abs(measurement.height - cellRect.height) <= 0.5 else { return nil }
        return id
    }

    private func commitUnappliedHostedRowHeights() {
        let width = table.bounds.width
        let scale = max(1, table.traitCollection.displayScale)
        var changed = false
        for path in table.indexPathsForVisibleRows ?? [] {
            guard let id = source.itemIdentifier(for: path),
                  let cell = table.cellForRow(at: path) as? ChatTranscriptHostingCell,
                  cell.representedID == id, let hostedHeight = cell.currentHostedHeight,
                  abs(table.rectForRow(at: path).height - hostedHeight) > 1 else { continue }
            let size = MeasuredHeight(width: width, height: ceil(hostedHeight * scale) / scale)
            guard explicitRowHeights[id] != size else { continue }
            explicitRowHeights[id] = size
            changed = true
        }
        guard changed else { return }
        // UIKit can keep the preceding row height after an intrinsic size
        // invalidation. Commit the still-current measured heights together
        // without replacing content configurations or their WebView hosts.
        UIView.performWithoutAnimation {
            table.beginUpdates()
            table.endUpdates()
            table.layoutIfNeeded()
        }
    }

    private func confirmPresentationIfNeeded() {
        guard needsPresentationConfirmation, !presentationConfirmationScheduled,
              hasConfirmedVisiblePresentation() else { return }
        presentationConfirmationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentationConfirmationScheduled = false
            guard self.needsPresentationConfirmation, self.hasConfirmedVisiblePresentation() else { return }
            self.needsPresentationConfirmation = false
            self.onPresentationConfirmed?()
        }
    }

    private func execute(_ command: Command) {
        switch command.destination {
        case .latest: followState = .latest; setTurnSpace(0)
        case .submittedTurn(let id): followState = .submittedTurn(id)
        case .message: followState = .reading; setTurnSpace(0)
        }
        needsReadingAnchorRestore = false
        guard let indexPath = destinationIndexPath(command.destination) else {
            guard !rows.isEmpty else { return }
            settleNavigationRequest()
            pendingCommand = nil
            if !hasInitialPosition, !command.destination.isLatest {
                let fallback = Command(destination: .latest, animated: false, isExplicit: false)
                pendingCommand = fallback
                execute(fallback)
            }
            return
        }
        prepareDestinationGeometry(command.destination, path: indexPath)
        let alignment = alignmentForDestination(command.destination)
        let target = offsetForDestination(command.destination, path: indexPath)
        let needsMovement = abs(target - table.contentOffset.y) > 0.5
        let animated = command.animated && !reduceMotion && hasInitialPosition && needsMovement
        if animated {
            pendingCommand = nil
            animatedCommand = command
            // Use UIKit's interruptible scroll animation. No SwiftUI position,
            // arbitrary timer, empty anchor, or animation-completion reset exists.
            table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: true)
            return
        }
        UIView.performWithoutAnimation {
            if table.cellForRow(at: indexPath) == nil || needsMovement {
                table.scrollToRow(at: indexPath, at: alignment, animated: false)
            }
            table.layoutIfNeeded()
            alignDestinationAfterLayout(command.destination)
        }
        guard confirmedRowID(at: indexPath) != nil,
              abs(table.contentOffset.y - offsetForDestination(command.destination, path: indexPath)) <= 0.5 else {
            // Keep the request until a real self-sized target exists. A future
            // native layout/appearance completes it; there is no timed retry.
            return
        }
        if !hasInitialPosition {
            let visibleIDs = Set((table.indexPathsForVisibleRows ?? []).compactMap { source.itemIdentifier(for: $0) })
            guard !htmlLayout.hasPendingHeightUpdates(in: visibleIDs),
                  !htmlLayout.messageDocuments.hasUnconfirmedPresentation(in: visibleIDs) else { return }
        }
        let completedInitialPosition = !hasInitialPosition
        settleNavigationRequest()
        pendingCommand = nil
        hasInitialPosition = true
        initialPositionCover.isHidden = true
        table.accessibilityElementsHidden = false
        captureReadingAnchor()
        scheduleVisibleRowsPublication()
        if completedInitialPosition {
            let completedConversationID = conversationID
            DispatchQueue.main.async { [weak self] in
                guard let self, self.valid, self.hasInitialPosition,
                      self.conversationID == completedConversationID else { return }
                self.onInitialPosition?()
            }
        }
    }

    private func destinationIndexPath(_ destination: Destination) -> IndexPath? {
        let id: UUID?
        switch destination {
        case .latest: id = rows.last?.id
        case let .message(value), let .submittedTurn(value): id = value
        }
        guard let id else { return nil }
        return source.indexPath(for: id)
    }

    private func alignDestinationAfterLayout(_ destination: Destination, smoothly: Bool = false,
                                             viewportChanged: Bool = false) {
        guard let path = destinationIndexPath(destination) else { return }
        let alignment = alignmentForDestination(destination)
        let hasMeasuredTurn: Bool
        if case .submittedTurn(let id) = destination { hasMeasuredTurn = measuredHeights[id] != nil }
        else { hasMeasuredTurn = false }
        if !smoothly, table.cellForRow(at: path) == nil && !hasMeasuredTurn {
            // Only an explicit/initial position may synchronously mount its
            // offscreen destination. A smooth follower must approach the row
            // using table geometry; pre-scrolling here would visibly jump to
            // the target before its frame-based motion could begin.
            table.scrollToRow(at: path, at: alignment, animated: false)
            table.layoutIfNeeded()
        }
        prepareDestinationGeometry(destination, path: path)
        let target = offsetForDestination(destination, path: path)
        if smoothly, isPresentedOnScreen, hasInitialPosition, !reduceMotion {
            followMeasuredTarget(target, allowsBackwardMovement: viewportChanged)
        } else if abs(table.contentOffset.y - target) > 0.5 {
            stopFollowingMotion()
            table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: false)
        }
    }

    private func alignmentForDestination(_ destination: Destination) -> UITableView.ScrollPosition {
        switch destination {
        case .latest: .bottom
        case .message: .middle
        case .submittedTurn: .top
        }
    }

    private func offsetForDestination(_ destination: Destination, path: IndexPath) -> CGFloat {
        guard case .submittedTurn = destination else {
            return offsetForRow(path, at: alignmentForDestination(destination))
        }
        return clampedOffset(submittedTurnLayout(at: path).followOffset)
    }

    /// Changing footer geometry can synchronously trigger another native layout.
    /// Perform that work before reading the final target, so target calculation
    /// itself never changes the size/offset it is meant to describe.
    private func prepareDestinationGeometry(_ destination: Destination, path: IndexPath) {
        guard destination.isSubmittedTurn else { return }
        let proposed = submittedTurnLayout(at: path).tailSpace
        if activeGenerationID != nil, proposed > 0 {
            // Keep a short answer's initial footprint stable. Shrinking the
            // table footer on every new line lets UITableView compensate its
            // offset before the controller applies the turn anchor again.
            // Once real content fills that footprint, remove it exactly once.
            let maximum = max(0, table.bounds.height - table.adjustedContentInset.top - table.adjustedContentInset.bottom)
            setTurnSpace(min(maximum, max(turnFooter.bounds.height, proposed)))
        } else { setTurnSpace(proposed) }
    }

    private func submittedTurnLayout(at path: IndexPath) -> ChatTranscriptScrollPolicy.TurnLayout {
        let end = max(0, table.contentSize.height - turnFooter.bounds.height)
        return ChatTranscriptScrollPolicy.submittedTurn(
            userRect: table.rectForRow(at: path), contentEnd: end,
            viewportHeight: table.bounds.height, topInset: table.adjustedContentInset.top,
            bottomInset: table.adjustedContentInset.bottom)
    }

    private func setTurnSpace(_ height: CGFloat) {
        let height = max(0, height)
        guard abs(turnFooter.bounds.height - height) > 0.5 else { return }
        let offset = table.contentOffset.y
        UIView.performWithoutAnimation {
            turnFooter.frame = CGRect(x: 0, y: 0, width: table.bounds.width, height: height)
            table.tableFooterView = turnFooter
            table.layoutIfNeeded()
            // Updating a footer may apply UIKit's own scroll compensation.
            // Preserve the visible position until the single target is ready.
            let preserved = clampedOffset(offset)
            if abs(table.contentOffset.y - preserved) > 0.5 {
                table.setContentOffset(CGPoint(x: table.contentOffset.x, y: preserved), animated: false)
            }
        }
    }

    private func followMeasuredTarget(_ value: CGFloat, allowsBackwardMovement: Bool) {
        guard isPresentedOnScreen, followsLatest, !userIsScrolling,
              pendingCommand == nil, animatedCommand == nil else {
            stopFollowingMotion()
            return
        }
        // Appending text should never drag a message back down because an
        // intermediate estimate became smaller. Viewport changes may realign.
        let target = allowsBackwardMovement ? value : max(value, followTarget ?? table.contentOffset.y)
        followTarget = clampedOffset(target)
        guard let followTarget, abs(followTarget - table.contentOffset.y) > 0.5 else {
            stopFollowingMotion()
            return
        }
        guard followDisplayLink == nil else { return }
        let receiver = ChatTranscriptFollowTarget { [weak self] link in self?.advanceFollowingMotion(link) }
        let link = CADisplayLink(target: receiver, selector: #selector(ChatTranscriptFollowTarget.advance(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        lastFollowTimestamp = nil
        link.add(to: .main, forMode: .common)
        followDisplayLink = link
    }

    private func advanceFollowingMotion(_ link: CADisplayLink) {
        guard valid, isPresentedOnScreen, followsLatest, !reduceMotion,
              !userIsScrolling, pendingCommand == nil, animatedCommand == nil,
              table.window != nil, let followTarget else {
            stopFollowingMotion()
            return
        }
        guard !snapshotInFlight, !receivingRows, !reconciling,
              !awaitingMeasuredLayout, layoutDepth == 0 else { return }
        let target = clampedOffset(followTarget)
        let remaining = target - table.contentOffset.y
        let elapsed = min(0.05, max(0, lastFollowTimestamp.map { link.timestamp - $0 } ?? link.duration))
        lastFollowTimestamp = link.timestamp
        let fraction = CGFloat(1 - exp(-elapsed / 0.07))
        let next = abs(remaining) <= 0.5 ? target : table.contentOffset.y + remaining * fraction
        table.setContentOffset(CGPoint(x: table.contentOffset.x, y: next), animated: false)
        if abs(target - next) <= 0.5 { stopFollowingMotion() }
    }

    private func stopFollowingMotion() {
        followDisplayLink?.invalidate()
        followDisplayLink = nil
        followTarget = nil
        lastFollowTimestamp = nil
        offsetBeforeAutomaticLayout = nil
    }

    private func offsetForRow(_ indexPath: IndexPath, at alignment: UITableView.ScrollPosition) -> CGFloat {
        let rect = table.rectForRow(at: indexPath)
        let insets = table.adjustedContentInset
        let value: CGFloat
        switch alignment {
        case .middle: value = rect.midY - (table.bounds.height - insets.top - insets.bottom) / 2 - insets.top
        case .bottom: value = rect.maxY - table.bounds.height + insets.bottom
        default: value = rect.minY - insets.top
        }
        return clampedOffset(value)
    }

    private func clampedOffset(_ value: CGFloat) -> CGFloat {
        let minimum = -table.adjustedContentInset.top
        let maximum = max(minimum, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
        return min(maximum, max(minimum, value))
    }

    private func captureReadingAnchor() {
        guard !snapshotInFlight, layoutDepth == 0, let paths = table.indexPathsForVisibleRows else { return }
        let top = table.contentOffset.y + table.adjustedContentInset.top
        let visible = paths.sorted().filter { path in
            guard let id = source.itemIdentifier(for: path), id != historyLoaderID,
                  let cell = table.cellForRow(at: path) as? ChatTranscriptHostingCell else { return false }
            return cell.representedID == id
        }
        // Keep the first message under the loader when the loader itself is
        // the only visible row (for example, in a short keyboard viewport).
        let afterLoader = paths.first { source.itemIdentifier(for: $0) == historyLoaderID }.map {
            IndexPath(row: $0.row + 1, section: $0.section)
        }
        guard let path = visible.first(where: { table.rectForRow(at: $0).maxY > top + 0.5 }) ?? visible.first ?? afterLoader,
              let id = source.itemIdentifier(for: path) else { return }
        readingAnchor = ReadingAnchor(id: id, index: path.row, offsetWithinRow: top - table.rectForRow(at: path).minY)
    }

    private func capturePosition(before mutation: ChatTranscriptRowMutation) {
        guard valid, isPresentedOnScreen, hasInitialPosition, htmlLayout.scrollOwnerID == layoutOwnerID else { return }
        userTookControl()
        suppressHTMLFocus()
        switch mutation {
        case .prependHistory:
            historyLoadAnchor = readingAnchor
        case .expandMessage:
            needsReadingAnchorRestore = readingAnchor != nil
        }
    }

    private func restoreReadingAnchor() -> Bool {
        guard let anchor = readingAnchor, table.numberOfSections > 0,
              table.numberOfRows(inSection: 0) > 0 else { return true }
        let originalPath = source.indexPath(for: anchor.id)
        let path = originalPath ?? IndexPath(row: min(anchor.index, table.numberOfRows(inSection: 0) - 1), section: 0)
        func target(for rect: CGRect) -> CGFloat {
            let intra = originalPath == nil ? 0 : min(max(-table.bounds.height, anchor.offsetWithinRow), max(0, rect.height - 1))
            return clampedOffset(rect.minY + intra - table.adjustedContentInset.top)
        }
        func position(at offset: CGFloat) {
            if abs(table.contentOffset.y - offset) > 0.5 {
                table.setContentOffset(CGPoint(x: table.contentOffset.x, y: offset), animated: false)
            }
        }
        restoringReadingOffset = true
        defer { restoringReadingOffset = false }
        // The old cell can move outside UIKit's mounted rows after a prepend.
        // Use its estimate to mount it, then correct once using its real frame.
        UIView.performWithoutAnimation {
            position(at: target(for: table.rectForRow(at: path)))
            table.layoutIfNeeded()
            position(at: target(for: table.rectForRow(at: path)))
            table.layoutIfNeeded()
        }
        let rect = table.rectForRow(at: path)
        guard abs(table.contentOffset.y - target(for: rect)) <= 0.5 else { return false }
        // An anchor immediately below a loader can be outside a very short
        // viewport. There is no mounted cell to confirm until it enters view.
        guard rect.intersects(table.bounds) else { return true }
        return confirmedRowID(at: path) != nil
    }

    private var userIsScrolling: Bool {
        table.hasActiveContact || table.isTracking || table.isDragging || table.isDecelerating
    }

    /// Contact revokes automatic following before UIKit arbitrates the pan.
    /// Only a later explicit navigation request may authorize following again.
    private func userContactBegan() {
        userTookControl()
    }

    private func userContactEnded() {
        // Tracking may still be true inside touchesEnded. Reconcile once UIKit
        // has ended the contact, including height changes received during a tap.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.valid, !self.userIsScrolling else { return }
            self.htmlLayout.flushHeightUpdates()
            if self.followsLatest {
                self.previousLayout = nil
                self.table.setNeedsLayout()
            } else if self.needsHTMLFocusReveal || self.needsReadingAnchorRestore {
                self.reconcileAfterLayout()
            }
        }
    }

    private func userTookControl() {
        guard valid, !interruptingForCommand else { return }
        settleNavigationRequest()
        stopFollowingMotion()
        let hadAnimation = animatedCommand != nil
        animatedCommand = nil
        pendingCommand = nil
        if followState.isFollowing { ChatDiagnostics.record("scroll.reading") }
        followState.userTookControl()
        needsReadingAnchorRestore = false
        needsHTMLFocusReveal = false
        if hadAnimation, !table.isDragging, !table.isDecelerating {
            interruptingForCommand = true
            // Cancel the old programmatic animation without cancelling the
            // native pan that is beginning with this contact.
            table.setContentOffset(table.contentOffset, animated: false)
            interruptingForCommand = false
        }
        captureReadingAnchor()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        suppressHTMLFocus()
        userTookControl()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        scheduleVisibleRowsPublication()
        // A self-size pass can also emit didScroll. It must never turn following
        // off or overwrite a reading anchor with UIKit's transient compensation.
        if table.isDragging || table.isDecelerating,
           layoutDepth == 0, !snapshotInFlight, !reconciling, !interruptingForCommand,
           !awaitingMeasuredLayout, !preservingAutomaticOffset, !restoringReadingOffset,
           !needsReadingAnchorRestore { captureReadingAnchor() }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        scheduleVisibleRowsPublication()
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        scheduleVisibleRowsPublication()
    }

    private func scheduleVisibleRowsPublication() {
        guard valid, isPresentedOnScreen, hasInitialPosition, !visibleRowsPublicationScheduled else { return }
        visibleRowsPublicationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.visibleRowsPublicationScheduled = false
            guard self.valid, self.isPresentedOnScreen, self.hasInitialPosition, self.initialPositionCover.isHidden,
                  self.table.window != nil, self.htmlLayout.scrollOwnerID == self.layoutOwnerID,
                  !self.snapshotInFlight, !self.receivingRows, !self.reconciling, !self.awaitingMeasuredLayout,
                  self.historyLoadAnchor == nil, !self.needsReadingAnchorRestore, self.layoutDepth == 0,
                  self.expansionSession?.allowsSessionCaching == true,
                  self.expansionSession?.conversationID == self.conversationID else { return }
            let paths = (self.table.indexPathsForVisibleRows ?? []).sorted().filter {
                self.table.rectForRow(at: $0).intersects(self.table.bounds)
            }
            var visible: [Row] = []
            for path in paths {
                guard let id = self.confirmedRowID(at: path), let row = self.rowsByID[id] else { return }
                visible.append(row)
            }
            guard visible != self.lastVisibleRows else { return }
            self.lastVisibleRows = visible
            self.onVisibleRowsChange?(visible)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { userFinishedScrolling() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { userFinishedScrolling() }

    private func userFinishedScrolling() {
        guard !interruptingForCommand, animatedCommand == nil else { return }
        if !needsReadingAnchorRestore { captureReadingAnchor() }
        // Ending a gesture only records the reading position. Estimated row
        // geometry, cached cells or proximity to the bottom must never restore
        // following after the user explicitly took control. A latest command
        // from the toolbar/send/version action remains the sole way to resume.
        previousLayout = LayoutSignature(size: table.bounds.size, contentSize: table.contentSize,
                                         insets: table.adjustedContentInset)
        htmlLayout.flushHeightUpdates()
        reconcileAfterLayout()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard valid, let completed = animatedCommand else { return }
        if snapshotInFlight {
            // A send can finish its animation while the generation row is
            // being inserted. The navigation animation has already finished;
            // hand following over to the frame clock after that snapshot,
            // rather than enqueueing the animated send command a second time.
            animatedCommand = nil
            hasInitialPosition = true
            if followsLatest {
                settleNavigationRequest()
                previousLayout = nil
            } else if pendingCommand == nil {
                pendingCommand = Command(destination: completed.destination, animated: false,
                                         isExplicit: completed.isExplicit)
            }
            return
        }
        let wasReconciling = reconciling
        reconciling = true
        animatedCommand = nil
        table.layoutIfNeeded()
        hasInitialPosition = true
        // Finish the one navigation animation once. A changing stream target
        // belongs to the frame-based follower, not another UIKit animation.
        alignDestinationAfterLayout(completed.destination, smoothly: followsLatest && !reduceMotion)
        settleNavigationRequest()
        captureReadingAnchor()
        reconciling = wasReconciling
        reconcileAfterLayout()
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let id = source.itemIdentifier(for: indexPath), let measured = measuredHeights[id],
              abs(measured.width - table.bounds.width) < 0.5 else { return 140 }
        return measured.height
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let id = source.itemIdentifier(for: indexPath), let measured = explicitRowHeights[id],
              abs(measured.width - table.bounds.width) <= 0.5 else { return UITableView.automaticDimension }
        return measured.height
    }

    private struct RequestCounters {
        let automatic: Int
        let submittedUserID: UUID?
        let latest: Int
        let historyLoad: Int
    }

    private enum Destination {
        case latest
        case message(UUID)
        case submittedTurn(UUID)
        var isLatest: Bool { if case .latest = self { return true }; return false }
        var isSubmittedTurn: Bool { if case .submittedTurn = self { return true }; return false }
    }

    private struct Command {
        let destination: Destination
        let animated: Bool
        let isExplicit: Bool
    }

    private struct ReadingAnchor {
        let id: UUID
        let index: Int
        let offsetWithinRow: CGFloat
    }

    private struct MeasuredHeight: Equatable { let width: CGFloat; let height: CGFloat }

    private struct LayoutSignature: Equatable {
        let size: CGSize
        let contentSize: CGSize
        let insets: UIEdgeInsets
    }
}

private final class ChatTranscriptHostingCell: UITableViewCell {
    static let reuseID = "ChatTranscriptHostingCell"
    var representedID: UUID? {
        didSet {
            if representedID != oldValue {
                lastMeasurement = .zero
                textScrollBoundary.invalidate()
            }
        }
    }
    var onMeasuredHeight: (@MainActor (UUID, CGFloat, CGFloat) -> Void)?
    var onHostedHeightChange: (@MainActor () -> Void)?
    private var contentRevision: UInt64 = 0
    private var hostedSize: CGSize?
    private var lastMeasurement: CGSize = .zero
    private let textScrollBoundary = ChatTranscriptTextScrollBoundary()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        // Hosted SwiftUI content can resize ahead of the table's next layout.
        clipsToBounds = true
        contentView.clipsToBounds = true
    }

    required init?(coder: NSCoder) { return nil }

    func prepareForHostedContentUpdate() -> UInt64 {
        contentRevision &+= 1
        hostedSize = nil
        textScrollBoundary.invalidate()
        lastMeasurement = .zero
        setNeedsLayout()
        return contentRevision
    }

    func updateHostedSize(_ size: CGSize, revision: UInt64) {
        guard revision == contentRevision, representedID != nil,
              size.height.isFinite, size.height > 0, size.width.isFinite, size.width > 0 else { return }
        if let hostedSize, abs(hostedSize.height - size.height) <= 0.5,
           abs(hostedSize.width - size.width) <= 0.5 { return }
        hostedSize = size
        invalidateHostedSizeIfNeeded()
        onHostedHeightChange?()
    }

    func invalidateHostedSizeIfNeeded() {
        guard let height = currentHostedHeight, abs(bounds.height - height) > 1 else { return }
        invalidateIntrinsicContentSize()
    }

    var currentHostedHeight: CGFloat? {
        guard let hostedSize, abs(contentView.bounds.width - hostedSize.width) <= 1 else { return nil }
        return hostedSize.height
    }

    override func invalidateIntrinsicContentSize() {
        UIView.performWithoutAnimation { super.invalidateIntrinsicContentSize() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { textScrollBoundary.reset() }
        else { textScrollBoundary.invalidate() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        textScrollBoundary.update(in: contentView, size: size)
        if size.width > 0, size.height > 0, size != lastMeasurement, let representedID {
            lastMeasurement = size
            onMeasuredHeight?(representedID, size.width, size.height)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        // A browser or selectable text wrapper may appear without changing
        // row size. Inspect only this hit's ancestors, without changing its
        // target or scanning the hosted tree on repeated/nil-event hit tests.
        textScrollBoundary.prepareHit(target, in: contentView)
        return target
    }

    override func prepareForReuse() {
        textScrollBoundary.reset()
        super.prepareForReuse()
        representedID = nil
        onMeasuredHeight = nil
        onHostedHeightChange = nil
        contentRevision &+= 1
        hostedSize = nil
        lastMeasurement = .zero
    }
}

/// Native read-only message surfaces retain selection and horizontal scrolling,
/// while their vertical gestures belong to the transcript. Web content owns its
/// own overflow regions and must not inherit this native-text constraint.
@MainActor final class ChatTranscriptTextScrollBoundary {
    private weak var root: UIView?
    private var rootChildren: [ObjectIdentifier] = []
    private var discoveredSize: CGSize = .zero
    private var needsDiscovery = true
    private var scrollViews: [ObjectIdentifier: WeakGate] = [:]

    func invalidate() { needsDiscovery = true }

    func reset() {
        for entry in scrollViews.values { entry.value?.unbind(from: root) }
        scrollViews.removeAll()
        root = nil
        rootChildren.removeAll()
        discoveredSize = .zero
        needsDiscovery = true
    }

    func update(in root: UIView, size: CGSize) {
        let children = root.subviews.map(ObjectIdentifier.init)
        if needsDiscovery || self.root !== root || rootChildren != children || discoveredSize != size {
            if self.root !== root { reset() }
            self.root = root
            discover(in: root)
            rootChildren = children
            discoveredSize = size
            needsDiscovery = false
        }
        var removed: [ObjectIdentifier] = []
        for (id, entry) in scrollViews {
            guard let gate = entry.value, gate.isBound(to: root),
                  let scroll = gate.scrollView,
                  ChatTranscriptInnerScrollAxisGate.isEligible(scroll, in: root) else {
                entry.value?.unbind(from: root)
                removed.append(id)
                continue
            }
        }
        for id in removed { scrollViews.removeValue(forKey: id) }
    }

    func prepareHit(_ target: UIView?, in root: UIView) {
        var current = target
        var candidates: [UIScrollView] = []
        while let view = current, view !== root {
            if ChatTranscriptInnerScrollAxisGate.isIndependentInteractionRoot(view) { return }
            if let scroll = view as? UIScrollView, !(scroll is UITableView) {
                candidates.append(scroll)
            }
            current = view.superview
        }
        guard current === root else { return }
        for scroll in candidates { retain(scroll, in: root) }
    }

    private func discover(in root: UIView) {
        var pending = root.subviews
        var retained: Set<ObjectIdentifier> = []
        while let view = pending.popLast() {
            if ChatTranscriptInnerScrollAxisGate.isIndependentInteractionRoot(view) { continue }
            if let scroll = view as? UIScrollView, !(scroll is UITableView) {
                retained.insert(ObjectIdentifier(scroll))
                retain(scroll, in: root)
            }
            // Native text wrappers may contain further scroll surfaces. A
            // WKWebView subtree is excluded above: WebKit must keep its DOM
            // overflow and author controls rather than sharing a native Y lock.
            pending.append(contentsOf: view.subviews)
        }
        let removed = scrollViews.keys.filter { !retained.contains($0) }
        for id in removed { scrollViews.removeValue(forKey: id)?.value?.unbind(from: root) }
    }

    private func retain(_ scroll: UIScrollView, in root: UIView) {
        let gate = ChatTranscriptInnerScrollAxisGate.reusingOrInstalling(on: scroll)
        gate.bind(to: root)
        scrollViews[ObjectIdentifier(scroll)] = WeakGate(gate)
    }

    private final class WeakGate {
        weak var value: ChatTranscriptInnerScrollAxisGate?
        init(_ value: ChatTranscriptInnerScrollAxisGate) { self.value = value }
    }
}

/// Only a real contact/scroll session owns a Y anchor. Author-driven offsets
/// outside that session pass through, and horizontal offsets always survive.
nonisolated struct ChatTranscriptInnerScrollOffsetPolicy {
    private var contactY: CGFloat?

    mutating func beginContact(at offset: CGPoint) { contactY = offset.y }
    mutating func reset() { contactY = nil }

    mutating func adjustedOffset(_ proposed: CGPoint, previous: CGPoint, isUserInteracting: Bool) -> CGPoint {
        guard isUserInteracting else {
            contactY = nil
            return proposed
        }
        if contactY == nil { contactY = previous.y }
        return CGPoint(x: proposed.x, y: contactY ?? previous.y)
    }
}

/// A child pan waits only for this gate's axis decision. The gate cannot stop
/// the outer table, selection recognizers or controls, and never moves content.
@MainActor final class ChatTranscriptInnerScrollAxisGate: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private(set) weak var scrollView: UIScrollView?
    private weak var scopeRoot: UIView?
    private let contactObserver = ChatTranscriptContactObserver()
    private var offsetObservation: NSKeyValueObservation?
    private var offsetPolicy = ChatTranscriptInnerScrollOffsetPolicy()
    private var hasContact = false
    private var correctingOffset = false
    private var activeTouches: Set<UITouch> = []
    private var firstTouch: UITouch?
    private var initialLocation: CGPoint?

    static func reusingOrInstalling(on scroll: UIScrollView) -> ChatTranscriptInnerScrollAxisGate {
        if let gate = scroll.gestureRecognizers?.compactMap({ $0 as? ChatTranscriptInnerScrollAxisGate }).first {
            return gate
        }
        return ChatTranscriptInnerScrollAxisGate(scroll: scroll)
    }

    private init(scroll: UIScrollView) {
        scrollView = scroll
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        isEnabled = false
        contactObserver.cancelsTouchesInView = false
        contactObserver.delaysTouchesBegan = false
        contactObserver.delaysTouchesEnded = false
        contactObserver.delegate = self
        contactObserver.isEnabled = false
        contactObserver.onContact = { [weak self] in
            guard let self, let scroll = self.scrollView else { return }
            self.hasContact = true
            self.offsetPolicy.beginContact(at: scroll.contentOffset)
        }
        contactObserver.onContactEnd = { [weak self] in self?.hasContact = false }
        scroll.addGestureRecognizer(self)
        scroll.addGestureRecognizer(contactObserver)
        // UIKit has no removal API for this relationship. Keep and reuse the
        // same disabled gate when a retained document moves between cells.
        scroll.panGestureRecognizer.require(toFail: self)
    }

    required init?(coder: NSCoder) { return nil }

    func isBound(to root: UIView) -> Bool { scopeRoot === root }

    func bind(to root: UIView) {
        guard let scrollView, Self.isEligible(scrollView, in: root) else { return }
        if scopeRoot !== root { unbind(from: scopeRoot) }
        scopeRoot = root
        if !isEnabled { isEnabled = true }
        if !contactObserver.isEnabled { contactObserver.isEnabled = true }
        guard offsetObservation == nil else { return }
        offsetObservation = scrollView.observe(\.contentOffset, options: [.old]) { [weak self] scroll, change in
            MainActor.assumeIsolated {
                self?.offsetChanged(on: scroll, previous: change.oldValue ?? scroll.contentOffset)
            }
        }
    }

    func unbind(from root: UIView?) {
        // An old cell's delayed cleanup cannot deactivate a document that a
        // new cell has already rebound to its own scope.
        guard scopeRoot === root else { return }
        offsetObservation?.invalidate()
        offsetObservation = nil
        isEnabled = false
        contactObserver.isEnabled = false
        scopeRoot = nil
        hasContact = false
        offsetPolicy.reset()
    }

    static func isEditor(_ view: UIView) -> Bool {
        view is UITextField || (view as? UITextView)?.isEditable == true
    }

    static func isIndependentInteractionRoot(_ view: UIView) -> Bool {
        isEditor(view) || view is WKWebView
    }

    static func isEligible(_ scroll: UIScrollView, in root: UIView) -> Bool {
        guard !(scroll is UITableView) else { return false }
        var current: UIView? = scroll
        while let view = current {
            if isIndependentInteractionRoot(view) { return false }
            if view === root { return true }
            current = view.superview
        }
        return false
    }

    private func offsetChanged(on scroll: UIScrollView, previous: CGPoint) {
        guard !correctingOffset else { return }
        guard let scopeRoot, Self.isEligible(scroll, in: scopeRoot) else {
            unbind(from: scopeRoot)
            return
        }
        let proposed = scroll.contentOffset
        let adjusted = offsetPolicy.adjustedOffset(proposed, previous: previous,
            isUserInteracting: hasContact || scroll.isTracking || scroll.isDragging || scroll.isDecelerating)
        guard adjusted.y != proposed.y else { return }
        correctingOffset = true
        defer { correctingOffset = false }
        scroll.setContentOffset(adjusted, animated: false)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let scopeRoot, let scrollView, Self.isEligible(scrollView, in: scopeRoot) else {
            // A retained surface can leave its cell before that cell lays out
            // again. Release the failure dependency before its next touch.
            unbind(from: scopeRoot)
            return false
        }
        var current = touch.view
        while let view = current, view !== scopeRoot {
            if Self.isIndependentInteractionRoot(view) { return false }
            current = view.superview
        }
        return current === scopeRoot
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if wasEmpty {
            firstTouch = touches.first
            initialLocation = firstTouch?.location(in: view?.window)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .changed; return }
        guard state == .possible, let firstTouch, touches.contains(firstTouch), let initialLocation else { return }
        let location = firstTouch.location(in: view?.window)
        let dx = abs(location.x - initialLocation.x), dy = abs(location.y - initialLocation.y)
        if dy >= 6, dy > dx { state = .began }
        else if dx >= 6, dx > dy { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        activeTouches.subtract(touches)
        guard activeTouches.isEmpty else { return }
        state = state == .began || state == .changed ? (cancelled ? .cancelled : .ended) : .failed
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
        firstTouch = nil
        initialLocation = nil
        // Axis failure may reset before the finger lifts. The separate contact
        // observer retains the Y anchor through horizontal/diagonal movement.
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        preventedGestureRecognizer === scrollView?.panGestureRecognizer
    }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

private final class ChatTranscriptNativeTable: UITableView {
    var beforeLayout: (() -> Void)?
    var afterLayout: (() -> Void)?
    var onContact: (() -> Void)?
    var onContactEnd: (() -> Void)?
    var onVerticalPanIntent: (() -> Void)?
    private(set) var hasActiveContact = false
    private var contactObserver: ChatTranscriptContactObserver?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if contactObserver == nil {
            let observer = ChatTranscriptContactObserver()
            observer.onContact = { [weak self] in
                self?.hasActiveContact = true
                self?.onContact?()
            }
            observer.onContactEnd = { [weak self] in
                self?.hasActiveContact = false
                self?.onContactEnd?()
            }
            observer.onVerticalPanIntent = { [weak self] in self?.onVerticalPanIntent?() }
            observer.cancelsTouchesInView = false
            observer.delaysTouchesBegan = false
            observer.delaysTouchesEnded = false
            addGestureRecognizer(observer)
            contactObserver = observer
        }
    }

    override func layoutSubviews() {
        // UIKit self-sizing has its own default animation, independently of
        // the SwiftUI text transaction. Keep coalesced row resizing immediate.
        UIView.performWithoutAnimation {
            beforeLayout?()
            super.layoutSubviews()
            afterLayout?()
        }
    }
}

/// One weak callback lets the list's existing scroll owner follow a measured
/// target across frames. The clock exists only while that target is unsettled.
private final class ChatTranscriptFollowTarget: NSObject {
    let receive: @MainActor (CADisplayLink) -> Void

    init(receive: @escaping @MainActor (CADisplayLink) -> Void) { self.receive = receive }

    @objc func advance(_ link: CADisplayLink) { receive(link) }
}

/// Observe a complete contact without recognizing, cancelling or delaying child
/// controls. A vertical movement also hands control to the reader before UIKit
/// finishes arbitrating a pan against selectable streaming text.
private final class ChatTranscriptContactObserver: UIGestureRecognizer {
    var onContact: (() -> Void)?
    var onContactEnd: (() -> Void)?
    var onVerticalPanIntent: (() -> Void)?
    private var activeTouches: Set<UITouch> = []
    private var firstTouch: UITouch?
    private var initialLocation: CGPoint?
    private var reportedPanIntent = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let isFirstContact = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if isFirstContact {
            firstTouch = touches.first
            initialLocation = firstTouch?.location(in: view?.window)
            reportedPanIntent = false
            onContact?()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !reportedPanIntent, let firstTouch, touches.contains(firstTouch),
              let initialLocation else { return }
        let location = firstTouch.location(in: view?.window)
        let dx = abs(location.x - initialLocation.x), dy = abs(location.y - initialLocation.y)
        guard dy >= 10, dy > dx else { return }
        reportedPanIntent = true
        onVerticalPanIntent?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        activeTouches.subtract(touches)
        guard activeTouches.isEmpty else { return }
        state = .failed
        onContactEnd?()
    }

    override func reset() {
        super.reset()
        let hadContact = !activeTouches.isEmpty
        activeTouches.removeAll()
        firstTouch = nil
        initialLocation = nil
        reportedPanIntent = false
        if hadContact { onContactEnd?() }
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

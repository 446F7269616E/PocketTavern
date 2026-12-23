import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @State private var connectionTask: Task<Void, Never>?
    @State private var showsConnection = false
    @State private var sheet: ChatSheet?
    @State private var displayedConversationID: UUID?
    @State private var navigationRequest: ChatTranscriptNavigationRequest?
    @State private var deletingConversation: ChatDeletionRequest?
    @State private var scriptWindows = ScriptWindowSession()
    @State private var isVisible = false
    var conversationID: UUID? = nil
    var characterID: UUID? = nil
    var onConversationDeleted: (() -> Void)? = nil
    var onConversationSelected: ((UUID) -> Void)? = nil
    private let maximumContentWidth: CGFloat = 860
    private var showsTitleInContent: Bool { tabBarPlacement == .topBar }

    var body: some View {
        @Bindable var scriptWindows = scriptWindows
        VStack(spacing: 0) {
            if let conversation {
                contextBar(for: conversation)
            }
            messages
                .frame(maxWidth: maximumContentWidth)
        }
            .frame(maxWidth: .infinity)
            .background { ChatBackgroundView().ignoresSafeArea(.container) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer
                    .frame(maxWidth: maximumContentWidth)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemBackground), ignoresSafeAreaEdges: .bottom)
            }
            .overlay {
                if let conversation {
                    CharacterScriptOverlay(conversationID: conversation.id, windowSession: scriptWindows)
                        .id(conversation.id)
                }
            }
            .navigationTitle(showsTitleInContent ? "" : (conversation?.title ?? String(localized: "聊天")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let conversation {
                    chatToolbar(for: conversation)
                }
            }
            .sheet(item: $sheet) { destination in
                switch destination {
                case let .regex(id): RegexManagementView(characterID: id)
                case let .worldBook(id): WorldBookView(characterID: id)
                case let .scripts(characterID, conversationID): CharacterScriptsSheet(characterID: characterID, conversationID: conversationID)
                case .persona: ChatPersonaPicker()
                case let .variables(id): ConversationVariablesSheet(conversationID: id)
                case let .readAloud(id): ChatSpeechPlaybackView(conversationID: id)
                case let .pinned(id):
                    PinnedMessagesSheet(conversationID: id) { messageID in navigateTranscript(to: .message(messageID), conversationID: id) }
                case let .draftNotebook(id): ChatDraftNotebookSheet(conversationID: id)
                case let .generationLogs(id): ChatGenerationLogsView(conversationID: id)
                }
            }
            .sheet(item: $scriptWindows.presentation) { request in
                ScriptRuntimePage(request: request)
            }
            .modifier(ChatDeletionConfirmation(request: $deletingConversation) { id in
                guard store.deleteConversation(id: id) else { return }
                if let onConversationDeleted { onConversationDeleted() }
                else { dismiss() }
            })
            .onAppear {
                isVisible = true
                if let id = displayedConversationID ?? conversationID {
                    if onConversationSelected == nil, store.state.conversations.contains(where: { $0.id == id }) {
                        store.selectConversation(id)
                    }
                } else if let characterID {
                    store.openCharacter(id: characterID)
                    displayedConversationID = store.selectedConversation?.id
                } else {
                    displayedConversationID = store.selectedConversation?.id
                }
            }
            .onChange(of: conversation?.id) { previous, current in
                if let previous { scriptWindows.stop(context: .init(conversationID: previous)) }
                if navigationRequest?.conversationID != current { navigationRequest = nil }
            }
            .onChange(of: store.isGenerationLoggingEnabled) { _, enabled in
                if !enabled, case .generationLogs = sheet { sheet = nil }
            }
            .onChange(of: store.selectedProfile?.id) { connectionTask?.cancel() }
            .onDisappear {
                connectionTask?.cancel()
                isVisible = false
                if let id = conversation?.id { scriptWindows.stop(context: .init(conversationID: id)) }
            }
            .environment(\.chatPresentationActive, isVisible && scenePhase == .active
                         && conversation?.id == store.state.selectedConversationID)
    }

    private var conversation: Conversation? {
        if let id = displayedConversationID ?? conversationID {
            return store.state.conversations.first { $0.id == id }
        }
        if let characterID { return store.conversation(for: characterID) }
        return store.selectedConversation
    }

    private var character: ImportedCharacter? {
        let id = conversation?.characterID ?? characterID
        return store.state.characters.first { $0.id == id }
    }

    @ToolbarContentBuilder
    private func chatToolbar(for conversation: Conversation) -> some ToolbarContent {
        let leading = resolvedTool(store.chatTools.leading, fallback: .latest)
        let trailing = resolvedTool(store.chatTools.trailing, fallback: .automatic)
        toolbarShortcut(leading, placement: .topBarLeading)
        if !showsTitleInContent {
            ToolbarItem(placement: .principal) {
                conversationMenu(for: conversation)
                    .padding(.horizontal, 8)
            }
        }
        toolbarShortcut(trailing, placement: .topBarTrailing)
        if #available(iOS 27.0, *) {
            ToolbarOverflowMenu {
                ChatToolSections { quickTool($0) }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ChatToolSections { quickTool($0) }
                } label: {
                    Label(String(localized: "聊天菜单"), systemImage: "ellipsis")
                }
                .menuOrder(.fixed)
            }
        }
    }

    @ToolbarContentBuilder
    private func toolbarShortcut(_ tool: ChatQuickTool, placement: ToolbarItemPlacement) -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: placement) {
                quickTool(tool)
                    .buttonStyle(ChatShortcutButtonStyle())
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { quickTool(tool) }
        }
    }

    private func contextBar(for conversation: Conversation) -> some View {
        VStack(spacing: 0) {
            if showsTitleInContent {
                conversationMenu(for: conversation)
                    .frame(minHeight: 44)
            }
            HStack(spacing: 12) {
                CurrentPresetMenu()
                ChatConnectionButton { showsConnection = true }
                    .popover(isPresented: $showsConnection, arrowEdge: .top) {
                        ChatConnectionPopover(connectionTask: $connectionTask)
                            .presentationCompactAdaptation(.popover)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
            .padding(.bottom, 4)
            if let character {
                HStack(spacing: 12) {
                    resourceButton(String(localized: "正则"), systemImage: "text.magnifyingglass", destination: .regex(character.id))
                    if AppEdition.allowsAuthorCode {
                        resourceButton(String(localized: "脚本"), systemImage: "curlybraces", destination: .scripts(character.id, conversation.id))
                    }
                    resourceButton(String(localized: "chat.world.short", defaultValue: "世界书"),
                                   systemImage: "book.closed", destination: .worldBook(character.id))
                        .accessibilityLabel(String(localized: "世界书"))
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .chatCapsuleControls()
                .frame(minHeight: 44)
                .padding(.bottom, 6)
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .frame(maxWidth: maximumContentWidth)
        .frame(maxWidth: .infinity)
        .background(.bar, ignoresSafeAreaEdges: .top)
    }

    private func resourceButton(_ title: String, systemImage: String, destination: ChatSheet) -> some View {
        Button { sheet = destination } label: {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: systemImage).fixedSize()
                Text(title).fixedSize()
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(title)
    }

    private func conversationMenu(for conversation: Conversation) -> some View {
        Menu {
            if let character {
                Button(String(localized: "新聊天"), systemImage: "plus.bubble") {
                    if let id = store.createChat(characterID: character.id) { showConversation(id) }
                }
                let chats = store.conversations(for: character.id)
                if chats.count > 1 {
                    Menu(String(localized: "此角色的聊天"), systemImage: "bubble.left.and.bubble.right") {
                        ForEach(chats) { item in
                            Button { showConversation(item.id) } label: {
                                SelectionMenuLabel(title: item.title, isSelected: item.id == conversation.id)
                            }
                        }
                    }
                }
            }
            Section {
                Button(String(localized: "将聊天移到回收站"), systemImage: "trash", role: .destructive) {
                    deletingConversation = .init(id: conversation.id, title: conversation.title,
                                                 characterName: character?.name, messageCount: conversation.messages.count)
                }
            }
        } label: {
            ChatNavigationTitle(title: conversation.title, character: character)
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }

    @ViewBuilder private var messages: some View {
        if let conversation {
            ChatTranscriptView(conversation: conversation, character: character,
                               operation: store.generation(for: conversation.id),
                               navigationRequest: navigationRequest,
                               automaticExpandedMessageCount: store.runtimeConfiguration.automaticExpandedMessageCount)
                .id(conversation.id)
        } else {
            LibraryEmptyStateView(title: String(localized: "聊天不存在"), systemImage: "bubble.left", description: String(localized: "请返回聊天列表选择或新建聊天。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if let conversation {
                ChatScriptActionBar(conversationID: conversation.id)
                    .id(conversation.id)
            }
            ChatComposerInput(conversationID: conversation?.id)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var hasFloatingWindowScripts: Bool {
        guard let conversation else { return false }
        return store.hasCharacterFloatingWindowScripts(conversationID: conversation.id)
    }

    private func resolvedTool(_ selection: ChatQuickTool, fallback: ChatQuickTool) -> ChatQuickTool {
        let available = selection.isAvailable(generationLoggingEnabled: store.isGenerationLoggingEnabled) ? selection : fallback
        return available == .automatic ? (hasFloatingWindowScripts ? .floatingWindow : .pinned) : available
    }

    @ViewBuilder private func quickTool(_ tool: ChatQuickTool) -> some View {
        if tool == .floatingWindow, let conversation {
            ScriptFloatingWindowButton(context: .init(conversationID: conversation.id),
                                       title: String(localized: "悬浮窗"), windowSession: scriptWindows)
        } else {
            Button(tool.title, systemImage: tool.systemImage) { perform(tool) }
                .disabled(conversation == nil)
                .accessibilityLabel(tool.title)
        }
    }

    private func perform(_ tool: ChatQuickTool) {
        guard let conversation, tool.isAvailable(generationLoggingEnabled: store.isGenerationLoggingEnabled) else { return }
        switch tool {
        case .automatic, .floatingWindow: break // Resolved by the shared window button above.
        case .latest:
            navigateTranscript(to: .latest, conversationID: conversation.id)
        case .first:
            if let message = conversation.messages.first {
                navigateTranscript(to: .message(message.id), conversationID: conversation.id)
            }
        case .pinned:
            sheet = .pinned(conversation.id)
        case .draftNotebook: sheet = .draftNotebook(conversation.id)
        case .persona: sheet = .persona
        case .variables: sheet = .variables(conversation.id)
        case .readAloud: sheet = .readAloud(conversation.id)
        case .generationLogs: sheet = .generationLogs(conversation.id)
        }
    }

    private func navigateTranscript(to destination: ChatTranscriptNavigationRequest.Destination, conversationID: UUID) {
        guard conversation?.id == conversationID, store.state.selectedConversationID == conversationID else { return }
        navigationRequest = .init(conversationID: conversationID, destination: destination)
    }

    private func showConversation(_ id: UUID) {
        if let onConversationSelected { onConversationSelected(id) }
        else {
            displayedConversationID = id
            store.selectConversation(id)
        }
    }

}

extension View {
    func chatCapsuleControls() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }
}

@available(iOS 26.0, *)
private struct ChatShortcutButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.title2)
            .imageScale(.medium)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.tint)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

private struct ChatNavigationTitle: View {
    let title: String
    let character: ImportedCharacter?

    var body: some View {
        HStack(spacing: 6) {
            if let character {
                CharacterAvatar(data: character.avatarData, name: character.name, size: 30)
                    .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(verbatim: title).font(.headline)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                if let character {
                    Text(verbatim: character.name).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .allowsTightening(true)
            .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Keystrokes, focus and input geometry invalidate only this small subtree.
/// They never rebuild message history or update a script's full chat snapshot.
private struct ChatComposerInput: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.chatPresentationActive) private var presentationActive
    @FocusState private var isFocused: Bool
    @State private var composerOwnerID = UUID()
    @State private var composerIsVisible = false
    @State private var presentationLease: ChatComposerState.PresentationLease?
    @State private var inputRect = CGRect.zero
    @State private var formRect = CGRect.zero
    @State private var sendButtonRect = CGRect.zero
    let conversationID: UUID?

    private var composer: ChatComposerState { store.chatComposer }
    private var isActiveComposer: Bool {
        guard composerIsVisible, presentationActive, let conversationID,
              store.state.selectedConversationID == conversationID else { return false }
        return composer.isActive(conversationID: conversationID, ownerID: composerOwnerID)
    }
    private var isGeneratingHere: Bool { conversationID.flatMap { store.generation(for: $0) } != nil }
    private var isBusyHere: Bool { conversationID.map { store.isGenerating(conversationID: $0) } ?? false }
    private var canSend: Bool {
        guard isActiveComposer, let conversationID, !store.isRecovering, !composer.isSending, !isBusyHere else { return false }
        let text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && (text.hasPrefix("/") || store.generationConnectionFailure(conversationID: conversationID) == nil)
    }
    private var draftBinding: Binding<String> {
        let targetConversationID = conversationID
        let targetOwnerID = composerOwnerID
        let targetStore = store
        let composerState = composer
        return Binding(get: {
            targetConversationID.map { composerState.text(for: $0) } ?? ""
        }, set: { value in
            guard let targetConversationID, !targetStore.isRecovering,
                  targetStore.state.selectedConversationID == targetConversationID else { return }
            composerState.setDraft(value, conversationID: targetConversationID, ownerID: targetOwnerID)
        })
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(String(localized: "发送消息"), text: draftBinding, axis: .vertical)
                .id(conversationID)
                .lineLimit(1...(verticalSizeClass == .compact ? 3 : 6))
                // The bottom safe-area proposal can be shorter than the
                // wrapped text. Preserve its capped ideal height at this width.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .frame(minHeight: 48)
                .background(store.chatAppearance.inputBackgroundColor?.color ?? AppTheme.inputBackground(dark: colorScheme == .dark), in: RoundedRectangle(cornerRadius: 22))
                .overlay {
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(isFocused ? store.theme.accent : Color.primary.opacity(colorContrast == .increased ? 0.5 : 0.22),
                                      lineWidth: isFocused || colorContrast == .increased ? 1.5 : 1)
                }
                .focused($isFocused)
                .disabled(!isActiveComposer || store.isRecovering)
                .submitLabel(.send)
                .onSubmit { send() }
                .background {
                    ChatComposerGeometryReader { rect in
                        inputRect = rect
                        publishLayout()
                    }
                }
            Button {
                guard isActiveComposer else { return }
                if isGeneratingHere, let conversationID { store.stopGeneration(conversationID: conversationID) }
                else { send() }
            } label: {
                Label(isGeneratingHere ? String(localized: "停止") : String(localized: "发送"), systemImage: isGeneratingHere ? "stop.fill" : "arrow.up")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .controlSize(.regular)
            .frame(minWidth: 48, minHeight: 48)
            .disabled(!isActiveComposer || (!isGeneratingHere && !canSend))
            .accessibilityLabel(isGeneratingHere ? String(localized: "停止生成") : String(localized: "发送消息"))
            .accessibilityHint(isGeneratingHere ? String(localized: "停止接收并保留已收到的内容") : "")
            .background {
                ChatComposerGeometryReader { rect in
                    sendButtonRect = rect
                    publishLayout()
                }
            }
        }
        .background {
            ChatComposerGeometryReader { rect in
                formRect = rect
                publishLayout()
            }
        }
        .onAppear { composerIsVisible = true; activate(renewingOwnership: true) }
        .onChange(of: conversationID) { old, _ in
            isFocused = false
            if let old { composer.deactivate(conversationID: old, ownerID: composerOwnerID) }
            presentationLease = nil
            if composerIsVisible { activate(renewingOwnership: true) }
        }
        .onChange(of: presentationActive) { _, active in
            if active { activate(renewingOwnership: true) }
            else {
                isFocused = false
                if let conversationID { composer.deactivate(conversationID: conversationID, ownerID: composerOwnerID) }
            }
        }
        .onChange(of: isBusyHere) {
            if let conversationID { composer.setSending(isBusyHere, conversationID: conversationID) }
        }
        .onChange(of: store.isRecovering) { _, recovering in
            if !recovering && composerIsVisible { activate() }
        }
        .onChange(of: isFocused) { if isActiveComposer { composer.setFocused(isFocused) } }
        .onChange(of: composer.isFocused) { if isActiveComposer { isFocused = composer.isFocused } }
        .onDisappear {
            composerIsVisible = false
            isFocused = false
            if let conversationID { composer.deactivate(conversationID: conversationID, ownerID: composerOwnerID) }
        }
    }

    private func activate(renewingOwnership: Bool = false) {
        guard composerIsVisible, presentationActive, let conversationID, !store.isRecovering,
              store.state.selectedConversationID == conversationID else { return }
        let ownerID = composerOwnerID
        if renewingOwnership || presentationLease == nil {
            presentationLease = composer.presentationLease(conversationID: conversationID, ownerID: ownerID)
        }
        guard let presentationLease else { return }
        composer.activate(conversationID: conversationID, ownerID: ownerID, lease: presentationLease) { [weak store] submission in
            guard let store, !store.isRecovering, !store.isGenerating(conversationID: conversationID),
                  store.state.selectedConversationID == conversationID,
                  store.chatComposer.isActive(conversationID: conversationID, ownerID: ownerID),
                  store.state.conversations.contains(where: { $0.id == conversationID }),
                  submission.conversationID == conversationID else { return false }
            let text = submission.text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
                guard store.validateGenerationConnection(conversationID: conversationID), store.recoverHelperGenerationVariables() else { return false }
            }
            store.chatComposer.setFocused(false)
            Task {
                defer {
                    store.chatComposer.setSending(store.isGenerating(conversationID: conversationID), conversationID: conversationID)
                    store.chatComposer.finishSubmission(submission)
                }
                await store.submit(text, conversationID: conversationID, onAccepted: {
                    store.chatComposer.acceptSubmission(submission)
                })
            }
            return true
        }
        composer.setSending(store.isGenerating(conversationID: conversationID), conversationID: conversationID)
        isFocused = composer.isFocused
        publishLayout()
    }

    private func send() {
        guard isActiveComposer, canSend else { return }
        if composer.send() {
            isFocused = false
            composer.setFocused(false)
        }
    }

    private func publishLayout() {
        guard isActiveComposer else { return }
        composer.updateLayout(input: inputRect, form: formRect, sendButton: sendButtonRect)
    }
}

/// SwiftUI's global space belongs to its hosting hierarchy. WebKit consumes
/// UIWindow coordinates, so read the actual native view conversion instead of
/// assuming those origins coincide inside navigation/presentation containers.
private struct ChatComposerGeometryReader: View {
    let onChange: (CGRect) -> Void

    var body: some View {
        GeometryReader { geometry in
            ChatComposerGeometryProbe(layoutFrame: geometry.frame(in: .global), onChange: onChange)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ChatComposerGeometryProbe: UIViewRepresentable {
    let layoutFrame: CGRect
    let onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.onChange = onChange
        // The SwiftUI frame is an invalidation token only; never bridge it as
        // window geometry. Origin-only changes still schedule a native read.
        view.layoutFrame = layoutFrame
        view.scheduleRead()
    }
    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.onChange = nil
    }

    final class Probe: UIView {
        var onChange: ((CGRect) -> Void)?
        var layoutFrame: CGRect = .zero
        private var readPending = false
        private var lastFrame: CGRect?

        override func layoutSubviews() { super.layoutSubviews(); scheduleRead() }
        override func didMoveToWindow() { super.didMoveToWindow(); scheduleRead() }

        func scheduleRead() {
            guard !readPending else { return }
            readPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readPending = false
                guard let window = self.window, let onChange = self.onChange else { return }
                let frame = self.convert(self.bounds, to: window)
                guard frame != self.lastFrame else { return }
                self.lastFrame = frame
                onChange(frame)
            }
        }
    }
}

private enum ChatSheet: Identifiable {
    case regex(UUID), worldBook(UUID), scripts(UUID, UUID), persona, variables(UUID), pinned(UUID), draftNotebook(UUID), readAloud(UUID), generationLogs(UUID)
    var id: String {
        switch self {
        case let .regex(id): "regex:\(id)"
        case let .worldBook(id): "world:\(id)"
        case let .scripts(card, chat): "scripts:\(card):\(chat)"
        case .persona: "persona"
        case let .variables(id): "variables:\(id)"
        case let .pinned(id): "pinned:\(id)"
        case let .draftNotebook(id): "draftNotebook:\(id)"
        case let .readAloud(id): "readAloud:\(id)"
        case let .generationLogs(id): "generationLogs:\(id)"
        }
    }
}

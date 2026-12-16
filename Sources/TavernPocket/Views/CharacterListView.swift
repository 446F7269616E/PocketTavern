import SwiftUI
import UIKit

struct CharacterListView: View {
    let openChatSetup: () -> Void
    private static let rowInsets = EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
    @Environment(AppStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedConversationID: UUID?
    @State private var listSelectionID: UUID?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var search = ""
    @State private var isSearchPresented = false
    @State private var isNewChatPresented = false
    @State private var isImportPresented = false
    @State private var deletion: ChatDeletionRequest?
    @State private var renamingID: UUID?
    @State private var renamedTitle = ""
    #if !POCKET_TAVERN_APP_STORE
    @AppStorage(AppLaunchPreferences.alwaysShowChatSetupKey) private var alwaysShowChatSetup = false
    #endif

    private var showsCompletedSetup: Bool {
        #if POCKET_TAVERN_APP_STORE
        false
        #else
        store.isDeveloperMode && alwaysShowChatSetup
        #endif
    }

    private var canOpenNewChat: Bool {
        !store.state.characters.isEmpty || store.isAdvancedDeveloperMode
            || (store.isDeveloperMode && !store.state.characterDrafts.isEmpty)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
            conversationList
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            conversationDetail
        }
        .navigationSplitViewStyle(.automatic)
        .focusedValue(\.newChatPresentation, canOpenNewChat ? $isNewChatPresented : nil)
        .focusedValue(\.importChatCardPresentation, $isImportPresented)
        .modifier(ResourceFileImporter(isPresented: $isImportPresented, kind: .characters))
        .sheet(isPresented: $isNewChatPresented) {
            NewChatSheet { id in
                isNewChatPresented = false
                openConversation(id)
            }
        }
        .modifier(ChatDeletionConfirmation(request: $deletion) { store.deleteConversation(id: $0) })
        .alert(String(localized: "重命名聊天"), isPresented: renameBinding, presenting: renamingID) { id in
            TextField(String(localized: "聊天名称"), text: $renamedTitle)
            Button(String(localized: "保存")) {
                store.renameConversation(id: id, title: renamedTitle)
                renamingID = nil
            }
            .disabled(renamedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "取消"), role: .cancel) { renamingID = nil }
        } message: { _ in
            Text(String(localized: "名称会显示在聊天列表中。"))
        }
        .onChange(of: horizontalSizeClass) { _, sizeClass in
            if sizeClass == .regular {
                listSelectionID = selectedConversationID
            }
        }
        .onChange(of: isNewChatPresented) { _, presented in if presented { closeSearch() } }
        .onChange(of: isImportPresented) { _, presented in if presented { closeSearch() } }
        .onDisappear { closeSearch() }
        .onChange(of: store.state.conversations.map(\.id)) { _, ids in
            if let selectedConversationID, !ids.contains(selectedConversationID) {
                clearSelection(deletedID: selectedConversationID)
            }
        }
    }

    private var conversationList: some View {
        let visibleRows = rows
        let setup = ChatSetupProgress(state: store.state)
        let setupTitle = String(localized: "聊天入门")
        let nextStep = setup.remaining.first?.title
        let showsSetup = store.isLoaded && (nextStep != nil || showsCompletedSetup)
            && (search.isEmpty || setupTitle.localizedStandardContains(search)
                || nextStep?.localizedStandardContains(search) == true)
        return List(selection: conversationSelection) {
                if showsSetup {
                    Button {
                        closeSearch()
                        openChatSetup()
                    } label: {
                        ChatRowContent(title: setupTitle, subtitle: setup.summary, preview: nextStep ?? "",
                                       avatar: FirstLaunchCharacters.guideAvatar, avatarName: setupTitle, isPinned: true) {
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(Self.rowInsets)
                }
                ForEach(visibleRows) { row in
                    NavigationLink(value: row.id) {
                        ChatConversationRow(row: row)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(Self.rowInsets)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        // Requesting confirmation must not trigger List's
                        // optimistic destructive-row removal animation.
                        conversationDeleteButton(for: row).tint(.red)
                        conversationRenameButton(for: row).tint(.gray)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        conversationPinButton(for: row).tint(.orange)
                    }
                    .contextMenu {
                        conversationRenameButton(for: row)
                        conversationPinButton(for: row)
                        conversationDeleteButton(for: row, role: .destructive)
                    }
                    .accessibilityHint(String(localized: "打开此聊天"))
                }
            }
            .listStyle(.plain)
            .overlay {
                if visibleRows.isEmpty && !showsSetup {
                    if search.isEmpty {
                        ContentUnavailableView {
                            Label(String(localized: "还没有聊天"), systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text(store.state.characters.isEmpty ? String(localized: "导入角色卡后，即可开始聊天。") : String(localized: "选择一个角色，开始新的聊天。"))
                        } actions: {
                            if !canOpenNewChat {
                                Button(String(localized: "导入角色卡"), systemImage: "square.and.arrow.down") { isImportPresented = true }
                                    .buttonStyle(.borderedProminent).controlSize(.regular)
                            } else {
                                Button(String(localized: "新建聊天"), systemImage: "plus.bubble") { isNewChatPresented = true }
                                    .buttonStyle(.borderedProminent).controlSize(.regular)
                            }
                        }
                    } else { ContentUnavailableView.search(text: search) }
                }
            }
            .navigationTitle(String(localized: "聊天"))
            .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .automatic)
            .modifier(CollapsibleSearchPresentation(isPresented: $isSearchPresented, hasQuery: !search.isEmpty))
            .searchable(text: $search, isPresented: $isSearchPresented, placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "搜索聊天、角色或最近消息"))
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "导入角色卡"), systemImage: "square.and.arrow.down") { isImportPresented = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "新建聊天"), systemImage: "square.and.pencil") { isNewChatPresented = true }
                        .disabled(!canOpenNewChat)
                }
            }
    }

    @ViewBuilder private var conversationDetail: some View {
        if let id = selectedConversationID, store.state.conversations.contains(where: { $0.id == id }) {
            // This detail remains in the same split hierarchy while the system
            // collapses or expands columns. Only a different chat changes its ID.
            ChatView(conversationID: id, onConversationDeleted: { clearSelection(deletedID: id) },
                     onConversationSelected: { openConversation($0) })
                .id(id)
                .environment(\.chatBranchNavigation, { branchID in openConversation(branchID) })
        } else if store.chatConversations.isEmpty {
            ContentUnavailableView(String(localized: "还没有聊天"), systemImage: "bubble.left.and.bubble.right",
                                   description: Text(String(localized: "新建的聊天会显示在这里。")))
        } else {
            ContentUnavailableView {
                Label(String(localized: "选择一个聊天"), systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text(String(localized: "从列表中选择聊天，或新建聊天开始。"))
            } actions: {
                Button(String(localized: "新建聊天"), systemImage: "plus.bubble") { isNewChatPresented = true }
                    .buttonStyle(.borderedProminent).controlSize(.regular)
                    .disabled(!canOpenNewChat)
            }
        }
    }

    private var conversationSelection: Binding<UUID?> {
        Binding(get: { listSelectionID }, set: { id in
            listSelectionID = id
            if let id {
                openConversation(id)
            }
            // Accept List's nil selection without feeding a column change back
            // into NavigationSplitView during swipe/search reconciliation. The
            // retained detail and its draft have their own stable identity.
        })
    }

    private func openConversation(_ id: UUID) {
        guard store.state.conversations.contains(where: { $0.id == id }) else { return }
        closeSearch()
        store.selectConversation(id)
        selectedConversationID = id
        listSelectionID = id
        preferredCompactColumn = .detail
    }

    private func clearSelection(deletedID: UUID) {
        if listSelectionID == deletedID { listSelectionID = nil }
        // A delayed callback from an old detail cannot clear a newly selected chat.
        guard selectedConversationID == deletedID else { return }
        selectedConversationID = nil
        preferredCompactColumn = .sidebar
        columnVisibility = .all
    }

    private func closeSearch() {
        isSearchPresented = false
        search = ""
    }

    private var rows: [ChatListRow] {
        let characters = Dictionary(store.state.characters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return store.chatConversations.map { conversation in
            ChatListRow(conversation: conversation, character: conversation.characterID.flatMap { characters[$0] })
        }.filter { row in
            search.isEmpty || row.title.localizedStandardContains(search) ||
                row.character?.name.localizedStandardContains(search) == true || row.preview.localizedStandardContains(search)
        }
    }

    private func conversationRenameButton(for row: ChatListRow) -> some View {
        Button(String(localized: "重命名"), systemImage: "pencil") {
            renamedTitle = row.conversation.title
            renamingID = row.id
        }
    }

    private func conversationPinButton(for row: ChatListRow) -> some View {
        let pinned = row.conversation.isPinned
        return Button(pinned ? String(localized: "取消置顶") : String(localized: "置顶"),
                      systemImage: pinned ? "pin.slash" : "pin") {
            store.setConversationPinned(id: row.id, pinned: !pinned)
        }
    }

    private func conversationDeleteButton(for row: ChatListRow, role: ButtonRole? = nil) -> some View {
        Button(String(localized: "移到回收站"), systemImage: "trash", role: role) {
            deletion = .init(id: row.id, title: row.title, characterName: row.character?.name,
                             messageCount: row.conversation.messages.count)
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renamingID != nil }, set: { if !$0 { renamingID = nil } })
    }
}

private struct ChatListRow: Identifiable {
    let conversation: Conversation
    let character: ImportedCharacter?
    var id: UUID { conversation.id }
    var title: String { conversation.title.nonEmpty ?? character?.name ?? String(localized: "未命名聊天") }
    var characterName: String { character?.name ?? (conversation.characterID == nil ? String(localized: "独立聊天") : String(localized: "角色卡已移除")) }

    var preview: String {
        guard let preview = conversation.listPreview else {
            return conversation.messages.isEmpty ? String(localized: "开始聊天") : String(localized: "消息")
        }
        let summary = switch preview.body {
        case .text(let text): text
        case .reasoning: String(localized: "思考过程")
        case .variables: String(localized: "变量记录")
        case .html: String(localized: "HTML 消息")
        case .message: String(localized: "消息")
        case .empty: String(localized: "开始聊天")
        }
        return (preview.isUser ? String(localized: "你：") : "") + summary
    }
}

private struct ChatConversationRow: View {
    @Environment(AppStore.self) private var store
    let row: ChatListRow

    var body: some View {
        ChatRowContent(title: row.title, subtitle: row.characterName, preview: row.preview,
                       avatar: row.character?.avatarData, avatarName: row.character?.name ?? row.title,
                       isPinned: row.conversation.isPinned,
                       isCached: store.conversationSessionCache.hasCachedContent(conversationID: row.id)) {
            VStack(alignment: .trailing, spacing: 4) {
                timestamp.font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Spacer(minLength: 20)
                if let bytes = store.conversationStorageBytes[row.id] {
                    Text(bytes, format: .byteCount(style: .file))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                        .accessibilityLabel(String(localized: "聊天占用空间：\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"))
                }
            }
            .frame(minWidth: 42, alignment: .trailing)
        }
        .overlay(alignment: .trailing) {
            HStack(spacing: 6) {
                if store.isGenerating(conversationID: row.id) {
                    ProgressView().controlSize(.mini).accessibilityLabel(String(localized: "正在生成回复"))
                        .frame(width: 18, height: 18)
                }
                if row.conversation.hasUnreadAssistantReplies {
                    ChatRowStatusDot(color: .red, label: String(localized: "未读模型回复"))
                }
            }
            .frame(height: 18)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var timestamp: some View {
        if Calendar.autoupdatingCurrent.isDateInToday(row.conversation.updatedAt) {
            Text(row.conversation.updatedAt, format: .dateTime.hour().minute())
        } else {
            Text(row.conversation.updatedAt, format: .dateTime.month(.abbreviated).day())
        }
    }
}

private struct ChatRowContent<Trailing: View>: View {
    let title: String
    let subtitle: String
    let preview: String
    let avatar: Data?
    let avatarName: String
    let isPinned: Bool
    var isCached = false
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            CharacterAvatar(data: avatar, name: avatarName, size: 56)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                            .accessibilityLabel(String(localized: "已置顶"))
                    }
                    if isCached { ChatRowStatusDot(color: .blue, label: String(localized: "已缓存")) }
                    Spacer(minLength: 0)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !preview.isEmpty {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ChatRowStatusDot: View {
    let color: Color
    let label: String

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .accessibilityElement()
            .accessibilityLabel(label)
    }
}

private struct NewChatSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var isSearchPresented = false
    @State private var deletion: CardDeletion?
    @State private var draftDeletion: CharacterCardAuthoringSession?
    @State private var editing: CharacterCardAuthoringTarget?
    @State private var errorMessage: String?
    let onCreated: (UUID) -> Void

    var body: some View {
        let characters = matchingCards(store.state.characters)
        let drafts = store.isDeveloperMode ? matchingCards(store.state.characterDrafts) : []
        let counts = store.state.conversations.reduce(into: [UUID: Int]()) { counts, chat in
            if let id = chat.characterID { counts[id, default: 0] += 1 }
        }
        NavigationStack {
            List {
                if characters.isEmpty && drafts.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView(String(localized: "没有角色卡"), systemImage: "person.crop.rectangle.stack")
                    } else { LibraryEmptyStateView(title: String(localized: "没有匹配的角色卡"), systemImage: "magnifyingglass", description: String(localized: "试试其他关键词。")) }
                }
                if store.isDeveloperMode && (!drafts.isEmpty || store.isAdvancedDeveloperMode) {
                    draftSection(drafts)
                }
                Section(store.isDeveloperMode ? String(localized: "可聊天") : String(localized: "角色卡")) {
                    ForEach(characters) { character in
                        Button {
                            guard let id = store.createChat(characterID: character.id) else { return }
                            onCreated(id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                CharacterAvatar(data: character.avatarData, name: character.name, size: 46)
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(character.name).foregroundStyle(.primary)
                                        if store.isDeveloperMode && CharacterCardAuthoringContent(card: character).isFavorite {
                                            Image(systemName: "star.fill")
                                                .font(.caption2).foregroundStyle(.tint)
                                                .accessibilityLabel(String(localized: "已收藏"))
                                        }
                                    }
                                    Text(String(localized: "\(counts[character.id, default: 0]) 个聊天"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.bubble").foregroundStyle(.tint)
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            deleteCharacterButton(character, chatCount: counts[character.id, default: 0]).tint(.red)
                            if store.isDeveloperMode {
                                editButton(for: character)
                            }
                        }
                        .contextMenu {
                            if store.isDeveloperMode {
                                editButton(for: character)
                            }
                            deleteCharacterButton(character, chatCount: counts[character.id, default: 0], role: .destructive)
                        }
                        .accessibilityHint(String(localized: "新建与这个角色的聊天"))
                    }
                }
            }
            .navigationTitle(String(localized: "新建聊天"))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(CollapsibleSearchPresentation(isPresented: $isSearchPresented, hasQuery: !search.isEmpty))
            .searchable(text: $search, isPresented: $isSearchPresented,
                        placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "搜索角色卡"))
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: isSearchPresented) { if !isSearchPresented { search = "" } }
            .onChange(of: store.isDeveloperMode) { _, enabled in
                if !enabled {
                    editing = nil
                    draftDeletion = nil
                }
            }
            .navigationDestination(item: $editing) { target in CharacterCardEditor(target: target) }
            .toolbar {
                if store.isAdvancedDeveloperMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(String(localized: "新建角色草稿"), systemImage: "square.and.pencil", action: createDraft)
                            .labelStyle(.iconOnly)
                            .disabled(store.isRecovering)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } }
            }
            .confirmationDialog(String(localized: "将角色卡及其聊天移到回收站？"), isPresented: deletionBinding, presenting: deletion) { item in
                Button(String(localized: "移到回收站"), role: .destructive) { store.deleteCharacter(id: item.id) }
            } message: { item in
                Text(String(localized: "角色卡“\(item.name)”及其 \(item.chatCount) 个聊天将移到回收站。"))
            }
            .confirmationDialog(String(localized: "将角色草稿移到回收站？"), isPresented: draftDeletionBinding,
                                titleVisibility: .visible, presenting: draftDeletion) { session in
                Button(String(localized: "移到回收站"), role: .destructive) {
                    do { try store.deleteCharacterDraft(session) }
                    catch { errorMessage = error.localizedDescription }
                }
            } message: { session in Text(session.expected.authoringDisplayName) }
            .modifier(DeveloperAuthoringError(message: $errorMessage))
        }
    }

    private func draftSection(_ drafts: [ImportedCharacter]) -> some View {
        Section(String(localized: "编辑中")) {
            ForEach(drafts) { draft in
                Button {
                    openDraft(draft.id)
                } label: {
                    HStack(spacing: 12) {
                        CharacterAvatar(data: draft.avatarData, name: draft.authoringDisplayName, size: 46)
                            .clipShape(Circle())
                        Text(draft.authoringDisplayName).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "pencil").foregroundStyle(.tint)
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    deleteDraftButton(draft.id).tint(.red)
                }
                .contextMenu {
                    Button(String(localized: "编辑草稿"), systemImage: "pencil") { openDraft(draft.id) }
                        .disabled(store.isRecovering)
                    deleteDraftButton(draft.id, role: .destructive)
                }
            }
            if search.isEmpty && drafts.isEmpty && store.isAdvancedDeveloperMode {
                Button(String(localized: "新建角色草稿"), systemImage: "square.and.pencil", action: createDraft)
                    .disabled(store.isRecovering)
            }
        }
    }

    private func editButton(for character: ImportedCharacter) -> some View {
        Button(String(localized: "编辑角色卡"), systemImage: "pencil") {
            if store.isDeveloperMode { editing = .init(id: character.id, location: .library) }
        }
        .disabled(store.isRecovering)
    }

    private func openDraft(_ id: UUID) {
        if store.isDeveloperMode, !store.isRecovering { editing = .init(id: id, location: .draft) }
    }

    private func deleteCharacterButton(_ character: ImportedCharacter, chatCount: Int, role: ButtonRole? = nil) -> some View {
        Button(String(localized: "移到回收站"), systemImage: "trash", role: role) {
            deletion = .init(id: character.id, name: character.name, chatCount: chatCount)
        }
    }

    private func deleteDraftButton(_ id: UUID, role: ButtonRole? = nil) -> some View {
        Button(String(localized: "移到回收站"), systemImage: "trash", role: role) {
            do { draftDeletion = try store.characterAuthoringSession(for: .init(id: id, location: .draft)) }
            catch { errorMessage = error.localizedDescription }
        }
        .disabled(store.isRecovering)
    }

    private func matchingCards(_ cards: [ImportedCharacter]) -> [ImportedCharacter] {
        cards.filter { search.isEmpty || $0.authoringDisplayName.localizedStandardContains(search) }
            .sorted {
                if store.isDeveloperMode {
                    let first = CharacterCardAuthoringContent(card: $0).isFavorite
                    let second = CharacterCardAuthoringContent(card: $1).isFavorite
                    if first != second { return first }
                }
                return $0.authoringDisplayName.localizedStandardCompare($1.authoringDisplayName) == .orderedAscending
            }
    }

    private func createDraft() {
        do {
            let target = try store.createCharacterDraft()
            isSearchPresented = false
            search = ""
            editing = target
        } catch { errorMessage = error.localizedDescription }
    }

    private var draftDeletionBinding: Binding<Bool> {
        Binding(get: { draftDeletion != nil }, set: { if !$0 { draftDeletion = nil } })
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })
    }
}

private struct CardDeletion {
    let id: UUID
    let name: String
    let chatCount: Int
}

struct CurrentPresetMenu: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Menu {
            Button { store.selectPreset(nil) } label: {
                SelectionMenuLabel(title: String(localized: "默认提示词"), isSelected: store.selectedPresetID == nil)
            }
            ForEach(store.state.presets) { preset in
                Button { store.selectPreset(preset.id) } label: {
                    SelectionMenuLabel(title: preset.name, isSelected: store.selectedPresetID == preset.id)
                }
            }
        } label: {
            Label(store.selectedPreset?.name ?? String(localized: "默认提示词"), systemImage: "slider.horizontal.3")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityLabel(String(localized: "当前预设：\(store.selectedPreset?.name ?? String(localized: "默认提示词"))，切换预设"))
    }
}

struct CharacterAvatar: View {
    @Environment(AppStore.self) private var store
    let data: Data?
    let name: String
    var size: CGFloat = 40
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?

    private struct Request: Hashable { let data: Data?; let pixelSize: Int }

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [store.theme.accent.opacity(0.25), store.theme.accent.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1))).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.tint)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28))
        .accessibilityHidden(true)
        .task(id: Request(data: data, pixelSize: Int(size * displayScale))) {
            guard let data else { thumbnail = nil; return }
            let pixels = Int(size * displayScale)
            let result = await AvatarThumbnailStore.shared.thumbnail(data: data, pixelSize: pixels)
            guard !Task.isCancelled else { return }
            thumbnail = result.flatMap(UIImage.init(data:))
        }
    }
}

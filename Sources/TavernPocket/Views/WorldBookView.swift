import SwiftUI

struct WorldBookView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID
    @State private var editor: EmbeddedBookEditor?
    @State private var authoringError: String?

    private struct EmbeddedBookEditor: Identifiable {
        let id = UUID()
        let session: CharacterCardAuthoringSession
        let content: CharacterCardAuthoringContent
    }

    var body: some View {
        NavigationStack {
            List {
                if let character {
                    let entries = character.worldBookEntries
                    if entries.isEmpty {
                        Section {
                            Text(String(localized: "这张角色卡没有内嵌世界书。"))
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    if !entries.isEmpty {
                        Section(String(localized: "角色世界书 · \(entries.count) 条")) {
                            ForEach(entries) { entry in
                                WorldBookEntryRow(
                                    characterID: characterID,
                                    entry: entry,
                                    isEnabled: Binding(
                                        get: { character.worldBookEntryOverrides[entry.id] ?? entry.enabled },
                                        set: { store.setWorldBookEntryEnabled(characterID: characterID, entryID: entry.id, enabled: $0) }
                                    ),
                                    mode: Binding(
                                        get: { character.worldBookEntryModeOverrides[entry.id] ?? entry.activationMode },
                                        set: { store.setWorldBookEntryMode(characterID: characterID, entryID: entry.id, mode: $0) }
                                    )
                                )
                            }
                        }
                    }
                }
                if character == nil {
                    ContentUnavailableView(String(localized: "角色卡已不存在"), systemImage: "person.crop.rectangle")
                }
                if store.isDeveloperMode {
                    Section {
                        if let character, store.isAdvancedDeveloperMode || CharacterCardAuthoringContent(card: character).embeddedWorldBook != nil {
                            Button(String(localized: "编辑角色世界书"), systemImage: "pencil") { openEmbeddedEditor() }
                                .disabled(store.isRecovering)
                        }
                        NavigationLink {
                            DeveloperWorldBookLibraryView()
                        } label: {
                            Label(String(localized: "世界书库"), systemImage: "books.vertical")
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "世界书"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } }
            }
            .sheet(item: $editor) { route in
                WorldBookEditor(raw: route.content.embeddedWorldBook ?? WorldBookEditingFormat.character.emptyBook,
                                format: .character, requiresAdvancedMode: route.content.embeddedWorldBook == nil) { raw in
                    var content = route.content
                    content.embeddedWorldBook = raw
                    _ = try store.saveCharacterAuthoring(route.session, content: content)
                }
            }
            .modifier(DeveloperAuthoringError(message: $authoringError))
        }
    }

    private func openEmbeddedEditor() {
        do {
            let session = try store.characterAuthoringSession(for: .init(id: characterID, location: .library))
            editor = .init(session: session, content: .init(card: session.expected))
        } catch { authoringError = error.localizedDescription }
    }

    private var character: ImportedCharacter? {
        store.state.characters.first { $0.id == characterID }
    }
}

private struct WorldBookEntryRow: View {
    @Environment(AppStore.self) private var store
    let characterID: UUID
    let entry: WorldBookEntry
    @Binding var isEnabled: Bool
    @Binding var mode: WorldBookActivationMode
    @State private var vectorAvailability: String?
    @State private var selectedContent: ItemContent?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Button {
                    selectedContent = store.itemContent(.worldBookEntry(characterID: characterID, entryID: entry.id), title: entry.name)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).font(.body.weight(.medium)).foregroundStyle(Color.primary)
                        Text(mode == .constant ? String(localized: "始终加入提示词") : entry.keys.isEmpty ? String(localized: "未设置触发词") : entry.keys.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Color.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint(String(localized: "查看世界书条目内容"))
                Toggle(entry.name, isOn: $isEnabled).labelsHidden()
            }
            Picker(String(localized: "发送模式"), selection: $mode) {
                ForEach(WorldBookActivationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!isEnabled)
            if mode == .vectorized, let vectorAvailability {
                Text(vectorAvailability)
                    .font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .padding(.vertical, 4)
        .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
        .task(id: mode) {
            guard mode == .vectorized else { return }
            vectorAvailability = await NativeWorldInfoRetriever.shared.availability(for: entry.content)
        }
    }
}

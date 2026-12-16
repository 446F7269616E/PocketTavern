import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var isImporterPresented = false
    @State private var exportItem: ExportItem?

    var body: some View {
        NavigationStack {
            List {
                Section(String(localized: "导入")) {
                    Button(String(localized: "导入 SillyTavern 文件"), systemImage: "square.and.arrow.down") {
                        isImporterPresented = true
                    }
                    Text(String(localized: "支持 settings.json、预设、世界书、JSON 角色卡以及含 chara/ccv3 的 PNG 角色卡。"))
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                    if let settings = store.state.importedSettings {
                        Button(String(localized: "导出已导入的设置"), systemImage: "square.and.arrow.up") {
                            export(name: "settings", raw: settings.raw)
                        }
                    }
                }

                Section(String(localized: "角色卡")) {
                    if store.state.characters.isEmpty { empty(String(localized: "尚未导入角色卡")) }
                    ForEach(store.state.characters) { character in
                        Button {
                            store.selectCharacter(character.id)
                        } label: {
                            HStack(spacing: 12) {
                                SelectionIndicator(isSelected: store.selectedCharacterID == character.id)
                                VStack(alignment: .leading) {
                                    Text(character.name).foregroundStyle(Color.primary)
                                    Text(character.source.title).font(.caption).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                            }
                        }
                        .selectionRowHighlight(isSelected: store.selectedCharacterID == character.id)
                        .contextMenu {
                            Button(String(localized: "导出原始 JSON"), systemImage: "square.and.arrow.up") {
                                export(name: character.name, raw: character.raw)
                            }
                        }
                    }
                }

                Section(String(localized: "预设")) {
                    if store.state.presets.isEmpty { empty(String(localized: "尚未导入预设")) }
                    Button { store.selectPreset(nil) } label: {
                        HStack(spacing: 12) {
                            SelectionIndicator(isSelected: store.selectedPresetID == nil)
                            Text(String(localized: "不使用预设")).foregroundStyle(Color.primary)
                        }
                    }
                    .selectionRowHighlight(isSelected: store.selectedPresetID == nil)
                    ForEach(store.state.presets) { preset in
                        Button {
                            store.selectPreset(preset.id)
                        } label: {
                            HStack(spacing: 12) {
                                SelectionIndicator(isSelected: store.selectedPresetID == preset.id)
                                VStack(alignment: .leading) {
                                    Text(preset.name).foregroundStyle(Color.primary)
                                    Text(preset.apiFamily).font(.caption).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                            }
                        }
                        .selectionRowHighlight(isSelected: store.selectedPresetID == preset.id)
                        .contextMenu {
                            Button(String(localized: "导出原始 JSON"), systemImage: "square.and.arrow.up") {
                                export(name: preset.name, raw: preset.raw)
                            }
                        }
                    }
                }

                Section(String(localized: "世界书（仅导入与使用）")) {
                    if store.state.worldBooks.isEmpty { empty(String(localized: "尚未导入世界书")) }
                    ForEach(store.state.worldBooks) { book in
                        Button { store.toggleWorldBook(book) } label: {
                            HStack(spacing: 12) {
                                SelectionIndicator(isSelected: store.state.selectedWorldBookIDs.contains(book.id))
                                VStack(alignment: .leading) {
                                    Text(book.name).foregroundStyle(Color.primary)
                                    Text(String(localized: "\(book.entryCount) 条目")).font(.caption).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                            }
                        }
                        .selectionRowHighlight(isSelected: store.state.selectedWorldBookIDs.contains(book.id))
                        .contextMenu {
                            Button(String(localized: "导出原始 JSON"), systemImage: "square.and.arrow.up") {
                                export(name: book.name, raw: book.raw)
                            }
                        }
                    }
                }

            }
            .navigationTitle(String(localized: "资料库"))
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.json, .png],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls): urls.forEach { store.importDocument(at: $0) }
            case let .failure(error): store.statusMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: Binding(
                get: { exportItem != nil },
                set: { if !$0 { exportItem = nil } }
            ),
            document: exportItem.map { TavernJSONDocument(contents: $0.contents) },
            contentType: .json,
            defaultFilename: exportItem?.fileName
        ) { result in
            if case let .failure(error) = result {
                store.statusMessage = error.localizedDescription
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.secondary)
    }

    private func export(name: String, raw: JSONValue) {
        do {
            exportItem = ExportItem(fileName: safeFileName(name), contents: try raw.prettyPrintedData())
        } catch {
            store.statusMessage = String(localized: "无法导出 JSON：\(error.localizedDescription)")
        }
    }

    private func safeFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "sillytavern-export" : cleaned
    }
}

private struct ExportItem: Identifiable {
    let id = UUID()
    let fileName: String
    let contents: Data
}

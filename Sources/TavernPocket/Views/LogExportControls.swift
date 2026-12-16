import SwiftUI
import UniformTypeIdentifiers

private struct LogDocument: FileDocument {
    static let readableContentTypes = [UTType.json]
    let payload: LogExport

    init(_ payload: LogExport) { self.payload = payload }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try payload.data())
    }
}

struct LogExportSelection {
    var selecting = false
    var ids: Set<UUID> = []
    var export: LogExport?

    mutating func end() {
        selecting = false
        ids.removeAll()
    }
}

struct LogSelectionRow<Content: View>: View {
    @Binding var selection: LogExportSelection
    let id: UUID
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button {
            if !selection.ids.insert(id).inserted { selection.ids.remove(id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selection.ids.contains(id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selection.ids.contains(id) ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection.ids.contains(id) ? .isSelected : [])
    }
}

extension View {
    func logExport(_ selection: Binding<LogExportSelection>, visible: Set<UUID> = [],
                   makeExport: ((Set<UUID>) -> LogExport)? = nil) -> some View {
        modifier(LogExportControls(selection: selection, visible: visible, makeExport: makeExport))
    }
}

private struct LogExportControls: ViewModifier {
    @Binding var selection: LogExportSelection
    let visible: Set<UUID>
    let makeExport: ((Set<UUID>) -> LogExport)?
    @State private var failure: String?

    func body(content: Content) -> some View {
        let selected = selection.ids.intersection(visible)
        content
            .toolbar {
                if let makeExport, !visible.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        if selection.selecting {
                            Button(String(localized: "取消")) { selection.end() }
                        } else {
                            Button(String(localized: "选择")) { selection.selecting = true }
                        }
                    }
                    if selection.selecting {
                        ToolbarItemGroup(placement: .bottomBar) {
                            Button(selected == visible ? String(localized: "取消全选") : String(localized: "全选")) {
                                selection.ids = selected == visible ? [] : visible
                            }
                            Spacer()
                            Button(String(localized: "导出日志（\(selected.count)）"), systemImage: "square.and.arrow.up") {
                                selection.export = makeExport(selected)
                            }
                            .disabled(selected.isEmpty)
                        }
                    }
                }
            }
            .onChange(of: visible) {
                selection.ids.formIntersection(visible)
                if visible.isEmpty { selection.end() }
            }
            .fileExporter(isPresented: Binding(get: { selection.export != nil }, set: {
                if !$0 { selection.export = nil }
            }), document: selection.export.map(LogDocument.init), contentType: .json,
                          defaultFilename: "PocketTavern-Logs-\(Int(Date.now.timeIntervalSince1970))") { result in
                switch result {
                case .success: selection.end()
                case .failure(let error): failure = error.localizedDescription
                }
            }
            .alert(String(localized: "导出失败"), isPresented: Binding(get: { failure != nil }, set: {
                if !$0 { failure = nil }
            })) { Button(String(localized: "好")) { failure = nil } } message: { Text(failure ?? "") }
    }
}

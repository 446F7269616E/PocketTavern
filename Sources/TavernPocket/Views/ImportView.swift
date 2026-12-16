import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let kind: ImportKind
    @State private var isFilePickerPresented = false

    init(initialKind: ImportKind = .automatic) {
        kind = initialKind
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { isFilePickerPresented = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: kind.symbol)
                                .font(.title3).foregroundStyle(store.theme.accent)
                                .frame(width: 28)
                            Text(String(localized: "从文件添加")).foregroundStyle(Color.primary)
                            Spacer(minLength: 12)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold)).foregroundStyle(Color.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(kind == .automatic ? String(localized: "添加文件") : String(localized: "添加\(kind.title)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "取消")) { dismiss() } } }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.medium, .large] : [.height(220), .medium])
        .presentationDragIndicator(.visible)
        .modifier(ResourceFileImporter(isPresented: $isFilePickerPresented, kind: kind, onImported: { dismiss() }))
    }
}

struct ResourceFileImporter: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var isPresented: Bool
    let kind: ImportKind
    var onImported: () -> Void = {}

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: allowedContentTypes, allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                store.importDocuments(at: urls, kind: kind)
                onImported()
            case let .failure(error): store.statusMessage = error.localizedDescription
            }
        }
    }

    private var allowedContentTypes: [UTType] {
        switch kind {
        case .characters, .personas: [.json, .png]
        case .presets, .worldBooks, .themes: [.json]
        case .plugins: AppEdition.allowsAuthorCode ? [.json, .javaScript, .zip] : [.json]
        case .automatic: AppEdition.allowsAuthorCode ? [.json, .png, .javaScript, .zip] : [.json, .png]
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

/// FileDocument wrapper for raw SillyTavern JSON.
///
/// The caller serializes the preserved JSON tree before constructing this value.
/// This lets FileDocument perform its nonisolated write callback without touching
/// app state, while still preserving unimplemented SillyTavern fields verbatim.
struct TavernJSONDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    private let contents: Data

    init(contents: Data) {
        self.contents = contents
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        contents = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: contents)
    }
}

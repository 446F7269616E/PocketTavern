import Foundation

/// Captures public variable scopes without exposing credentials or live store objects.
@MainActor enum PromptTemplateVariables {
    static func snapshot(store: AppStore, conversation: Conversation) -> JSONValue {
        snapshot(store: store, conversation: conversation, preset: store.preset(for: conversation.id))
    }

    static func snapshot(store: AppStore, conversation: Conversation, preset: ImportedPreset?) -> JSONValue {
        let importedGlobal = store.state.importedSettings?.raw.value(at: ["extension_settings", "variables", "global"])?.objectValue ?? [:]
        let character = store.state.characters.first { $0.id == conversation.characterID }
        return .object([
            "global": .object(store.state.helperVariables["global"] ?? importedGlobal),
            "local": .object(conversation.variables),
            "character": .object(character.map { store.state.helperVariables["character:\($0.id.uuidString)"] ?? HelperImportedVariables.read(from: $0.data, legacyCharacter: true) ?? [:] } ?? [:]),
            "preset": .object(preset.map { store.state.helperVariables["preset:\($0.id.uuidString)"] ?? HelperImportedVariables.read(from: $0.raw) ?? [:] } ?? [:]),
            "messages": .array(conversation.messages.map { message in
                .object(["role": .string(message.role.rawValue), "data": .object(message.helperData ?? [:]),
                         "hasData": .bool(message.helperData != nil),
                         "swipes": .array(message.helperVariantValues.map { .object($0.helperData ?? [:]) }),
                         "swipe_id": .number(Double(message.variantIndex))])
            })
        ])
    }

}

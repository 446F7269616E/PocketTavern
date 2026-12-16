import Foundation
import CryptoKit

enum ImportedArtifact: Sendable {
    case settings(SillyTavernSettings)
    case theme(JSONValue)
    case preset(ImportedPreset)
    case character(ImportedCharacter)
    case worldBook(ImportedWorldBook)
    case personas([PlayerPersona])
}

enum SillyTavernImportError: LocalizedError {
    case unsupportedFile(String)
    case invalidJSON
    case unrecognizedJSON

    var errorDescription: String? {
        switch self {
        case let .unsupportedFile(name): String(localized: "不支持导入“\(name)”。请选择 JSON 或带角色卡元数据的 PNG。")
        case .invalidJSON: String(localized: "文件不是有效的 JSON。")
        case .unrecognizedJSON: String(localized: "未识别为 SillyTavern 设置、预设、角色卡、人设卡或世界书。")
        }
    }
}

struct SillyTavernImporter {
    private let pngExtractor = PNGCardMetadataExtractor()

    func importArtifact(data: Data, fileName: String) throws -> ImportedArtifact {
        let suffix = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        if suffix == "png" {
            let card = try pngExtractor.extract(from: data)
            return .character(makeCharacter(raw: card.raw, fallbackName: fileName, source: card.source, avatarData: data))
        }
        guard suffix == "json" || suffix.isEmpty else {
            throw SillyTavernImportError.unsupportedFile(fileName)
        }
        guard let raw = try? JSONValue.decode(data: data), raw.objectValue != nil else {
            throw SillyTavernImportError.invalidJSON
        }
        return try classify(raw: raw, fileName: fileName)
    }

    private func classify(raw: JSONValue, fileName: String) throws -> ImportedArtifact {
        let fallbackName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        if raw["main_api"] != nil || raw["extension_settings"] != nil || raw["world_info_settings"] != nil {
            return .settings(SillyTavernSettings(raw: raw))
        }
        if ["main_text_color", "quote_text_color", "italics_text_color", "chat_tint_color", "user_mes_blur_tint_color", "bot_mes_blur_tint_color", "custom_css", "font_scale", "underline_text_color"].contains(where: { raw[$0] != nil }) || raw["theme"]?.objectValue != nil || raw["type"]?.stringValue == "theme" {
            return .theme(raw)
        }
        if isPersonaDocument(raw, fileName: fallbackName) {
            let personas = PlayerPersona.imported(from: raw, fallbackName: fallbackName)
            guard !personas.isEmpty else { throw SillyTavernImportError.unrecognizedJSON }
            return .personas(personas)
        }
        if raw["entries"] != nil {
            return .worldBook(ImportedWorldBook(name: raw["name"]?.stringValue?.nonEmpty ?? fallbackName, raw: raw))
        }
        if isCharacterCard(raw) {
            return .character(makeCharacter(raw: raw, fallbackName: fileName, source: .json))
        }
        if isPreset(raw) {
            let name = raw["name"]?.stringValue?.nonEmpty ?? fallbackName
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let source = try encoder.encode(JSONValue.array([.string(name), raw]))
            let fingerprint = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
            return .preset(ImportedPreset(
                name: name,
                apiFamily: apiFamily(for: raw),
                raw: raw,
                importFingerprint: fingerprint
            ))
        }
        throw SillyTavernImportError.unrecognizedJSON
    }

    private func makeCharacter(raw: JSONValue, fallbackName: String, source: CharacterCardSource, avatarData: Data? = nil) -> ImportedCharacter {
        let fileName = URL(fileURLWithPath: fallbackName).deletingPathExtension().lastPathComponent
        let name = raw.value(at: ["data", "name"])?.stringValue?.nonEmpty
            ?? raw["name"]?.stringValue?.nonEmpty
            ?? fileName
        return ImportedCharacter(name: name, raw: raw, source: source, avatarData: avatarData)
    }

    private func isPersonaDocument(_ raw: JSONValue, fileName: String) -> Bool {
        if raw["personas"]?.objectValue != nil || raw.value(at: ["power_user", "personas"])?.objectValue != nil { return true }
        if raw["persona"]?.objectValue != nil || raw["persona_description"]?.stringValue != nil { return true }
        if raw["type"]?.stringValue?.lowercased() == "persona" || raw["spec"]?.stringValue?.hasPrefix("persona") == true { return true }
        guard raw["name"]?.stringValue != nil, raw["description"]?.stringValue != nil else { return false }
        // `/persona-get` has avatar/position/depth/role/lorebook fields. A minimal
        // V1 character with only name/description remains a character unless its
        // filename explicitly identifies a persona.
        let hasCharacterFields = ["first_mes", "mes_example", "personality", "scenario", "character_book"].contains { raw[$0] != nil }
        guard !hasCharacterFields, raw["spec"] == nil else { return false }
        let personaFields = ["position", "depth", "role", "lorebook", "default", "connections"]
        return personaFields.contains { raw[$0] != nil }
            || fileName.lowercased().contains("persona")
            || fileName.contains("人设")
    }

    private func isCharacterCard(_ raw: JSONValue) -> Bool {
        let spec = raw["spec"]?.stringValue ?? ""
        if spec.hasPrefix("chara_card_") { return true }
        let data = raw["data"]?.objectValue
        if data?["name"]?.stringValue != nil,
           data?["description"] != nil || data?["first_mes"] != nil || data?["personality"] != nil { return true }
        return raw["name"]?.stringValue != nil && (raw["description"] != nil || raw["first_mes"] != nil || raw["mes_example"] != nil)
    }

    private func isPreset(_ raw: JSONValue) -> Bool {
        let markers = ["temperature", "temp", "top_p", "chat_completion_source", "prompts", "max_tokens", "max_new_tokens", "instruct"]
        if markers.contains(where: { raw[$0] != nil }) { return true }
        let legacyPrompts = ["main_prompt", "system_prompt", "nsfw_prompt", "post_history_instructions", "jailbreak_prompt"]
        return legacyPrompts.contains { raw[$0]?.stringValue != nil }
    }

    private func apiFamily(for raw: JSONValue) -> String {
        if raw["chat_completion_source"] != nil || raw["openai_model"] != nil { return "openai" }
        if raw["max_new_tokens"] != nil { return "textgenerationwebui" }
        if raw["instruct"] != nil { return "instruct" }
        return "generic"
    }
}

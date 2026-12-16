import Foundation

nonisolated enum CharacterCardAuthoringLocation: Hashable, Sendable {
    case draft, library

    var resourceKind: StoredResourceKind { self == .draft ? .characterDrafts : .characters }
}

nonisolated struct CharacterCardAuthoringTarget: Hashable, Sendable {
    let id: UUID
    let location: CharacterCardAuthoringLocation
}

nonisolated struct CharacterCardAuthoringSession: Sendable {
    let target: CharacterCardAuthoringTarget
    let expected: ImportedCharacter
    let recoveryID: UUID
}

/// Edits only the selected card values. The source envelope, untouched fields
/// and unknown extension or asset descriptors stay in the original JSON tree.
nonisolated struct CharacterCardAuthoringContent: Equatable, Sendable {
    var card: ImportedCharacter
    var preservesWorldBookOverrides = true

    static func blank() -> ImportedCharacter {
        let data: [String: JSONValue] = [
            "name": .string(""), "description": .string(""), "personality": .string(""),
            "scenario": .string(""), "first_mes": .string(""), "mes_example": .string(""),
            "creator_notes": .string(""), "system_prompt": .string(""),
            "post_history_instructions": .string(""), "alternate_greetings": .array([]),
            "group_only_greetings": .array([]), "creator": .string(""),
            "character_version": .string(""), "tags": .array([]), "extensions": .object([:])
        ]
        return .init(name: "", raw: .object(["spec": .string("chara_card_v3"),
                                           "spec_version": .string("3.0"), "data": .object(data)]), source: .json)
    }

    var name: String {
        get { card.name }
        set {
            card.name = newValue
            set(["name"], to: .string(newValue))
        }
    }

    func value(_ path: [String]) -> JSONValue? {
        card.data.value(at: path) ?? (path.count == 1 ? card.raw.value(at: path) : nil)
    }

    mutating func set(_ path: [String], to value: JSONValue?) {
        if card.raw["data"]?.objectValue != nil {
            card.raw = card.raw.updatingCharacterField(at: ["data"] + path, to: value)
            // Legacy PNG/V2 exports can carry aliases next to the data envelope.
            if path.count == 1, card.raw.value(at: path) != nil {
                card.raw = card.raw.updatingCharacterField(at: path, to: value)
            }
        } else {
            card.raw = card.raw.updatingCharacterField(at: path, to: value)
        }
    }

    var talkativeness: Double {
        get {
            let value = self.value(["extensions", "talkativeness"]) ?? card.raw["talkativeness"]
            let number = value?.doubleValue ?? value?.stringValue.flatMap(Double.init) ?? 0.5
            return number.isFinite ? min(max(number, 0), 1) : 0.5
        }
        set {
            let value = self.value(["extensions", "talkativeness"])
            set(["extensions", "talkativeness"],
                to: value?.stringValue != nil ? .string(String(newValue)) : .number(newValue))
            if let old = card.raw["talkativeness"] {
                card.raw = card.raw.updatingCharacterField(at: ["talkativeness"],
                                                           to: old.stringValue != nil ? .string(String(newValue)) : .number(newValue))
            }
        }
    }

    var isFavorite: Bool {
        get { value(["extensions", "fav"])?.boolValue ?? card.raw["fav"]?.boolValue ?? false }
        set {
            set(["extensions", "fav"], to: .bool(newValue))
            if card.raw["fav"] != nil { card.raw = card.raw.updatingCharacterField(at: ["fav"], to: .bool(newValue)) }
        }
    }

    var embeddedWorldBook: JSONValue? {
        get { value(["character_book"]) }
        set { set(["character_book"], to: newValue) }
    }

    var linkedWorldBookIDs: [UUID] {
        get { card.linkedWorldBookIDs }
        set { set(ImportedCharacter.linkedWorldBookPath, to: .array(newValue.map { .string($0.uuidString) })) }
    }

    var regexRules: [JSONValue] {
        get { value(["extensions", "regex_scripts"])?.arrayValue ?? [] }
        set { set(["extensions", "regex_scripts"], to: .array(newValue)) }
    }
}

extension ImportedCharacter {
    nonisolated var promptName: String {
        data["nickname"]?.stringValue?.nonEmpty ?? raw["nickname"]?.stringValue?.nonEmpty ?? name
    }

    nonisolated static let linkedWorldBookPath = ["extensions", "hourleaf", "world_book_ids"]

    nonisolated var linkedWorldBookIDs: [UUID] {
        var seen: Set<UUID> = []
        return JSONValue.stringArray(data.value(at: Self.linkedWorldBookPath))
            .compactMap(UUID.init(uuidString:))
            .filter { seen.insert($0).inserted }
    }

    nonisolated var authoringDisplayName: String { name.nonEmpty ?? String(localized: "未命名角色卡") }
}

private extension JSONValue {
    nonisolated func updatingCharacterField(at path: [String], to value: JSONValue?) -> JSONValue {
        guard let key = path.first else { return self }
        var fields = objectValue ?? [:]
        if path.count == 1 {
            fields[key] = value
        } else {
            let child = fields[key] ?? .object([:])
            fields[key] = child.updatingCharacterField(at: Array(path.dropFirst()), to: value)
        }
        return .object(fields)
    }
}

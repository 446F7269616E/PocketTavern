import Foundation

nonisolated enum WorldBookEditingFormat: Sendable {
    case standalone, character

    var emptyBook: JSONValue {
        switch self {
        case .standalone: .object(["entries": .object([:])])
        case .character: .object(["entries": .array([]), "extensions": .object([:])])
        }
    }

    func convertedBook(from raw: JSONValue) -> JSONValue {
        guard self == .character else { return raw }
        var book = WorldBookEditingDraft(raw: raw, format: .standalone)
        let sourceRows = book.entries
        var used = Set<Int>()
        book.entries = sourceRows.map { row in
            var fields = row.raw.objectValue ?? [:]
            var extensions = fields["extensions"]?.objectValue ?? [:]
            let node = WorldBookEntryEditorDraft(raw: row.raw, format: .standalone)
            let proposed = row.raw["id"]?.intValue ?? row.raw["uid"]?.intValue ?? row.key.flatMap(Int.init)
            let number = proposed.flatMap { $0 >= 0 && !used.contains($0) ? $0 : nil }
                ?? (0...used.count).first { !used.contains($0) } ?? used.count
            used.insert(number)
            let position = node[.position]?.intValue ?? 0
            for field in WorldBookAuthoringField.allCases where field.characterPath.first == "extensions" {
                if let value = node[field], let key = field.characterPath.last { extensions[key] = value }
            }
            fields["id"] = .number(Double(number))
            if fields["uid"] != nil { fields["uid"] = .number(Double(number)) }
            fields["keys"] = node[.keys] ?? .array([])
            fields["secondary_keys"] = node[.secondaryKeys] ?? .array([])
            fields["content"] = node[.content] ?? .string("")
            fields["enabled"] = .bool(node.isEnabled)
            fields["selective"] = .bool(node[.selective]?.boolValue ?? true)
            fields["insertion_order"] = node[.order] ?? .number(100)
            fields["position"] = .string(position == 0 ? "before_char" : "after_char")
            extensions["position"] = .number(Double(position))
            fields["extensions"] = .object(extensions)
            return .init(id: row.id, key: nil, runtimeID: nil, raw: .object(fields))
        }
        return book.serialized(asCharacterBook: true)
    }
}

nonisolated struct WorldBookEditingDraft: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: UUID
        let key: String?
        let runtimeID: String?
        var raw: JSONValue
        var title: String {
            raw["name"]?.stringValue?.nonEmpty ?? raw["comment"]?.stringValue?.nonEmpty
            ?? JSONValue.stringArray(raw["keys"] ?? raw["key"]).first?.nonEmpty
            ?? String(localized: "未命名条目")
        }
    }

    private let format: WorldBookEditingFormat
    private let original: JSONValue
    private let originalIDs: [UUID]
    private let originalEntryIdentifiers: Set<String>
    private let usesObject: Bool
    var metadata: [String: JSONValue]
    var entries: [Row]

    init(raw: JSONValue, format: WorldBookEditingFormat) {
        self.format = format
        original = raw
        var fields = raw.objectValue ?? [:]
        let container = fields.removeValue(forKey: "entries")
        metadata = fields
        usesObject = container?.objectValue != nil || (container?.arrayValue == nil && format == .standalone)
        let runtimeIDs = WorldBookEntry.parseEntries(in: raw).map(\.id)
        if let object = container?.objectValue {
            let valid = object.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { key -> (String, JSONValue)? in
                guard let node = object[key], node.objectValue != nil else { return nil }
                return (key, node)
            }
            entries = zip(valid, runtimeIDs).map { pair, id in
                Row(id: UUID(), key: pair.0, runtimeID: id, raw: pair.1)
            }.sorted { left, right in
                let leftIndex = left.raw["displayIndex"]?.intValue ?? left.key.flatMap(Int.init) ?? .max
                let rightIndex = right.raw["displayIndex"]?.intValue ?? right.key.flatMap(Int.init) ?? .max
                return leftIndex == rightIndex
                    ? (left.key ?? "").localizedStandardCompare(right.key ?? "") == .orderedAscending
                    : leftIndex < rightIndex
            }
        } else {
            entries = zip((container?.arrayValue ?? []).filter { $0.objectValue != nil }, runtimeIDs).map { node, id in
                Row(id: UUID(), key: nil, runtimeID: id, raw: node)
            }
        }
        originalIDs = entries.map(\.id)
        originalEntryIdentifiers = Set(entries.flatMap(Self.identifiers))
    }

    mutating func addEntry(duplicating source: Row? = nil) -> UUID {
        let reserved = originalEntryIdentifiers.union(entries.flatMap(Self.identifiers))
            .union(original["entries"]?.objectValue?.keys ?? [:].keys)
        let identifier = (0...reserved.count).first { !reserved.contains(String($0)) } ?? reserved.count
        let id = UUID()
        var fields = source?.raw.objectValue ?? [:]
        switch format {
        case .standalone:
            fields["uid"] = .number(Double(identifier))
            if fields["id"] != nil { fields["id"] = .number(Double(identifier)) }
            if source == nil {
                fields["key"] = .array([])
                fields["keysecondary"] = .array([])
                fields["content"] = .string("")
                fields["comment"] = .string("")
                fields["order"] = .number(100)
                fields["position"] = .number(0)
                fields["disable"] = .bool(false)
            }
        case .character:
            fields["id"] = .number(Double(identifier))
            if fields["uid"] != nil { fields["uid"] = .number(Double(identifier)) }
            if source == nil {
                fields["keys"] = .array([])
                fields["content"] = .string("")
                fields["insertion_order"] = .number(100)
                fields["enabled"] = .bool(true)
                fields["position"] = .string("before_char")
                fields["extensions"] = .object([:])
            }
        }
        entries.append(Row(id: id, key: usesObject ? String(identifier) : nil, runtimeID: nil, raw: .object(fields)))
        return id
    }

    private static func identifiers(_ entry: Row) -> [String] {
        [entry.raw["uid"]?.identifierValue, entry.raw["id"]?.identifierValue, entry.key, entry.runtimeID].compactMap { $0 }
    }

    func serialized(asCharacterBook: Bool = false) -> JSONValue {
        var fields = metadata
        let orderChanged = entries.map(\.id) != originalIDs
        func stableRaw(_ row: Row) -> JSONValue {
            guard orderChanged, let id = row.runtimeID, var fields = row.raw.objectValue else { return row.raw }
            let existing = fields["uid"]?.identifierValue ?? fields["id"]?.identifierValue
            guard existing != id else { return row.raw }
            let key = fields["uid"] != nil || format == .standalone ? "uid" : "id"
            fields[key] = Int(id).flatMap { Double(exactly: $0) }.map(JSONValue.number) ?? .string(id)
            return .object(fields)
        }
        if asCharacterBook {
            fields["entries"] = .array(entries.map(\.raw))
            if fields["extensions"] == nil { fields["extensions"] = .object([:]) }
        } else if usesObject {
            var result = original["entries"]?.objectValue?.filter { $0.value.objectValue == nil } ?? [:]
            for (index, entry) in entries.enumerated() {
                guard let key = entry.key else { continue }
                var raw = stableRaw(entry).objectValue ?? [:]
                if orderChanged { raw["displayIndex"] = .number(Double(index)) }
                result[key] = .object(raw)
            }
            fields["entries"] = .object(result)
        } else {
            var next = entries.makeIterator()
            var result = (original["entries"]?.arrayValue ?? []).compactMap { value in
                value.objectValue == nil ? value : next.next().map(stableRaw)
            }
            while let row = next.next() { result.append(stableRaw(row)) }
            fields["entries"] = .array(result)
        }
        return .object(fields)
    }
}

nonisolated struct WorldBookActivationSettingsDraft {
    private let baseline: [String: JSONValue]
    private(set) var settings: [String: JSONValue]

    init(raw: JSONValue?) {
        let fields = raw?.objectValue ?? [:]
        baseline = fields
        settings = fields
    }

    var hasChanges: Bool { settings != baseline }

    subscript(_ suffix: String) -> JSONValue? {
        get {
            let key = "world_info_" + suffix
            return settings["world_info_settings"]?[key] ?? settings[key]
        }
        set {
            let key = "world_info_" + suffix
            if var nested = settings["world_info_settings"]?.objectValue, nested[key] != nil {
                nested[key] = newValue
                settings["world_info_settings"] = .object(nested)
            }
            settings[key] = newValue
        }
    }
}

nonisolated enum WorldBookAuthoringField: String, CaseIterable {
    case name = "comment", content, keys = "key", secondaryKeys = "keysecondary", selective, selectiveLogic
    case order, position, depth, role, scanDepth, caseSensitive, matchWholeWords, probability, useProbability
    case constant, vectorized, triggers, matchPersonaDescription, matchCharacterDescription, matchCharacterPersonality
    case matchCharacterDepthPrompt, matchScenario, matchCreatorNotes
    case group, groupOverride, groupWeight, useGroupScoring, automationId, characterFilter
    case sticky, cooldown, delay, excludeRecursion, preventRecursion, delayUntilRecursion, ignoreBudget, outletName
    case priority, useRegex = "use_regex"

    var characterPath: [String] {
        switch self {
        case .name: ["comment"]
        case .keys: ["keys"]
        case .secondaryKeys: ["secondary_keys"]
        case .order: ["insertion_order"]
        case .caseSensitive: ["case_sensitive"]
        case .scanDepth: ["extensions", "scan_depth"]
        case .matchWholeWords: ["extensions", "match_whole_words"]
        case .matchPersonaDescription: ["extensions", "match_persona_description"]
        case .matchCharacterDescription: ["extensions", "match_character_description"]
        case .matchCharacterPersonality: ["extensions", "match_character_personality"]
        case .matchCharacterDepthPrompt: ["extensions", "match_character_depth_prompt"]
        case .matchScenario: ["extensions", "match_scenario"]
        case .matchCreatorNotes: ["extensions", "match_creator_notes"]
        case .useGroupScoring: ["extensions", "use_group_scoring"]
        case .groupOverride: ["extensions", "group_override"]
        case .groupWeight: ["extensions", "group_weight"]
        case .automationId: ["extensions", "automation_id"]
        case .characterFilter: ["extensions", "character_filter"]
        case .ignoreBudget: ["extensions", "ignore_budget"]
        case .outletName: ["extensions", "outlet_name"]
        case .content, .selective, .constant, .priority, .useRegex: [rawValue]
        default: ["extensions", rawValue]
        }
    }

    var paths: [[String]] {
        var candidates = [[rawValue], characterPath, ["extensions", rawValue]]
        if self == .name { candidates.insert(["name"], at: 0) }
        if self == .caseSensitive { candidates.append(["extensions", "case_sensitive"]) }
        if self == .position { candidates.insert(characterPath, at: 0) }
        if self == .order || self == .keys || self == .secondaryKeys { candidates.insert(characterPath, at: 0) }
        var seen = Set<[String]>()
        return candidates.filter { seen.insert($0).inserted }
    }
}

nonisolated struct WorldBookEntryEditorDraft: Equatable, Sendable {
    var raw: JSONValue
    let format: WorldBookEditingFormat

    var isEnabled: Bool {
        get {
            raw["enabled"]?.boolValue ?? raw["extensions"]?["enabled"]?.boolValue
            ?? !(raw["disable"]?.boolValue ?? raw["extensions"]?["disable"]?.boolValue ?? false)
        }
        set {
            guard newValue != isEnabled else { return }
            let enable = [["enabled"], ["extensions", "enabled"]]
            let disable = [["disable"], ["extensions", "disable"]]
            for path in enable + disable where raw.value(at: path) != nil {
                write(.bool(enable.contains(path) ? newValue : !newValue), at: path)
            }
            write(.bool(format == .character ? newValue : !newValue), at: [format == .character ? "enabled" : "disable"])
        }
    }

    subscript(_ field: WorldBookAuthoringField) -> JSONValue? {
        get {
            for path in field.paths {
                guard let value = raw.value(at: path), value != .null else { continue }
                if field == .position, let name = value.stringValue {
                    if name == "before_char" { return .number(0) }
                    if name == "after_char" { return .number(1) }
                }
                return value
            }
            return nil
        }
        set {
            guard newValue != self[field] else { return }
            var relevant = field.paths.filter { raw.value(at: $0) != nil }
            relevant.append(format == .character ? field.characterPath : [field.rawValue])
            if format == .character, field == .position { relevant.append(["position"]) }
            for path in Set(relevant) {
                if field == .position, path == ["position"], format == .character {
                    write(newValue.map { .string($0.intValue == 0 ? "before_char" : "after_char") }, at: path)
                } else { write(newValue, at: path) }
            }
        }
    }

    private mutating func write(_ value: JSONValue?, at path: [String]) {
        var fields = raw.objectValue ?? [:]
        if path.count == 2 {
            var nested = fields[path[0]]?.objectValue ?? [:]
            nested[path[1]] = value
            if !nested.isEmpty || fields[path[0]]?.objectValue != nil { fields[path[0]] = .object(nested) }
        } else { fields[path[0]] = value }
        raw = .object(fields)
    }
}

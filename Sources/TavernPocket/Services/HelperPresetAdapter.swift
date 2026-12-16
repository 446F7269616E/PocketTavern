import Foundation

enum HelperPresetAdapter {
    private enum SettingStorage {
        case raw(String)
        case boolean(String)
        case generation(PresetGenerationParameter)
        case imagePolicy
        case namePrefix
    }

    private enum SettingRule {
        case boolean
        case integer(minimum: Int?)
        case number(ClosedRange<Double>)
        case nonnegative
        case choice([String])

        func accepts(_ value: JSONValue) -> Bool {
            switch self {
            case .boolean:
                return value.boolValue != nil
            case .integer(let minimum):
                guard let integer = value.intValue else { return false }
                return minimum.map { integer >= $0 } ?? true
            case .number(let range):
                return value.doubleValue.map { $0.isFinite && range.contains($0) } ?? false
            case .nonnegative:
                return value.doubleValue.map { $0.isFinite && $0 >= 0 } ?? false
            case .choice(let options):
                return value.stringValue.map(options.contains) ?? false
            }
        }
    }

    private struct SettingField {
        let name: String
        let hostName: String?
        let storage: SettingStorage
        let fallback: JSONValue
        let rule: SettingRule

        init(_ name: String, _ hostName: String?, _ storage: SettingStorage, _ fallback: JSONValue, _ rule: SettingRule) {
            self.name = name
            self.hostName = hostName
            self.storage = storage
            self.fallback = fallback
            self.rule = rule
        }

        func read(_ preset: ImportedPreset) -> JSONValue {
            switch storage {
            case .raw(let key):
                if key == "top_k" { return preset.generation.topK.map { .number(Double($0)) } ?? fallback }
                return preset.raw[key] ?? fallback
            case .boolean(let key):
                return preset.raw[key]?.boolValue.map(JSONValue.bool) ?? fallback
            case .generation(let parameter):
                let generation = preset.generation
                let number: Double? = switch parameter {
                case .temperature: generation.temperature
                case .topP: generation.topP
                case .maxTokens: generation.maxTokens.map(Double.init)
                case .frequencyPenalty: generation.frequencyPenalty
                case .presencePenalty: generation.presencePenalty
                }
                return number.map(JSONValue.number) ?? fallback
            case .imagePolicy:
                let quality = preset.raw["inline_image_quality"]?.stringValue ?? "auto"
                return .string(preset.raw["image_inlining"]?.boolValue == true ? quality : "disabled")
            case .namePrefix:
                let code = preset.raw["names_behavior"]?.intValue ?? -1
                return .string(namePrefixes.first(where: { $0.code == code })?.name ?? "none")
            }
        }

        func write(_ value: JSONValue, into raw: inout [String: JSONValue], generation: inout [PresetGenerationParameter: String]) throws {
            guard rule.accepts(value) else {
                throw AdapterError(String(localized: "预设设置 \(name) 的类型或值无效。"))
            }
            switch storage {
            case .raw(let key), .boolean(let key):
                if key == "top_k" {
                    let aliases = ["top_k", "top_k_openai"].filter { raw[$0] != nil }
                    for alias in aliases.isEmpty ? [key] : aliases { raw[alias] = value }
                } else { raw[key] = value }
            case .generation(let parameter):
                if parameter == .maxTokens, let count = value.intValue {
                    generation[parameter] = String(count)
                } else if let number = value.doubleValue {
                    generation[parameter] = String(number)
                }
            case .imagePolicy:
                let quality = value.stringValue ?? "disabled"
                raw["image_inlining"] = .bool(quality != "disabled")
                raw["inline_image_quality"] = .string(quality == "disabled" ? "auto" : quality)
            case .namePrefix:
                let code = namePrefixes.first(where: { $0.name == value.stringValue })?.code ?? -1
                raw["names_behavior"] = .number(Double(code))
            }
        }
    }

    private static let namePrefixes: [(name: String, code: Int)] = [("none", -1), ("default", 0), ("content", 2), ("completion", 1)]
    private static let settingFields: [SettingField] = [
        .init("max_context", "openai_max_context", .raw("openai_max_context"), .number(2_000_000), .integer(minimum: 1)),
        .init("max_completion_tokens", "openai_max_tokens", .generation(.maxTokens), .number(300), .integer(minimum: 1)),
        .init("reply_count", "n", .raw("n"), .number(1), .integer(minimum: 1)),
        .init("should_stream", "stream_openai", .boolean("stream_openai"), .bool(false), .boolean),
        .init("temperature", "temp_openai", .generation(.temperature), .number(1), .nonnegative),
        .init("frequency_penalty", "freq_pen_openai", .generation(.frequencyPenalty), .number(0), .number(-2...2)),
        .init("presence_penalty", "pres_pen_openai", .generation(.presencePenalty), .number(0), .number(-2...2)),
        .init("top_p", "top_p_openai", .generation(.topP), .number(1), .number(0...1)),
        .init("repetition_penalty", "repetition_penalty_openai", .raw("repetition_penalty"), .number(1), .nonnegative),
        .init("min_p", "min_p_openai", .raw("min_p"), .number(0), .number(0...1)),
        .init("top_k", "top_k_openai", .raw("top_k"), .number(0), .integer(minimum: -1)),
        .init("top_a", "top_a_openai", .raw("top_a"), .number(0), .number(0...1)),
        .init("seed", "seed", .raw("seed"), .number(-1), .integer(minimum: nil)),
        .init("squash_system_messages", "squash_system_messages", .boolean("squash_system_messages"), .bool(false), .boolean),
        .init("reasoning_effort", "reasoning_effort", .raw("reasoning_effort"), .string("auto"), .choice(["auto", "min", "low", "medium", "high", "max"])),
        .init("request_thoughts", "show_thoughts", .boolean("show_thoughts"), .bool(false), .boolean),
        .init("request_images", "request_images", .boolean("request_images"), .bool(false), .boolean),
        .init("enable_function_calling", "function_calling", .boolean("function_calling"), .bool(false), .boolean),
        .init("enable_web_search", "enable_web_search", .boolean("enable_web_search"), .bool(false), .boolean),
        .init("allow_sending_images", nil, .imagePolicy, .string("disabled"), .choice(["disabled", "auto", "low", "high"])),
        .init("allow_sending_videos", "video_inlining", .boolean("video_inlining"), .bool(false), .boolean),
        .init("character_name_prefix", nil, .namePrefix, .string("none"), .choice(["none", "default", "content", "completion"])),
        .init("wrap_user_messages_in_quotes", "wrap_in_quotes", .boolean("wrap_in_quotes"), .bool(false), .boolean)
    ]

    private enum PromptKind: Equatable {
        case system, placeholder, normal

        init(_ id: String) {
            switch id {
            case "main", "nsfw", "jailbreak", "enhanceDefinitions": self = .system
            case "worldInfoBefore", "personaDescription", "charDescription", "charPersonality", "scenario",
                 "worldInfoAfter", "dialogueExamples", "chatHistory": self = .placeholder
            default: self = .normal
            }
        }
    }

    private struct PromptRecord {
        let id: String
        let source: JSONValue
        var kind: PromptKind { PromptKind(id) }

        func helperValue(enabled: Bool) -> JSONValue {
            var fields: [String: JSONValue] = [
                "id": .string(id), "name": .string(source["name"]?.stringValue ?? id),
                "enabled": .bool(enabled), "role": .string(ChatMessage.Role(importedValue: source["role"]).rawValue)
            ]
            if kind != .placeholder { fields["content"] = .string(source["content"]?.stringValue ?? "") }
            if kind != .system {
                fields["position"] = source["injection_position"]?.intValue == 1
                    ? .object(["type": .string("in_chat"), "depth": source["injection_depth"]?.intValue.map { .number(Double($0)) } ?? .number(4),
                               "order": source["injection_order"]?.intValue.map { .number(Double($0)) } ?? .number(100)])
                    : .object(["type": .string("relative")])
            }
            fields["extra"] = source["extra"]
            return .object(fields)
        }

        func replacing(with submitted: JSONValue, baseline: JSONValue, storesEnabled: Bool) throws -> JSONValue {
            guard let fields = submitted.objectValue,
                  Set(fields.keys).isSubset(of: ["id", "name", "enabled", "position", "role", "content", "extra"]),
                  fields["id"]?.stringValue == id, fields["name"]?.stringValue != nil,
                  let enabled = fields["enabled"]?.boolValue,
                  let role = fields["role"]?.stringValue, ["system", "user", "assistant"].contains(role),
                  var raw = source.objectValue else {
                throw AdapterError(String(localized: "提示项 id/name/enabled/role 的类型或值无效。"))
            }
            raw["identifier"] = .string(id)
            if storesEnabled { raw["enabled"] = .bool(enabled) }
            for key in ["name", "role"] where fields[key] != baseline[key] { raw[key] = fields[key] }
            if fields["content"] != baseline["content"] {
                guard kind != .placeholder, let content = fields["content"]?.stringValue else {
                    throw AdapterError(String(localized: "普通/系统提示项需要保留 content 文本，占位符不能设置 content。"))
                }
                raw["content"] = .string(content)
            }
            if fields["position"] != baseline["position"] {
                guard kind != .system, let position = fields["position"]?.objectValue,
                      let type = position["type"]?.stringValue else {
                    throw AdapterError(String(localized: "此提示项的 position 无效。"))
                }
                switch type {
                case "relative" where Set(position.keys) == ["type"]:
                    raw["injection_position"] = .number(0)
                case "in_chat" where !["dialogueExamples", "chatHistory"].contains(id):
                    guard Set(position.keys) == ["type", "depth", "order"],
                          let depth = position["depth"]?.intValue, depth >= 0,
                          let order = position["order"]?.intValue else {
                        throw AdapterError(String(localized: "提示项 position 需要 relative，或可用的 in_chat 深度与顺序。"))
                    }
                    raw["injection_position"] = .number(1)
                    raw["injection_depth"] = .number(Double(depth))
                    raw["injection_order"] = .number(Double(order))
                default:
                    throw AdapterError(String(localized: "提示项 position 需要 relative，或可用的 in_chat 深度与顺序。"))
                }
            }
            if fields["extra"] != baseline["extra"] {
                guard fields["extra"] == nil || fields["extra"]?.objectValue != nil else {
                    throw AdapterError(String(localized: "提示项 extra 必须是对象。"))
                }
                raw["extra"] = fields["extra"]
            }
            return .object(raw)
        }

        static func empty(_ id: String) -> Self {
            let kind = PromptKind(id)
            return Self(id: id, source: .object([
                "identifier": .string(id), "system_prompt": .bool(kind != .normal),
                "marker": .bool(kind == .placeholder), "forbid_overrides": .bool(false)
            ]))
        }
    }

    private struct PromptOrder {
        let groups: [JSONValue]?
        let selectedIndex: Int?
        let isFlat: Bool
        let entries: [JSONValue]?

        init(_ raw: JSONValue) {
            groups = raw["prompt_order"]?.arrayValue
            guard let groups else { selectedIndex = nil; isFlat = false; entries = nil; return }
            isFlat = groups.allSatisfy { $0["identifier"] != nil }
            if isFlat { selectedIndex = nil; entries = groups; return }
            let selected = ImportedPreset.promptOrderGroupIndex(in: groups)
            selectedIndex = selected
            entries = selected.flatMap { groups[$0]["order"]?.arrayValue }
        }

        func replacing(with prompts: [JSONValue], changedEnabled: Set<String>) -> JSONValue {
            var originals: [String: JSONValue] = [:]
            for entry in entries ?? [] {
                if let id = entry["identifier"]?.identifierValue, originals[id] == nil { originals[id] = entry }
            }
            let order = prompts.map { prompt -> JSONValue in
                let id = prompt["id"]?.stringValue ?? ""
                var fields = originals[id]?.objectValue ?? [:]
                fields["identifier"] = .string(id)
                if changedEnabled.contains(id) { fields["enabled"] = prompt["enabled"] }
                return .object(fields)
            }
            if isFlat { return .array(order) }
            var result = groups ?? []
            if let selectedIndex {
                var group = result[selectedIndex].objectValue ?? [:]
                group["order"] = .array(order)
                result[selectedIndex] = .object(group)
            } else {
                result.append(.object(["character_id": .number(100001), "order": .array(order)]))
            }
            return .array(result)
        }
    }

    private struct PromptCatalog {
        let records: [PromptRecord]
        let byID: [String: PromptRecord]
        let order: PromptOrder
        let usesLegacyLayout: Bool
        let sourceRowsAreValid: Bool
        let unresolvedPromptIDs: Set<String>

        init(_ preset: ImportedPreset) {
            order = PromptOrder(preset.raw)
            unresolvedPromptIDs = preset.missingEnabledPromptIdentifiers
            let rows = preset.raw["prompts"]?.arrayValue ?? []
            usesLegacyLayout = rows.isEmpty
            let validSourceRows: Bool
            if rows.isEmpty {
                records = Self.legacyRecords(preset)
                validSourceRows = true
            } else {
                var found: Set<String> = []
                var projected = rows.enumerated().compactMap { index, row -> PromptRecord? in
                    guard row.objectValue != nil else { return nil }
                    let id = row["identifier"]?.identifierValue ?? row["id"]?.identifierValue ?? "prompt-\(index)"
                    return found.insert(id).inserted ? PromptRecord(id: id, source: row) : nil
                }
                validSourceRows = rows.count == projected.count
                // Share the request projection's referenced dynamic markers so
                // a Helper edit cannot accidentally erase history or card slots.
                for item in preset.promptItems where found.insert(item.id).inserted {
                    projected.append(PromptRecord(id: item.id, source: item.raw))
                }
                records = projected
            }
            byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            sourceRowsAreValid = validSourceRows
        }

        func projection(_ preset: ImportedPreset) -> (used: [JSONValue], unused: [JSONValue]) {
            let selected = usesLegacyLayout && order.entries?.isEmpty == true ? nil : order.entries
            let requestedIDs = selected?.compactMap { $0["identifier"]?.identifierValue } ?? records.map(\.id)
            var usedIDs: Set<String> = []
            let used = requestedIDs.compactMap { id -> PromptRecord? in
                guard let record = byID[id], usedIDs.insert(id).inserted else { return nil }
                return record
            }
            var orderedEnabled: [String: Bool] = [:]
            var visited: Set<String> = []
            for entry in selected ?? [] {
                guard let id = entry["identifier"]?.identifierValue, visited.insert(id).inserted else { continue }
                orderedEnabled[id] = entry["enabled"]?.boolValue
            }
            func project(_ record: PromptRecord) -> JSONValue {
                record.helperValue(enabled: preset.promptEnabledOverrides[record.id]
                    ?? orderedEnabled[record.id] ?? record.source["enabled"]?.boolValue ?? true)
            }
            return (used.map(project), records.filter { !usedIDs.contains($0.id) }.map(project))
        }

        func replacing(used: [JSONValue], unused: [JSONValue], baseline: JSONValue,
                       nativeOverrides: [String: Bool]) throws -> (rows: [JSONValue], order: JSONValue, overrides: [String: Bool]) {
            let submitted = used + unused
            let ids = submitted.compactMap { $0["id"]?.stringValue }
            let protectedIDs = Set(records.filter { $0.kind != .normal }.map(\.id))
            guard ids.count == submitted.count, !ids.isEmpty, Set(ids).count == ids.count,
                  ids.allSatisfy({ !$0.isEmpty }), protectedIDs.isSubset(of: Set(ids)) else {
                throw AdapterError(String(localized: "提示项 ID 不能为空或重复；系统及占位符提示项需要保留。"))
            }
            guard sourceRowsAreValid else {
                throw AdapterError(String(localized: "原预设含重复 ID 或无效提示项，不能安全修改提示词列表。"))
            }
            guard unresolvedPromptIDs.allSatisfy({ id in
                submitted.contains { row in
                    row["id"]?.stringValue == id
                        && (row["enabled"]?.boolValue == false || row["content"]?.stringValue != nil)
                }
            }) else {
                throw AdapterError(String(localized: "预设中启用的提示顺序引用了缺失的定义，请重新导入完整预设。"))
            }
            let previousUsed = baseline["prompts"]?.arrayValue ?? []
            let previousRows = previousUsed + (baseline["prompts_unused"]?.arrayValue ?? [])
            let previous = Dictionary(uniqueKeysWithValues: previousRows.compactMap { row in row["id"]?.stringValue.map { ($0, row) } })
            let previouslyAssigned = Set(previousUsed.compactMap { $0["id"]?.stringValue })
            let assigned = Set(used.compactMap { $0["id"]?.stringValue })
            let changedEnabled = Set(submitted.compactMap { row -> String? in
                guard let id = row["id"]?.stringValue, nativeOverrides[id] == nil,
                      row["enabled"] != previous[id]?["enabled"] else { return nil }
                return id
            })
            let rows = try submitted.map { row in
                guard let id = row["id"]?.stringValue else { throw AdapterError(String(localized: "提示项需要有效 ID。")) }
                let storesEnabled = previous[id] == nil
                    || nativeOverrides[id] == nil && !assigned.contains(id)
                        && (changedEnabled.contains(id) || previouslyAssigned.contains(id))
                return try (byID[id] ?? PromptRecord.empty(id)).replacing(
                    with: row, baseline: previous[id] ?? .object(["id": .string(id)]), storesEnabled: storesEnabled)
            }
            let retainedIDs = Set(ids)
            return (rows, order.replacing(with: used, changedEnabled: changedEnabled),
                    nativeOverrides.filter { retainedIDs.contains($0.key) })
        }

        private static func legacyRecords(_ preset: ImportedPreset) -> [PromptRecord] {
            let items = preset.promptItems
            let main = items.first(where: { $0.id == "main" })?.content
                ?? preset.raw["main_prompt"]?.stringValue ?? preset.raw["system_prompt"]?.stringValue
                ?? "Write the next reply as {{char}} in a conversation with {{user}}."
            let contents: [String: String] = [
                "main": main, "nsfw": preset.raw["nsfw_prompt"]?.stringValue ?? "",
                "jailbreak": preset.raw["post_history_instructions"]?.stringValue ?? preset.raw["jailbreak_prompt"]?.stringValue ?? ""
            ]
            return ["main", "worldInfoBefore", "personaDescription", "charDescription", "charPersonality", "scenario", "nsfw",
                    "worldInfoAfter", "dialogueExamples", "chatHistory", "jailbreak"].map { id in
                var raw: [String: JSONValue] = [
                    "identifier": .string(id), "name": .string(items.first(where: { $0.id == id })?.name ?? id),
                    "role": .string("system"), "enabled": .bool(true), "system_prompt": .bool(true),
                    "marker": .bool(PromptKind(id) == .placeholder)
                ]
                raw["content"] = contents[id].map(JSONValue.string)
                return PromptRecord(id: id, source: .object(raw))
            }
        }
    }

    static func value(_ preset: ImportedPreset) -> JSONValue {
        let prompts = PromptCatalog(preset).projection(preset)
        return .object([
            "settings": .object(Dictionary(uniqueKeysWithValues: settingFields.map { ($0.name, $0.read(preset)) })),
            "prompts": .array(prompts.used), "prompts_unused": .array(prompts.unused),
            "extensions": .object(preset.raw["extensions"]?.objectValue ?? [:])
        ])
    }

    static func replacing(_ preset: ImportedPreset, with proposed: JSONValue) throws -> ImportedPreset {
        let baseline = value(preset)
        guard proposed != baseline else { return preset }
        guard let fields = proposed.objectValue, Set(fields.keys) == ["settings", "prompts", "prompts_unused", "extensions"],
              let settings = fields["settings"]?.objectValue, Set(settings.keys) == Set(settingFields.map(\.name)),
              let used = fields["prompts"]?.arrayValue, let unused = fields["prompts_unused"]?.arrayValue else {
            throw AdapterError(String(localized: "预设需要保留 settings、prompts、prompts_unused 和 extensions 的完整结构。"))
        }
        try validateExtensions(fields["extensions"], previous: baseline["extensions"])
        guard var raw = preset.raw.objectValue else { throw AdapterError(String(localized: "预设源数据必须为 JSON 对象。")) }
        var generation: [PresetGenerationParameter: String] = [:]
        for field in settingFields {
            guard let submitted = settings[field.name], submitted != baseline["settings"]?[field.name] else { continue }
            try field.write(submitted, into: &raw, generation: &generation)
        }
        if fields["extensions"] != baseline["extensions"] { raw["extensions"] = fields["extensions"] }
        var updated = preset
        updated.raw = try PresetGenerationParameter.updating(.object(raw), fields: generation)
        func applyingNativeOverrides(_ rows: [JSONValue]) -> [JSONValue] {
            rows.map { row in
                guard var fields = row.objectValue, let id = fields["id"]?.stringValue,
                      let enabled = preset.promptEnabledOverrides[id], fields["enabled"]?.boolValue != nil else { return row }
                fields["enabled"] = .bool(enabled)
                return .object(fields)
            }
        }
        let effectiveUsed = applyingNativeOverrides(used)
        let effectiveUnused = applyingNativeOverrides(unused)
        if .array(effectiveUsed) != baseline["prompts"] || .array(effectiveUnused) != baseline["prompts_unused"] {
            let catalog = PromptCatalog(preset)
            let replacement = try catalog.replacing(used: effectiveUsed, unused: effectiveUnused, baseline: baseline,
                                                    nativeOverrides: preset.promptEnabledOverrides)
            var content = updated.raw.objectValue ?? [:]
            content["prompts"] = .array(replacement.rows)
            content["prompt_order"] = replacement.order
            updated.raw = .object(content)
            updated.promptEnabledOverrides = replacement.overrides
        }
        return updated
    }

    static func hostValue(_ preset: ImportedPreset) -> JSONValue {
        var host: [String: JSONValue] = [:]
        for field in settingFields {
            if let key = field.hostName { host[key] = field.read(preset) }
        }
        let image = settingFields.first { $0.name == "allow_sending_images" }?.read(preset).stringValue ?? "disabled"
        host["image_inlining"] = .bool(image != "disabled")
        host["inline_image_quality"] = .string(["auto", "low", "high"].contains(image) ? image : "auto")
        let prefix = settingFields.first { $0.name == "character_name_prefix" }?.read(preset).stringValue ?? "none"
        host["names_behavior"] = .number(Double(namePrefixes.first { $0.name == prefix }?.code ?? -1))
        host["preset_settings_openai"] = .string(preset.name)
        let catalog = PromptCatalog(preset)
        let prompts = catalog.projection(preset)
        let enabled = Dictionary(uniqueKeysWithValues: (prompts.used + prompts.unused).compactMap { row in
            row["id"]?.stringValue.map { ($0, row["enabled"] ?? .bool(true)) }
        })
        host["prompts"] = .array(catalog.records.map { record in
            var fields = record.source.objectValue ?? [:]
            fields["identifier"] = .string(record.id)
            fields["enabled"] = enabled[record.id]
            return .object(fields)
        })
        host["prompt_order"] = .array([.object([
            "character_id": .number(100001), "order": .array(prompts.used.map { row in
                .object(["identifier": row["id"] ?? .null, "enabled": row["enabled"] ?? .bool(true)])
            })
        ])])
        host["extensions"] = .object(preset.raw["extensions"]?.objectValue ?? [:])
        return .object(host)
    }

    static func replacingHost(_ preset: ImportedPreset, patches: [JSONValue]) throws -> ImportedPreset {
        let original = hostValue(preset)
        var host = original.objectValue ?? [:]
        var changed: Set<String> = []
        for patch in patches {
            guard let fields = patch.objectValue, Set(fields.keys) == ["key", "value", "baseline"],
                  let key = fields["key"]?.stringValue, key != "preset_settings_openai", let current = host[key],
                  changed.insert(key).inserted, let proposed = fields["value"], let baseline = fields["baseline"] else {
                throw AdapterError(String(localized: "预设设置补丁包含未知、重复或不可写字段。"))
            }
            host[key] = try merging(baseline: baseline, proposed: proposed, current: current, path: key)
        }
        var candidate = preset
        if host["prompts"] != original["prompts"] || host["prompt_order"] != original["prompt_order"] {
            candidate = try replacingHostPrompts(preset, submitted: .object(host), baseline: original)
        }
        var projection = value(candidate).objectValue ?? [:]
        var settings = value(preset)["settings"]?.objectValue ?? [:]
        for field in settingFields {
            if let key = field.hostName { settings[field.name] = host[key] }
        }
        guard let imageEnabled = host["image_inlining"]?.boolValue,
              let quality = host["inline_image_quality"]?.stringValue, ["auto", "low", "high"].contains(quality),
              let names = host["names_behavior"]?.intValue, let prefix = namePrefixes.first(where: { $0.code == names })?.name else {
            throw AdapterError(String(localized: "图片质量或角色名称前缀设置无效。"))
        }
        if host["image_inlining"] != original["image_inlining"] || host["inline_image_quality"] != original["inline_image_quality"] {
            settings["allow_sending_images"] = .string(imageEnabled ? quality : "disabled")
        }
        if host["names_behavior"] != original["names_behavior"] { settings["character_name_prefix"] = .string(prefix) }
        projection["settings"] = .object(settings)
        projection["extensions"] = host["extensions"]
        return try replacing(preset, with: .object(projection))
    }

    private static func replacingHostPrompts(_ preset: ImportedPreset, submitted: JSONValue, baseline: JSONValue) throws -> ImportedPreset {
        guard let rows = submitted["prompts"]?.arrayValue, !rows.isEmpty, let groups = submitted["prompt_order"]?.arrayValue else {
            throw AdapterError(String(localized: "prompts 和 prompt_order 必须为数组，且至少保留一个提示项。"))
        }
        let ids = rows.compactMap { $0["identifier"]?.identifierValue }
        guard ids.count == rows.count, Set(ids).count == ids.count else {
            throw AdapterError(String(localized: "提示项 identifier 不能为空或重复。"))
        }
        guard groups.count == 1, let group = groups.first?.objectValue, Set(group.keys) == ["character_id", "order"],
              group["character_id"]?.identifierValue == "100001", var entries = group["order"]?.arrayValue else {
            throw AdapterError(String(localized: "prompt_order 仅支持当前预设的 100001 顺序组。"))
        }
        let catalog = PromptCatalog(preset)
        let validIDs = Set(ids).union(catalog.byID.keys)
        var visited: Set<String> = []
        for entry in entries {
            guard let fields = entry.objectValue, Set(fields.keys) == ["identifier", "enabled"],
                  let id = fields["identifier"]?.identifierValue, fields["enabled"]?.boolValue != nil,
                  validIDs.contains(id), visited.insert(id).inserted else {
                throw AdapterError(String(localized: "提示词顺序需要不重复的有效 identifier 和 enabled 开关。"))
            }
        }
        let previousRows = baseline["prompts"]?.arrayValue ?? []
        let previousEntries = baseline["prompt_order"]?.arrayValue?.first?["order"]?.arrayValue ?? []
        for row in rows {
            guard let id = row["identifier"]?.identifierValue,
                  let enabled = row["enabled"]?.boolValue,
                  let previous = previousRows.first(where: { $0["identifier"]?.identifierValue == id }),
                  previous["enabled"] != row["enabled"],
                  let index = entries.firstIndex(where: { $0["identifier"]?.identifierValue == id }) else { continue }
            let before = previousEntries.first { $0["identifier"]?.identifierValue == id }?["enabled"]
            guard entries[index]["enabled"] == before || entries[index]["enabled"] == .bool(enabled) else {
                throw AdapterError(String(localized: "提示项 \(id) 的 enabled 与 prompt_order 开关相互冲突，修改未保存。"))
            }
            var entry = entries[index].objectValue ?? [:]
            entry["enabled"] = .bool(enabled)
            entries[index] = .object(entry)
        }
        for row in rows {
            guard let id = row["identifier"]?.identifierValue else { throw AdapterError(String(localized: "提示项需要有效 identifier。")) }
            try validateHostPrompt(row, previous: catalog.byID[id]?.source ?? .object([:]), id: id)
        }
        var raw = preset.raw.objectValue ?? [:]
        raw["prompts"] = .array(rows)
        raw["prompt_order"] = .array([.object([
            "character_id": .number(100001),
            "order": .array(entries.filter { ids.contains($0["identifier"]?.identifierValue ?? "") })
        ])])
        var candidate = preset
        candidate.raw = .object(raw)
        candidate.promptEnabledOverrides = [:]
        return candidate
    }

    private static func validateHostPrompt(_ row: JSONValue, previous: JSONValue, id: String) throws {
        guard let fields = row.objectValue else { throw AdapterError(String(localized: "提示项需要有效 identifier。")) }
        let original = previous.objectValue ?? [:]
        let writable: Set<String> = ["identifier", "id", "name", "enabled", "role", "content", "injection_position", "injection_depth",
                                     "injection_order", "system_prompt", "marker", "extra", "forbid_overrides"]
        for key in Set(fields.keys).union(original.keys) where !writable.contains(key) && fields[key] != original[key] {
            throw AdapterError(String(localized: "提示项字段 \(key) 尚未适配，修改未保存。"))
        }
        for (key, value) in fields where value != original[key] {
            let valid: Bool = switch key {
            case "name", "content": value.stringValue != nil
            case "enabled": value.boolValue != nil
            case "role": value.stringValue.map { ["system", "user", "assistant"].contains($0) } ?? false
            case "injection_position": value.intValue.map { [0, 1].contains($0) } ?? false
            case "injection_depth": value.intValue.map { $0 >= 0 } ?? false
            case "injection_order": value.intValue != nil
            case "extra": value.objectValue != nil
            default: true
            }
            guard valid else { throw AdapterError(String(localized: "提示项字段 \(key) 的类型或值无效。")) }
            if key == "content", PromptKind(id) == .placeholder {
                throw AdapterError(String(localized: "占位符提示项不能设置 content。"))
            }
        }
        let kind = PromptKind(id)
        for key in ["id", "system_prompt", "marker", "forbid_overrides"] where fields[key] != original[key] {
            let required: JSONValue? = switch key {
            case "system_prompt": .bool(kind != .normal)
            case "marker": .bool(kind == .placeholder)
            case "forbid_overrides": .bool(false)
            default: original[key]
            }
            guard fields[key] == required || fields[key] == nil && original[key] == nil else {
                throw AdapterError(String(localized: "不能通过预设前端改变提示项 \(key) 的类别或覆盖策略。"))
            }
        }
    }

    private static func validateExtensions(_ proposed: JSONValue?, previous: JSONValue?) throws {
        guard proposed?.objectValue != nil else { throw AdapterError(String(localized: "extensions 必须为对象。")) }
        for path in [["regex_scripts"], ["tavern_helper", "scripts"], ["tavern_helper", "variables"], ["tavern_helper", "variales"]] {
            guard proposed?.value(at: path) == previous?.value(at: path) else {
                throw AdapterError(String(localized: "请通过专用脚本、正则或变量接口修改 extensions.\(path.joined(separator: "."))。"))
            }
        }
    }

    static func merging(baseline: JSONValue, proposed: JSONValue, current: JSONValue, path: String = String(localized: "预设")) throws -> JSONValue {
        if proposed == baseline { return current }
        if current == baseline || current == proposed { return proposed }
        if let before = baseline.arrayValue, let edited = proposed.arrayValue, let actual = current.arrayValue,
           let merged = try mergingRows(before, proposed: edited, current: actual, path: path) { return .array(merged) }
        guard let old = baseline.objectValue, let edit = proposed.objectValue, let saved = current.objectValue else {
            throw AdapterError(String(localized: "\(path)已被其他操作修改，请重新读取后保存。"))
        }
        var result = saved
        for key in Set(old.keys).union(edit.keys) where old[key] != edit[key] {
            if saved[key] == old[key] || saved[key] == edit[key] { result[key] = edit[key]; continue }
            guard let before = old[key], let after = edit[key], let actual = saved[key] else {
                throw AdapterError(String(localized: "\(path).\(key)已被其他操作修改，请重新读取后保存。"))
            }
            result[key] = try merging(baseline: before, proposed: after, current: actual, path: "\(path).\(key)")
        }
        return .object(result)
    }

    private static func mergingRows(_ baseline: [JSONValue], proposed: [JSONValue], current: [JSONValue], path: String) throws -> [JSONValue]? {
        let all = baseline + proposed + current
        guard let key = ["id", "identifier", "character_id"].first(where: { key in !all.isEmpty && all.allSatisfy({ $0[key]?.identifierValue != nil }) }) else { return nil }
        func index(_ rows: [JSONValue]) throws -> ([String], [String: JSONValue]) {
            let ids = rows.compactMap { $0[key]?.identifierValue }
            guard Set(ids).count == ids.count else { throw AdapterError(String(localized: "\(path)含重复标识，不能安全保存。")) }
            return (ids, Dictionary(uniqueKeysWithValues: zip(ids, rows)))
        }
        let (beforeIDs, before) = try index(baseline), (editIDs, edit) = try index(proposed), (actualIDs, actual) = try index(current)
        let order: [String]
        if editIDs == beforeIDs { order = actualIDs }
        else if actualIDs == beforeIDs || actualIDs == editIDs { order = editIDs }
        else { throw AdapterError(String(localized: "\(path)的顺序或条目已经变化，请重新读取后保存。")) }
        for id in Set(beforeIDs).union(editIDs) where before[id] != edit[id] {
            if (edit[id] == nil && actual[id] != nil && actual[id] != before[id])
                || (before[id] != nil && actual[id] == nil && edit[id] != nil) {
                throw AdapterError(String(localized: "\(path).\(id)已被修改或删除，请重新读取后保存。"))
            }
        }
        return try order.compactMap { id in
            guard let edited = edit[id] else { return actual[id] }
            guard let old = before[id], let saved = actual[id] else {
                if let saved = actual[id], saved != edited { throw AdapterError(String(localized: "\(path).\(id)已被其他操作创建。")) }
                return edited
            }
            return try merging(baseline: old, proposed: edited, current: saved, path: "\(path).\(id)")
        }
    }

    private struct AdapterError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

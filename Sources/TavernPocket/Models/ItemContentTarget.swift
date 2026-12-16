import Foundation

enum ItemContentReference: Equatable {
    case preset(UUID)
    case presetGeneration(UUID)
    case prompt(presetID: UUID, identifier: String)
    case worldBookEntry(characterID: UUID, entryID: String)
    case regex(ruleID: String, characterID: UUID?)
    case script(entryID: String, raw: Bool)
    case pluginScript(pluginID: UUID, scriptID: String, raw: Bool)
    case pluginRegex(pluginID: UUID, ruleID: String)
    case pluginModule(UUID)
    case pluginManifest(UUID)
}

enum ItemContentSource: Equatable {
    case character(UUID), preset(UUID), settings
    case pluginScript(UUID, String), pluginRegex(UUID, String)
    case pluginModule(UUID), pluginManifest(UUID)
}

enum ItemContentFormat: Equatable { case text, json }

struct ItemContentTarget {
    let reference: ItemContentReference
    let source: ItemContentSource
    let path: [String]
    let expectedSource: JSONValue
    let format: ItemContentFormat
    let recoveryID: UUID
    var scriptPath: [String]?
    var stableScriptID: String?
}

nonisolated enum ContentEditingError: LocalizedError {
    case unavailable, changed, developerModeRequired, advancedDeveloperModeRequired, invalid(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "原条目已不存在，请返回后重新打开。")
        case .changed: String(localized: "来源内容已变化，请返回后重新打开再编辑，以免覆盖其他更改。")
        case .developerModeRequired: String(localized: "请先在设置中开启开发者模式。")
        case .advancedDeveloperModeRequired: String(localized: "请先在设置中开启「允许创建自定义内容」。")
        case .invalid(let reason): reason
        }
    }
}

/// The same aliases used by request projection are edited together, so a
/// legacy consumer cannot keep reading a different value from the same preset.
nonisolated enum PresetGenerationParameter: String, CaseIterable, Identifiable {
    case temperature, topP, maxTokens, frequencyPenalty, presencePenalty

    var id: String { rawValue }
    var title: String {
        switch self {
        case .temperature: String(localized: "温度")
        case .topP: String(localized: "Top P 采样")
        case .maxTokens: String(localized: "最大回复长度")
        case .frequencyPenalty: String(localized: "频率惩罚")
        case .presencePenalty: String(localized: "存在惩罚")
        }
    }
    var keys: [String] {
        switch self {
        case .temperature: ["temperature", "temp_openai", "temp"]
        case .topP: ["top_p", "top_p_openai"]
        case .maxTokens: ["max_tokens", "openai_max_tokens", "max_completion_tokens", "max_new_tokens", "amount_gen"]
        case .frequencyPenalty: ["frequency_penalty", "freq_pen_openai"]
        case .presencePenalty: ["presence_penalty", "pres_pen_openai"]
        }
    }
    func text(in raw: JSONValue) -> String {
        for key in keys {
            if self == .maxTokens, let value = raw[key]?.intValue { return String(value) }
            if self != .maxTokens, let value = raw[key]?.doubleValue { return String(value) }
        }
        return ""
    }

    static func updating(_ raw: JSONValue, fields: [Self: String]) throws -> JSONValue {
        guard var object = raw.objectValue else { throw ContentEditingError.invalid(String(localized: "预设必须为 JSON 对象。")) }
        for parameter in allCases {
            guard let field = fields[parameter] else { continue }
            let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
            // Avoid normalizing untouched imported fields or their aliases.
            guard text != parameter.text(in: raw) else { continue }
            if text.isEmpty {
                for key in parameter.keys { object[key] = nil }
                continue
            }
            guard let value = Double(text), value.isFinite else {
                throw ContentEditingError.invalid(String(localized: "\(parameter.title)必须是有效数字。"))
            }
            switch parameter {
            case .maxTokens:
                guard let count = Int(text), count > 0, Int(exactly: value) == count else { throw ContentEditingError.invalid(String(localized: "最大回复长度必须是可精确表示的大于 0 的整数。")) }
            case .temperature:
                guard value >= 0 else { throw ContentEditingError.invalid(String(localized: "温度不能小于 0。")) }
            case .topP:
                guard (0...1).contains(value) else { throw ContentEditingError.invalid(String(localized: "Top P 采样必须在 0 到 1 之间。")) }
            case .frequencyPenalty, .presencePenalty:
                guard (-2...2).contains(value) else { throw ContentEditingError.invalid(String(localized: "\(parameter.title)必须在 -2 到 2 之间。")) }
            }
            let existingKeys = parameter.keys.filter { object[$0] != nil }
            for key in existingKeys.isEmpty ? [parameter.keys[0]] : existingKeys { object[key] = .number(value) }
        }
        return .object(object)
    }
}

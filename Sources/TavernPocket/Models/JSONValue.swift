import Foundation

/// A lossless, Codable representation of JSON. Keeping the original tree means that
/// SillyTavern fields we do not yet interpret survive import, persistence and export.
nonisolated indirect enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .object(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var objectValue: [String: JSONValue]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }

    var doubleValue: Double? {
        guard case let .number(value) = self else { return nil }
        return value
    }

    var intValue: Int? {
        guard let value = doubleValue else { return nil }
        return Int(exactly: value)
    }

    /// Upstream identifiers may be numbers or strings; normalize them without
    /// inventing a new UUID whenever the same imported tree is read again.
    var identifierValue: String? {
        switch self {
        case let .string(value): value.isEmpty ? nil : value
        case .number: intValue.map(String.init)
        default: nil
        }
    }

    subscript(_ key: String) -> JSONValue? {
        objectValue?[key]
    }

    func value(at path: [String]) -> JSONValue? {
        path.reduce(Optional(self)) { partial, key in
            guard let partial else { return nil }
            if let value = partial[key] { return value }
            guard let index = Int(key), let values = partial.arrayValue, values.indices.contains(index) else { return nil }
            return values[index]
        }
    }

    func prettyPrintedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func prettyPrintedString() -> String {
        guard let data = try? prettyPrintedData() else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func stringArray(_ value: JSONValue?) -> [String] {
        value?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

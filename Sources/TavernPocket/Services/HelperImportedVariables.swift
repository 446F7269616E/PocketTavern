import Foundation

nonisolated enum HelperImportedVariables {
    private enum StoredTable {
        case absent
        case present([String: JSONValue])

        init(container: JSONValue?) {
            guard let container else { self = .absent; return }
            switch container {
            case .object(let fields):
                self = .present(fields)
            case .array(let records):
                var fields: [String: JSONValue] = [:]
                for record in records {
                    guard case .array(let pair) = record, pair.count == 2,
                          case .string(let name) = pair[0] else { continue }
                    fields.updateValue(pair[1], forKey: name)
                }
                self = .present(fields)
            default:
                self = .present([:])
            }
        }
    }

    static func read(from source: JSONValue?, legacyCharacter: Bool = false) -> [String: JSONValue]? {
        let table = StoredTable(container: source?.value(at: ["extensions", "tavern_helper"]))
        switch table {
        case .present(let fields):
            return fields["variables"]?.objectValue ?? [:]
        case .absent where legacyCharacter:
            return source?.value(at: ["extensions", "TavernHelper_characterScriptVariables"])?.objectValue
        case .absent:
            return nil
        }
    }
}

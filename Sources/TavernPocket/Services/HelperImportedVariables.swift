import Foundation

nonisolated struct HelperExtensionTable {
    let extensions: JSONValue?

    private func path(for key: String) -> [String] {
        if let records = extensions?["tavern_helper"]?.arrayValue,
           let index = records.lastIndex(where: { record in
               guard let pair = record.arrayValue, pair.count == 2 else { return false }
               return pair[0].stringValue == key
           }) {
            return ["tavern_helper", String(index), "1"]
        }
        return ["tavern_helper", key]
    }

    var scriptsPath: [String] { path(for: "scripts") }

    var characterScriptsPath: [String] {
        let path = scriptsPath
        return extensions?.value(at: path)?.arrayValue == nil ? ["TavernHelper_scripts"] : path
    }

    func variables(legacyCharacter: Bool) -> JSONValue? {
        if extensions?["tavern_helper"] != nil {
            return extensions?.value(at: path(for: "variables")) ?? .object([:])
        }
        return legacyCharacter ? extensions?["TavernHelper_characterScriptVariables"] : nil
    }
}

nonisolated enum HelperImportedVariables {
    static func read(from source: JSONValue?, legacyCharacter: Bool = false) -> [String: JSONValue]? {
        let table = HelperExtensionTable(extensions: source?["extensions"])
        guard let variables = table.variables(legacyCharacter: legacyCharacter) else { return nil }
        return variables.objectValue ?? (source?["extensions"]?["tavern_helper"] == nil ? nil : [:])
    }
}

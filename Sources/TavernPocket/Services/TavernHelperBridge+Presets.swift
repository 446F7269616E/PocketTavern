import Foundation

extension TavernHelperBridge {
    private enum PresetOperation: String {
        case read = "getPreset"
        case replace = "replacePreset"
        case patchHost = "saveHostPresetSettings"
    }

    func callPresetContent(_ method: String, arguments: [JSONValue], store: AppStore) throws -> JSONValue? {
        guard let operation = PresetOperation(rawValue: method) else { return nil }
        let preset = try loadedPreset(in: store)
        let replacement: ImportedPreset
        switch operation {
        case .patchHost:
            guard arguments.count == 2, let patches = arguments[0].arrayValue,
                  arguments[1]["presetID"]?.stringValue == preset.id.uuidString else {
                throw HelperBridgeError.unavailable(String(localized: "原预设已切换，设置未保存。"))
            }
            replacement = try HelperPresetAdapter.replacingHost(preset, patches: patches)
        case .read, .replace:
            let requestedName = arguments.first?.stringValue ?? "in_use"
            guard ["in_use", "current", preset.name].contains(requestedName) else {
                throw HelperBridgeError.unavailable(String(localized: "只能操作当前已加载的预设。请先选择对应预设。"))
            }
            let current = HelperPresetAdapter.value(preset)
            if operation == .read { return current }
            guard arguments.count >= 4,
                  arguments[3]["presetID"]?.stringValue == preset.id.uuidString,
                  let baseline = arguments[3]["baseline"] else {
                throw HelperBridgeError.unavailable(String(localized: "原预设已切换，请重新读取后再保存。"))
            }
            try validatePresetRenderOption(arguments[2])
            let proposed = try HelperPresetAdapter.merging(baseline: baseline, proposed: arguments[1], current: current)
            replacement = try HelperPresetAdapter.replacing(preset, with: proposed)
        }
        do { try store.savePresetEdits(replacement, replacing: preset) }
        catch {
            let message = String(localized: "保存预设脚本修改失败：\(error.localizedDescription)")
            store.statusMessage = message
            throw HelperBridgeError.unavailable(message)
        }
        return snapshot()
    }

    private func loadedPreset(in store: AppStore) throws -> ImportedPreset {
        guard let presetID = scopedPresetID(in: store),
              let preset = store.state.presets.first(where: { $0.id == presetID }) else {
            throw HelperBridgeError.unavailable(String(localized: "当前预设已切换或不存在。"))
        }
        return preset
    }

    private func validatePresetRenderOption(_ options: JSONValue) throws {
        guard let fields = options.objectValue,
              Set(fields.keys).isSubset(of: ["render"]),
              fields["render"] == nil || ["debounced", "immediate", "none"].contains(fields["render"]?.stringValue ?? "") else {
            throw HelperBridgeError.unavailable(String(localized: "预设 render 仅支持 debounced、immediate 或 none。"))
        }
    }
}

import Foundation

struct PluginManifest: Codable, Equatable, Sendable {
    var raw: JSONValue
    var name: String { raw["display_name"]?.stringValue ?? raw["name"]?.stringValue ?? String(localized: "未命名插件") }
    var version: String { raw["version"]?.stringValue ?? String(localized: "未标注") }
    var author: String { raw["author"]?.stringValue ?? String(localized: "未标注") }
    var javascript: String? { raw["js"]?.stringValue?.nonEmpty }
    var stylesheet: String? { raw["css"]?.stringValue?.nonEmpty }
    var requires: [String] { JSONValue.stringArray(raw["requires"]) }
    var dependencies: [String] { JSONValue.stringArray(raw["dependencies"]) }
}

enum PluginCompatibility: String, Codable, Sendable {
    case nativeData, nativeExtension, downloadOnly
    case legacyBrowserArchive = "tavernHelper"

    var title: String {
        switch self {
        case .nativeData: String(localized: "原生脚本 / 正则")
        case .nativeExtension: String(localized: "原生扩展桥")
        case .legacyBrowserArchive: String(localized: "酒馆助手原生适配")
        case .downloadOnly: String(localized: "已保存 · 需要适配")
        }
    }
}

struct InstalledPlugin: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var manifest: PluginManifest?
    var repositoryURL: String?
    var revision: String?
    var versionReference: String?
    var snapshotFolder: String?
    var enabled: Bool = false
    var compatibility: PluginCompatibility
    var issues: [String] = []
    var scripts: [TavernScript] = []
    var regexRules: [PluginRegexRule] = []
    var moduleSource: String?
    var settings: [String: JSONValue] = [:]
    var installedAt: Date = .now

    var canEnable: Bool { compatibility != .downloadOnly }
    var requiresExecutionAuthorization: Bool { AppEdition.allowsAuthorCode && (moduleSource != nil || !scripts.isEmpty) }
}

struct PluginRegexRule: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var raw: JSONValue
    var name: String { raw["scriptName"]?.stringValue ?? String(localized: "未命名正则") }
    var enabled: Bool { !(raw["disabled"]?.boolValue ?? false) }
    var placements: [Int] { raw["placement"]?.arrayValue?.compactMap(\.intValue) ?? [] }
}

struct PluginDownloadProgress: Sendable {
    var message: String
    var completedFiles: Int = 0
    var totalFiles: Int = 0
    var fraction: Double? { totalFiles > 0 ? Double(completedFiles) / Double(totalFiles) : nil }
}

struct PluginSnapshot: Sendable {
    var repositoryURL: String
    var revision: String
    var versionReference: String
    var files: [String: Data]
    var notices: [String]
    var standaloneFileName: String? = nil
}

struct PluginRuntimeResult: Sendable {
    var messages: [ChatMessage]
    var variables: [String: JSONValue]
    var logs: [String] = []
    var handled: Bool = false
    var error: String?
}

enum PluginError: LocalizedError {
    case invalidSourceURL
    case network(String)
    case unsupported(String)
    case invalidManifest
    case missingFile(String)
    case operationInProgress
    case storage(String)

    var errorDescription: String? {
        switch self {
        case .invalidSourceURL: String(localized: "请输入完整的 HTTPS 下载地址。")
        case let .network(message): String(localized: "下载失败：\(message)")
        case let .unsupported(message): message
        case .invalidManifest: String(localized: "插件缺少有效的 manifest.json。")
        case let .missingFile(path): String(localized: "插件快照缺少文件：\(path)")
        case .operationInProgress: String(localized: "已有插件正在下载，请稍后再试。")
        case let .storage(message): String(localized: "保存插件失败：\(message)")
        }
    }
}

extension TavernHelperConfiguration {
    /// Used only to migrate preferences saved in an older plugin record.
    @MainActor init(plugin: InstalledPlugin) {
        // A legacy plugin switch does not disable the new app-owned renderer.
        enabled = true
        renderHTML = plugin.settings["renderHTML"]?.boolValue ?? true
        runScripts = plugin.settings["runScripts"]?.boolValue ?? true
        allowExternalResources = plugin.settings["externalResources"]?.boolValue ?? true
    }

}

extension InstalledPlugin {
    /// Recognizes old archives; no built-in plugin is created or inserted now.
    static let legacyBuiltinHelperID = UUID(uuidString: "1C464107-D876-4C98-A9F3-54BF169D42CA")!
    var isLegacyBuiltinHelper: Bool { id == Self.legacyBuiltinHelperID }
}

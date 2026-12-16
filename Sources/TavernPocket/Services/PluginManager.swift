import Foundation
import CryptoKit
import Observation
import JavaScriptCore

@MainActor @Observable final class PluginManager {
    private let downloader = PluginSourceDownloader()
    private let adapter = PluginAdapter()
    private let runtime = NativePluginRuntime()
    private let resourcePersistence = PluginResourcePersistence()
    private static let authorizationKey = "PocketTavern.PluginExecutionApprovals.v1"
    private var executionApprovals = UserDefaults.standard.dictionary(forKey: authorizationKey) as? [String: String] ?? [:]
    @ObservationIgnored private var executionSignatures: [UUID: (fields: [String], digest: String)] = [:]
    private var operation: UUID?
    private var loadFailed = false
    private var legacyRuntimeRecord: InstalledPlugin?
    private(set) var legacyRuntimeConfiguration: TavernHelperConfiguration?

    private(set) var presentationRevision = 0
    private(set) var plugins: [InstalledPlugin] = [] {
        didSet { presentationRevision &+= 1 }
    }
    private(set) var isInstalling = false
    private(set) var progress: PluginDownloadProgress?
    var statusMessage: String?
    var lastErrorMessage: String?
    private(set) var lastRuntimeLogs: [String] = []

    func load() {
        lastErrorMessage = nil
        do {
            let records = try resourcePersistence.load()
            plugins = records.map(applyingExecutionAuthorization)
            let oldHelper = records.first { $0.compatibility == .legacyBrowserArchive && $0.enabled }
                ?? records.first(where: \.isLegacyBuiltinHelper)
            legacyRuntimeConfiguration = oldHelper.map { TavernHelperConfiguration(plugin: $0) }
            if let index = plugins.firstIndex(where: \.isLegacyBuiltinHelper) {
                let old = plugins[index]
                if old.scripts.isEmpty && old.regexRules.isEmpty {
                    // Keep a hidden migration backup until the new AppState has been saved.
                    // It is never inserted into the visible plugin library.
                    legacyRuntimeRecord = plugins.remove(at: index)
                } else {
                    plugins[index].name = String(localized: "迁移的脚本与正则")
                    plugins[index].compatibility = .nativeData
                    plugins[index].issues = [String(localized: "已保留旧版内置入口中的脚本与正则；运行设置已迁移至“聊天与脚本”。")]
                }
            }
            for index in plugins.indices where plugins[index].compatibility == .downloadOnly && plugins[index].manifest == nil
                && plugins[index].revision == nil && !plugins[index].scripts.isEmpty {
                plugins[index].compatibility = .nativeData
                plugins[index].issues = []
            }
            loadFailed = false
        } catch {
            loadFailed = true
            reportError(String(localized: "插件资料读取失败，原存档已保留：\(error.localizedDescription)"))
        }
    }

    var enabledScripts: [TavernScript] {
        plugins.filter { $0.enabled && $0.canEnable }.flatMap { plugin in
            plugin.scripts.map { script in
                var script = script
                script.id = "plugin:\(plugin.id.uuidString):\(script.id)"
                return script
            }
        }
    }

    func canImport(data: Data, fileName: String) -> Bool {
        (AppEdition.allowsAuthorCode && URL(fileURLWithPath: fileName).pathExtension.lowercased() == "zip")
            || adapter.canImport(data: data, fileName: fileName)
    }

    func importData(_ data: Data, fileName: String) throws {
        lastErrorMessage = nil
        do {
            try ensureWritable()
            guard !isInstalling else { throw PluginError.operationInProgress }
            var plugin: InstalledPlugin
            if AppEdition.allowsAuthorCode && URL(fileURLWithPath: fileName).pathExtension.lowercased() == "zip" {
                let files = try PluginArchiveReader().extract(data)
                plugin = try adapter.adapt(snapshot: .init(repositoryURL: "", revision: "local", versionReference: String(localized: "导入 ZIP"), files: files, notices: []))
                plugin.repositoryURL = nil
                plugin.revision = nil
                let folder = try saveSnapshot(files: files)
                plugin.snapshotFolder = folder
                do { plugin = try commit(plugin) } catch { removeSnapshot(folder); throw error }
            } else {
                plugin = try adapter.importData(data, fileName: fileName)
                plugin = try commit(plugin)
            }
            statusMessage = AppEdition.allowsAuthorCode
                ? String(localized: "已导入“\(plugin.name)”；开启插件后可使用其脚本或正则。")
                : String(localized: "已导入“\(plugin.name)”。")
        } catch { reportError(error.localizedDescription); throw error }
    }

    func importDirectory(at directory: URL) throws {
        guard AppEdition.allowsAuthorCode else { throw PluginError.unsupported(String(localized: "请选择正则 JSON 文件。")) }
        lastErrorMessage = nil
        do {
            try ensureWritable()
            guard !isInstalling else { throw PluginError.operationInProgress }
            let files = try PluginArchiveReader().normalize(readDirectory(directory))
            let snapshot = PluginSnapshot(repositoryURL: "", revision: "local", versionReference: String(localized: "本地目录"), files: files, notices: [])
            var plugin = try adapter.adapt(snapshot: snapshot)
            plugin.repositoryURL = nil
            plugin.revision = nil
            let folder = try saveSnapshot(files: files)
            plugin.snapshotFolder = folder
            do { plugin = try commit(plugin) }
            catch { removeSnapshot(folder); throw error }
            statusMessage = String(localized: "已导入插件目录“\(plugin.name)”。")
        } catch { reportError(error.localizedDescription); throw error }
    }

    func install(sourceURL: String) async -> InstalledPlugin? {
        await download(sourceURL: sourceURL, replacing: nil)
    }

    func update(_ plugin: InstalledPlugin) async {
        guard let repositoryURL = plugin.repositoryURL else { reportError(String(localized: "此插件没有远程更新地址。")); return }
        _ = await download(sourceURL: repositoryURL, replacing: plugin.id)
    }

    private func download(sourceURL: String, replacing id: UUID?) async -> InstalledPlugin? {
        guard AppEdition.allowsAuthorCode else { return nil }
        guard !isInstalling else { reportError(PluginError.operationInProgress.localizedDescription); return nil }
        do { try ensureWritable() }
        catch { reportError(error.localizedDescription); return nil }
        lastErrorMessage = nil
        let token = UUID()
        operation = token
        isInstalling = true
        progress = .init(message: String(localized: "正在连接下载地址…"))
        defer {
            if operation == token { isInstalling = false; operation = nil; progress = nil }
        }
        do {
            let source = try PluginRemoteSource(sourceURL)
            let snapshot = try await downloader.download(source) { [weak self] value in
                await self?.receiveProgress(value, operation: token)
            }
            try Task.checkCancellation()
            guard operation == token else { return nil }
            let existing: InstalledPlugin?
            if let id {
                guard let current = plugins.first(where: { $0.id == id }) else { throw ContentEditingError.changed }
                existing = current
            } else {
                existing = plugins.first { plugin in
                    plugin.repositoryURL.map(source.matches(storedAddress:)) == true
                }
            }
            if let existing, existing.revision == snapshot.revision {
                statusMessage = String(localized: "“\(existing.name)”已是当前最新版本。")
                return nil
            }
            var plugin = try adaptDownloadedSnapshot(snapshot)
            if let existing {
                plugin.id = existing.id
                plugin.name = existing.name
                let addsNativeModule = plugin.compatibility == .nativeExtension && existing.compatibility != .nativeExtension
                plugin.enabled = existing.enabled && plugin.canEnable && !addsNativeModule
                plugin.settings = existing.settings
                if snapshot.standaloneFileName?.hasSuffix(".js") == true, existing.scripts.count == 1, plugin.scripts.count == 1 {
                    plugin.scripts[0].id = existing.scripts[0].id
                    plugin.scripts[0].enabled = existing.scripts[0].enabled
                }
            }
            plugin = applyingExecutionAuthorization(plugin)
            progress = .init(message: String(localized: "保存插件快照…"))
            let folder = try saveSnapshot(files: snapshot.files)
            plugin.snapshotFolder = folder
            do { plugin = try commit(plugin, requiring: existing) }
            catch { removeSnapshot(folder); throw error }
            runtime.reset(plugin.id)
            if let oldFolder = existing?.snapshotFolder { removeSnapshot(oldFolder) }
            if plugin.canEnable {
                let action = existing == nil
                    ? String(localized: "已下载“\(plugin.name)”。")
                    : String(localized: "已更新“\(plugin.name)”。")
                let availability = plugin.enabled
                    ? String(localized: "已保留启用状态。")
                    : String(localized: "当前已停用。")
                statusMessage = "\(action)\n\(availability)"
            } else {
                statusMessage = String(localized: "已保存“\(plugin.name)”的最新快照；此插件需要额外适配。")
            }
            return existing == nil ? plugin : nil
        } catch is CancellationError {
            guard operation == token else { return nil }
            lastErrorMessage = nil
            statusMessage = String(localized: "插件下载已取消，原版本已保留。")
        } catch {
            guard operation == token else { return nil }
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                lastErrorMessage = nil
                statusMessage = String(localized: "插件下载已取消，原版本已保留。")
            } else { reportError(error.localizedDescription) }
        }
        return nil
    }

    private func adaptDownloadedSnapshot(_ snapshot: PluginSnapshot) throws -> InstalledPlugin {
        var plugin: InstalledPlugin
        if let name = snapshot.standaloneFileName {
            guard let data = snapshot.files[name] else { throw PluginError.missingFile(name) }
            plugin = try adapter.importData(data, fileName: name)
        } else {
            plugin = try adapter.adapt(snapshot: snapshot)
        }
        plugin.repositoryURL = snapshot.repositoryURL.nonEmpty
        plugin.revision = snapshot.revision
        plugin.versionReference = snapshot.versionReference
        return plugin
    }

    private func receiveProgress(_ value: PluginDownloadProgress, operation token: UUID) {
        if operation == token { progress = value }
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for plugin: InstalledPlugin, authorizingExecution: Bool = false) -> Bool {
        guard let index = plugins.firstIndex(where: { $0.id == plugin.id }) else { reportError(String(localized: "插件已不存在。")); return false }
        let current = plugins[index]
        guard !enabled || current.canEnable else { reportError(current.issues.first ?? String(localized: "此插件尚未完成本机适配。")); return false }
        let key = current.id.uuidString
        let previousApproval = executionApprovals[key]
        if enabled, current.requiresExecutionAuthorization {
            let revision = executionRevision(current)
            if authorizingExecution {
                guard current == plugin else { reportError(ContentEditingError.changed.localizedDescription); return false }
                executionApprovals[key] = revision
            } else if previousApproval != revision {
                reportError(String(localized: "请先确认此插件的运行权限。"))
                return false
            }
        } else if !enabled {
            executionApprovals[key] = nil
        }
        lastErrorMessage = nil
        let previousPlugins = plugins
        plugins[index].enabled = enabled
        do {
            try persist()
            UserDefaults.standard.set(executionApprovals, forKey: Self.authorizationKey)
            runtime.reset(plugin.id)
            guard plugins.contains(where: { $0.id == plugin.id && $0.enabled == enabled }) else {
                reportError(ContentEditingError.changed.localizedDescription)
                return false
            }
            return true
        } catch {
            executionApprovals[key] = previousApproval
            plugins = previousPlugins
            reportError(error.localizedDescription)
            return false
        }
    }

    private func executionRevision(_ plugin: InstalledPlugin) -> String {
        let fields = [plugin.repositoryURL ?? "", plugin.revision ?? "", plugin.compatibility.rawValue, plugin.moduleSource ?? ""]
            + plugin.scripts.flatMap { [$0.id, $0.content] }
        if let cached = executionSignatures[plugin.id], cached.fields == fields { return cached.digest }
        var hash = SHA256()
        for field in fields {
            hash.update(data: Data("\(field.utf8.count):".utf8))
            hash.update(data: Data(field.utf8))
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        executionSignatures[plugin.id] = (fields, digest)
        return digest
    }

    private func applyingExecutionAuthorization(_ record: InstalledPlugin) -> InstalledPlugin {
        guard record.enabled, record.requiresExecutionAuthorization else { return record }
        if let approval = executionApprovals[record.id.uuidString], approval == executionRevision(record) { return record }
        var plugin = record
        plugin.enabled = false
        return plugin
    }

    func allowsLoadedPluginScript(_ script: TavernScript, enabledOverride: Bool?) -> Bool {
        let fields = script.id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "plugin", let pluginID = UUID(uuidString: String(fields[1])),
              let plugin = plugins.first(where: { $0.id == pluginID && $0.enabled && $0.canEnable }) else { return false }
        return plugin.scripts.contains { candidate in
            candidate.id == fields[2] && candidate.content == script.content && (enabledOverride ?? candidate.enabled)
        }
    }

    func replaceSettings(_ settings: [String: JSONValue], pluginID: UUID) {
        guard let index = plugins.firstIndex(where: { $0.id == pluginID }) else { reportError(String(localized: "插件已不存在。")); return }
        lastErrorMessage = nil
        let previous = plugins[index].settings
        plugins[index].settings = settings
        do { try persist() }
        catch { plugins[index].settings = previous; reportError(error.localizedDescription) }
    }

    func setSetting(_ key: String, value: JSONValue, pluginID: UUID) {
        guard let index = plugins.firstIndex(where: { $0.id == pluginID }) else { reportError(String(localized: "插件已不存在。")); return }
        lastErrorMessage = nil
        let previous = plugins[index].settings
        plugins[index].settings[key] = value
        do { try persist() }
        catch { plugins[index].settings = previous; reportError(error.localizedDescription) }
    }

    /// Saves the native library record actually consumed at runtime. Repository
    /// snapshots remain provenance; editing never claims to publish upstream.
    func saveEditedContent(source: ItemContentSource, expected: JSONValue, replacement: JSONValue) throws {
        try ensureWritable()
        guard !isInstalling else { throw PluginError.operationInProgress }
        let pluginID: UUID
        switch source {
        case .pluginScript(let id, _), .pluginRegex(let id, _), .pluginModule(let id), .pluginManifest(let id): pluginID = id
        default: throw ContentEditingError.unavailable
        }
        guard let index = plugins.firstIndex(where: { $0.id == pluginID }) else { throw ContentEditingError.unavailable }
        let previous = plugins
        var plugin = plugins[index]
        switch source {
        case .pluginScript(_, let scriptID):
            guard let position = plugin.scripts.firstIndex(where: { $0.id == scriptID }), plugin.scripts[position].raw == expected else { throw ContentEditingError.changed }
            let content = replacement.stringValue ?? replacement["content"]?.stringValue
            guard let content else { throw ContentEditingError.invalid(String(localized: "脚本必须包含 content 文本，或保持为 JSON 文本值。")) }
            plugin.scripts[position].raw = replacement
            plugin.scripts[position].content = content
            if let name = replacement["name"]?.stringValue?.nonEmpty { plugin.scripts[position].name = name }
            if let info = replacement["info"]?.stringValue { plugin.scripts[position].info = info }
            // UUID/source/scope and explicit native enabled state are retained.
        case .pluginRegex(_, let ruleID):
            guard let position = plugin.regexRules.firstIndex(where: { $0.id == ruleID }), plugin.regexRules[position].raw == expected else { throw ContentEditingError.changed }
            guard replacement["findRegex"]?.stringValue != nil, replacement["replaceString"]?.stringValue != nil else { throw ContentEditingError.invalid(String(localized: "正则必须保留 findRegex 和 replaceString 文本字段。")) }
            plugin.regexRules[position].raw = replacement
        case .pluginModule:
            guard expected == plugin.moduleSource.map(JSONValue.string), let text = replacement.stringValue else { throw ContentEditingError.changed }
            try validateEditedNativeSource(text)
            let blocked = ScriptCapabilityScanner.blockedFeatures(in: text)
            guard blocked.isEmpty else { throw ContentEditingError.invalid(String(localized: "此原生扩展源码使用尚未适配的能力：\(blocked.joined(separator: "、"))。")) }
            plugin.moduleSource = text
        case .pluginManifest:
            guard plugin.manifest?.raw == expected, replacement.objectValue != nil else { throw ContentEditingError.changed }
            let runtimeFields = ["js", "css", "hooks", "requires", "dependencies", "generate_interceptor"]
            if runtimeFields.contains(where: { expected[$0] != replacement[$0] }) {
                guard let folder = plugin.snapshotFolder, folder.hasPrefix("PluginSnapshots/"), GitHubPluginDownloader.isSafeRelativePath(folder) else {
                    throw ContentEditingError.invalid(String(localized: "本机缺少此插件的完整文件包，无法重建清单入口与依赖；请先重新导入完整插件。"))
                }
                let directory = try baseURL().appendingPathComponent(folder, isDirectory: true)
                var files = try readDirectory(directory)
                files["manifest.json"] = try expected.prettyPrintedData()
                let isLegacyArchive = plugin.compatibility == .legacyBrowserArchive
                let original = try adapter.adapt(snapshot: PluginSnapshot(repositoryURL: plugin.repositoryURL ?? "", revision: plugin.revision ?? "local", versionReference: plugin.versionReference ?? String(localized: "本机编辑"), files: files, notices: []), allowsNativeModule: !isLegacyArchive)
                guard original.moduleSource == plugin.moduleSource else {
                    throw ContentEditingError.invalid(String(localized: "插件源码已有本机修改，重建清单会覆盖它。请先把两处修改合并到完整插件包，再重新导入。"))
                }
                files["manifest.json"] = try replacement.prettyPrintedData()
                let rebuilt = try adapter.adapt(snapshot: PluginSnapshot(repositoryURL: plugin.repositoryURL ?? "", revision: plugin.revision ?? "local", versionReference: plugin.versionReference ?? String(localized: "本机编辑"), files: files, notices: []), allowsNativeModule: !isLegacyArchive)
                if !isLegacyArchive {
                    guard rebuilt.canEnable, plugin.compatibility != .nativeExtension || rebuilt.compatibility == .nativeExtension else {
                        throw ContentEditingError.invalid(rebuilt.issues.joined(separator: "\n").nonEmpty ?? String(localized: "修改后的插件无法完成本机适配。"))
                    }
                    if rebuilt.compatibility == .nativeExtension && plugin.compatibility != .nativeExtension { plugin.enabled = false }
                    plugin.moduleSource = rebuilt.moduleSource
                    plugin.compatibility = rebuilt.compatibility
                    plugin.issues = rebuilt.issues
                }
            }
            plugin.manifest = PluginManifest(raw: replacement)
        default: throw ContentEditingError.unavailable
        }
        plugins[index] = applyingExecutionAuthorization(plugin)
        do { try persist() }
        catch { plugins = previous; throw error }
        runtime.reset(pluginID)
        lastErrorMessage = nil
    }

    private func validateEditedNativeSource(_ text: String) throws {
        guard let context = JSContext(), let source = JSStringCreateWithUTF8CString(text) else {
            throw ContentEditingError.invalid(String(localized: "无法创建 JavaScript 语法检查器。"))
        }
        defer { JSStringRelease(source) }
        var exception: JSValueRef?
        guard JSCheckScriptSyntax(context.jsGlobalContextRef, source, nil, 1, &exception) else {
            let message = exception.flatMap { JSValue(jsValueRef: $0, in: context)?.toString() } ?? String(localized: "未知语法错误")
            throw ContentEditingError.invalid(String(localized: "JavaScript 语法不正确：\(message)"))
        }
    }

    func remove(_ plugin: InstalledPlugin) {
        guard !isInstalling else { reportError(String(localized: "下载期间不能删除插件。")); return }
        guard plugins.contains(where: { $0.id == plugin.id }) else { reportError(String(localized: "插件已不存在。")); return }
        lastErrorMessage = nil
        let old = plugins
        do {
            try ensureWritable()
            let stored = try storedRecord(matching: plugin)
            let root = try baseURL()
            let item = RecycleBinItem(resourceID: plugin.id, kind: .plugins, title: plugin.name)
            try RecycleBinFiles.store(item, at: root) { target in
                var archived = plugin
                if let folder = plugin.snapshotFolder {
                    guard GitHubPluginDownloader.isSafeRelativePath(folder), folder.hasPrefix("PluginSnapshots/") else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let source = root.appendingPathComponent(folder, isDirectory: true)
                    if FileManager.default.fileExists(atPath: source.path) {
                        let snapshot = target.deletingLastPathComponent().appendingPathComponent("Snapshot", isDirectory: true)
                        try FileManager.default.copyItem(at: source, to: snapshot)
                    } else { archived.snapshotFolder = nil }
                }
                try JSONEncoder().encode(archived).write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            plugins.removeAll { $0.id == plugin.id }
            do { try persist(requiring: stored) }
            catch {
                try? RecycleBinFiles.removeFolder(item, at: root)
                throw error
            }
            runtime.reset(plugin.id)
            executionApprovals[plugin.id.uuidString] = nil
            executionSignatures[plugin.id] = nil
            UserDefaults.standard.set(executionApprovals, forKey: Self.authorizationKey)
            if let folder = plugin.snapshotFolder { removeSnapshot(folder) }
        } catch { plugins = old; reportError(error.localizedDescription) }
    }

    func restoreFromRecycleBin(_ item: RecycleBinItem) throws {
        guard item.kind == .plugins, !isInstalling else { throw ContentEditingError.unavailable }
        try ensureWritable()
        let root = try baseURL()
        let file = try RecycleBinFiles.check(item, at: root)
        var plugin = try JSONDecoder().decode(InstalledPlugin.self, from: Data(contentsOf: file))
        guard plugin.id == item.resourceID, !plugin.isLegacyBuiltinHelper else {
            throw ContentEditingError.changed
        }
        if let active = try resourcePersistence.currentRecords().first(where: { $0.id == plugin.id }) {
            plugin.snapshotFolder = active.snapshotFolder
            guard active == plugin else { throw ContentEditingError.changed }
            try RecycleBinFiles.removeFolder(item, at: root)
            return
        }
        let previous = plugins
        plugin.snapshotFolder = nil
        let snapshot = file.deletingLastPathComponent().appendingPathComponent("Snapshot", isDirectory: true)
        if FileManager.default.fileExists(atPath: snapshot.path) {
            plugin.snapshotFolder = try saveSnapshot(files: readDirectory(snapshot))
        }
        plugins.append(applyingExecutionAuthorization(plugin))
        do { try persist() }
        catch {
            plugins = previous
            if let folder = plugin.snapshotFolder { removeSnapshot(folder) }
            throw error
        }
        try RecycleBinFiles.removeFolder(item, at: root)
        runtime.reset(plugin.id)
    }

    func resolvedRegexRules(additionalScripts: [JSONValue] = [], enabledOverrides: [String: Bool] = [:]) -> [PluginRegexRule] {
        var rules = plugins.filter { $0.enabled && $0.canEnable }.flatMap { plugin in
            plugin.regexRules.map { rule in
                var rule = rule
                rule.id = "plugin:\(plugin.id.uuidString):\(rule.id)"
                var raw = rule.raw.objectValue ?? [:]
                raw["id"] = .string(rule.id); raw["_tp_scope"] = .string("global")
                rule.raw = .object(raw)
                return rule
            }
        }
        rules += additionalScripts.flatMap { adapter.regexRules(from: $0) }
        rules = rules.map { rule in
            guard let enabled = enabledOverrides[rule.id], var raw = rule.raw.objectValue else { return rule }
            raw["disabled"] = .bool(!enabled)
            return PluginRegexRule(id: rule.id, raw: .object(raw))
        }
        let order = ["global": 0, "preset": 1, "character": 2]
        return rules.enumerated().sorted {
            let left = order[$0.element.raw["_tp_scope"]?.stringValue ?? "global"] ?? 0
            let right = order[$1.element.raw["_tp_scope"]?.stringValue ?? "global"] ?? 0
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    func transform(text: String, placement: Int, isPrompt: Bool = false, additionalScripts: [JSONValue] = [], isMarkdown: Bool = false, depth: Int? = nil, enabledOverrides: [String: Bool] = [:], isEdit: Bool = false, macros: [String: String] = [:],
                   log: ChatGenerationLog? = nil, messageID: UUID? = nil) -> String {
        PluginRegexRuntime.transform(text, rules: resolvedRegexRules(additionalScripts: additionalScripts, enabledOverrides: enabledOverrides),
                                     placement: placement, isPrompt: isPrompt, isMarkdown: isMarkdown,
                                     depth: depth, isEdit: isEdit, macros: macros, log: log, phase: "display", messageID: messageID)
    }

    func removeConversation(_ id: UUID) { runtime.removeConversation(id) }

    func dispatch(event: String, conversation: Conversation, character: ImportedCharacter?, userName: String,
                  log: ChatGenerationLog? = nil) -> PluginRuntimeResult {
        invoke(event: event, command: nil, conversation: conversation, character: character, userName: userName, log: log)
    }

    func executeSlash(_ command: String, conversation: Conversation, character: ImportedCharacter?, userName: String) -> PluginRuntimeResult {
        invoke(event: nil, command: command, conversation: conversation, character: character, userName: userName)
    }

    private func invoke(event: String?, command: String?, conversation: Conversation, character: ImportedCharacter?,
                        userName: String, log: ChatGenerationLog? = nil) -> PluginRuntimeResult {
        guard AppEdition.allowsAuthorCode else {
            return PluginRuntimeResult(messages: conversation.messages, variables: conversation.variables)
        }
        var current = conversation
        var combined = PluginRuntimeResult(messages: conversation.messages, variables: conversation.variables)
        let activeIDs = plugins.filter { $0.enabled && $0.compatibility == .nativeExtension }.map(\.id)
        var settingsChanged = false
        for id in activeIDs {
            guard let index = plugins.firstIndex(where: { $0.id == id }) else { continue }
            let plugin = plugins[index]
            let before = log?.isRecording == true ? current : nil
            let (result, settings) = runtime.invoke(plugin: plugin, event: event, command: command, conversation: current, character: character, userName: userName)
            combined.logs += result.logs.map { "[\(plugin.name)] \($0)" }
            let source = "\(event ?? "") · \(plugin.name)"
            if let log, result.handled || !result.logs.isEmpty || result.error != nil || settings != plugin.settings {
                let receipt: JSONValue = .object([
                    "id": .string(id.uuidString), "handled": .bool(result.handled),
                    "settings_changed": .bool(settings != plugin.settings), "logs": .array(result.logs.map(JSONValue.string)),
                    "error": result.error.map(JSONValue.string) ?? .null
                ])
                log.record(.plugin, name: source, content: receipt.prettyPrintedString())
            }
            if let error = result.error {
                combined.error = "\(plugin.name)：\(error)"
                runtime.reset(plugin.id)
                // A failing enabled module is stopped until the user enables it again.
                plugins[index].enabled = false
                settingsChanged = true
                continue
            }
            current.messages = result.messages
            current.variables = result.variables
            if let before { log?.recordConversationChanges(.plugin, name: source, from: before, to: current) }
            combined.handled = combined.handled || result.handled
            if settings != plugins[index].settings { plugins[index].settings = settings; settingsChanged = true }
            if command != nil && result.handled { break }
        }
        combined.messages = current.messages
        combined.variables = current.variables
        lastRuntimeLogs = combined.logs
        if settingsChanged {
            do { try persist() }
            catch { combined.error = error.localizedDescription }
        }
        if let error = combined.error { reportError(error) }
        return combined
    }

    @discardableResult
    private func commit(_ plugin: InstalledPlugin, requiring expected: InstalledPlugin? = nil) throws -> InstalledPlugin {
        let expectedOnDisk = try expected.map(storedRecord(matching:))
        var plugin = plugin
        plugin.name = ItemNaming.unique(plugin.name, existing: plugins.filter { $0.id != plugin.id }.map(\.name),
                                        fallback: String(localized: "未命名插件"))
        let old = plugins
        if let index = plugins.firstIndex(where: { $0.id == plugin.id }) { plugins[index] = plugin }
        else { plugins.append(plugin) }
        do { try persist(requiring: expectedOnDisk) }
        catch { plugins = old; throw error }
        return plugin
    }

    func cancelForRecovery() {
        operation = nil; isInstalling = false; progress = nil
        runtime.resetAll()
    }

    static func resetExecutionApprovals() {
        UserDefaults.standard.removeObject(forKey: authorizationKey)
    }

    func clearForRecovery() {
        cancelForRecovery()
        plugins = []; legacyRuntimeRecord = nil; legacyRuntimeConfiguration = nil
        lastRuntimeLogs = []; statusMessage = nil; lastErrorMessage = nil; loadFailed = false
        executionApprovals = [:]
        executionSignatures = [:]
        Self.resetExecutionApprovals()
        resourcePersistence.reset()
    }

    private func reportError(_ message: String) {
        statusMessage = message
        lastErrorMessage = message
    }

    private func ensureWritable() throws {
        if loadFailed { throw PluginError.storage(String(localized: "插件存档尚未成功读取，停止覆盖原资料。")) }
    }

    private func storedRecord(matching plugin: InstalledPlugin) throws -> InstalledPlugin {
        guard let record = try resourcePersistence.currentRecords().first(where: { $0.id == plugin.id }),
              applyingExecutionAuthorization(record) == plugin else { throw ContentEditingError.changed }
        return record
    }

    private func persist(requiring expected: InstalledPlugin? = nil) throws {
        try ensureWritable()
        let records = plugins + (legacyRuntimeRecord.map { [$0] } ?? [])
        let saved = try resourcePersistence.save(records, requiring: expected)
        let retained = Set(saved.map(\.id))
        for plugin in plugins where !retained.contains(plugin.id) {
            runtime.reset(plugin.id)
            if let folder = plugin.snapshotFolder { removeSnapshot(folder) }
        }
        plugins = saved.filter { $0.id != legacyRuntimeRecord?.id }.map(applyingExecutionAuthorization)
        if let legacyRuntimeRecord, !retained.contains(legacyRuntimeRecord.id) { self.legacyRuntimeRecord = nil }
    }

    private func baseURL() throws -> URL {
        try AppResourcePaths.documentsDirectory(create: true)
    }

    func refreshExternalResources() {
        guard !loadFailed else { return }
        do {
            let records = try resourcePersistence.currentRecords()
            let retained = Set(records.map(\.id))
            for plugin in plugins where !retained.contains(plugin.id) {
                runtime.reset(plugin.id)
                if let folder = plugin.snapshotFolder { removeSnapshot(folder) }
            }
            let visible = records.filter { $0.id != legacyRuntimeRecord?.id }.map(applyingExecutionAuthorization)
            if visible != plugins { runtime.resetAll(); plugins = visible }
            if let legacyRuntimeRecord, !retained.contains(legacyRuntimeRecord.id) { self.legacyRuntimeRecord = nil }
        } catch { reportError(error.localizedDescription) }
    }

    private func saveSnapshot(files: [String: Data]) throws -> String {
        let folder = "PluginSnapshots/" + UUID().uuidString
        let directory = try baseURL().appendingPathComponent(folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (path, data) in files {
                guard GitHubPluginDownloader.isSafeRelativePath(path) else { throw PluginError.unsupported(String(localized: "无效文件路径。")) }
                let destination = directory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            }
        } catch { try? FileManager.default.removeItem(at: directory); throw error }
        return folder
    }

    private func removeSnapshot(_ folder: String) {
        guard folder.hasPrefix("PluginSnapshots/"), GitHubPluginDownloader.isSafeRelativePath(folder), let base = try? baseURL() else { return }
        try? FileManager.default.removeItem(at: base.appendingPathComponent(folder, isDirectory: true))
    }

    private func readDirectory(_ directory: URL) throws -> [String: Data] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { throw PluginError.invalidManifest }
        var files: [String: Data] = [:]
        var bytes = 0
        let prefix = directory.standardizedFileURL.path + "/"
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { throw PluginError.unsupported(String(localized: "插件路径超出所选目录。")) }
            let relative = String(path.dropFirst(prefix.count))
            guard GitHubPluginDownloader.isSafeRelativePath(relative) else { throw PluginError.unsupported(String(localized: "无效文件路径。")) }
            bytes += values.fileSize ?? 0
            guard files.count < 3_000, (values.fileSize ?? 0) <= 32 * 1_024 * 1_024, bytes <= 128 * 1_024 * 1_024 else {
                throw PluginError.unsupported(String(localized: "插件目录超过文件数量或大小限制。"))
            }
            files[relative] = try Data(contentsOf: url)
        }
        return files
    }
}

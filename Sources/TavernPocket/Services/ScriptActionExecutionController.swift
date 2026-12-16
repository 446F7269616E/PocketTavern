import Foundation
import Observation

/// One lock per store/runtime covers the action strip and every native menu.
/// Leaving a surface revokes its feedback lease, not an author's in-flight work.
@MainActor @Observable final class ScriptActionExecutionController {
    nonisolated struct RuntimeDemand: Identifiable, Equatable, Sendable {
        let id: UUID
        let scriptID: String
    }

    nonisolated private struct RuntimeKey: Hashable {
        let conversationID: UUID
        let presetID: UUID?
    }
    private final class StoreEntry {
        weak var store: AppStore?
        var controllers: [RuntimeKey: ScriptActionExecutionController] = [:]
        init(store: AppStore) { self.store = store }
    }
    private struct Operation {
        let requestID: UUID
        let scriptID: String
        let name: String
    }

    private static var stores: [ObjectIdentifier: StoreEntry] = [:]
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let context: HelperRuntimeContext
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var surfaces: Set<UUID> = []
    @ObservationIgnored private var feedbackSurfaces: Set<UUID> = []
    private var operation: Operation?
    private(set) var runtimeDemand: RuntimeDemand?
    private var feedback: ScriptActionFeedback?
    private(set) var feedbackRevision = 0

    static func shared(store: AppStore, context: HelperRuntimeContext) -> ScriptActionExecutionController {
        stores = stores.filter { $0.value.store != nil }
        let storeID = ObjectIdentifier(store)
        let entry = stores[storeID] ?? StoreEntry(store: store)
        stores[storeID] = entry
        entry.controllers = entry.controllers.filter { key, controller in
            controller.task != nil || (key.presetID.map { id in store.state.presets.contains { $0.id == id } }
                ?? store.state.conversations.contains { $0.id == key.conversationID })
        }
        let key = RuntimeKey(conversationID: context.conversationID, presetID: context.presetID)
        if let controller = entry.controllers[key] { return controller }
        let controller = ScriptActionExecutionController(store: store, context: context)
        entry.controllers[key] = controller
        return controller
    }

    private init(store: AppStore, context: HelperRuntimeContext) {
        self.store = store
        self.context = .init(conversationID: context.conversationID, presetID: context.presetID)
    }

    var isRunning: Bool { operation != nil }
    var runningName: String? { operation?.name }

    func isRunning(scriptID: String, name: String) -> Bool {
        operation?.scriptID == scriptID && operation?.name == name
    }

    func attach(_ surfaceID: UUID) { surfaces.insert(surfaceID) }
    func detach(_ surfaceID: UUID) {
        surfaces.remove(surfaceID)
        feedbackSurfaces.remove(surfaceID)
    }

    func feedback(for surfaceID: UUID) -> ScriptActionFeedback? {
        guard let feedback, feedbackSurfaces.contains(surfaceID) else { return nil }
        return feedback
    }

    /// Reserve synchronously so a second button/menu tap cannot start an action
    /// before the task begins. Only a settled execution receipt releases it.
    @discardableResult func perform(scriptID: String, name: String) -> Bool {
        guard operation == nil, let store else { return false }
        let requestID = UUID()
        let operation = Operation(requestID: requestID, scriptID: scriptID, name: name)
        self.operation = operation
        // Merely displaying imported button metadata never starts a browser.
        // Its page-owned host exists only for this explicit execution lease.
        runtimeDemand = RuntimeDemand(id: requestID, scriptID: scriptID)
        feedback = nil
        feedbackSurfaces.removeAll()
        let recoveryRevision = store.recoveryRevision
        let scopeKeys = ScriptActionVariableSnapshot.scopeKeys(store: store, context: context, scriptID: scriptID)
        let before = ScriptActionVariableSnapshot.capture(store: store, context: context, scopeKeys: scopeKeys)
        task = Task { @MainActor [weak self, weak store] in
            guard let self else { return }
            guard let store else {
                self.release(operation)
                return
            }
            do {
                guard !store.isRecovering, before != nil else {
                    throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
                }
                let result = try await HelperRuntimeEventHub.shared.performScriptButton(
                    store: store, conversationID: self.context.conversationID,
                    scriptID: scriptID, name: name, requestID: requestID, presetID: self.context.presetID)
                guard self.operation?.requestID == requestID else { return }
                guard result.requestID == requestID, result.handled >= 0,
                      store.recoveryRevision == recoveryRevision, !store.isRecovering,
                      let after = ScriptActionVariableSnapshot.capture(store: store, context: self.context, scopeKeys: scopeKeys),
                      before?.hasSameRuntime(as: after) == true else {
                    throw HelperBridgeError.unavailable(String(localized: "运行环境已改变，无法确认本次操作结果。"))
                }
                self.finish(operation, feedback: .init(name: name, result: result, variablesChanged: before != after))
            } catch {
                guard self.operation?.requestID == requestID else { return }
                let after = store.recoveryRevision == recoveryRevision && !store.isRecovering
                    ? ScriptActionVariableSnapshot.capture(store: store, context: self.context, scopeKeys: scopeKeys) : nil
                let changed = before.flatMap { value in after.flatMap { value.hasSameRuntime(as: $0) ? value != $0 : nil } }
                self.finish(operation, feedback: .init(name: name, error: error, variablesChanged: changed))
            }
        }
        return true
    }

    private func finish(_ completed: Operation, feedback: ScriptActionFeedback) {
        guard operation?.requestID == completed.requestID else { return }
        feedbackSurfaces = surfaces
        self.feedback = feedback
        release(completed)
        feedbackRevision &+= 1
        if feedback.isFailure, let store {
            store.appendHelperLog(([feedback.title] + feedback.details).joined(separator: " "))
        }
    }

    private func release(_ completed: Operation) {
        guard operation?.requestID == completed.requestID else { return }
        if runtimeDemand?.id == completed.requestID { runtimeDemand = nil }
        operation = nil
        task = nil
    }
}

/// Compare only stored variables, without dumping content or treating a changed
/// message body, selected version, or event delivery as a variable update.
nonisolated private struct ScriptActionVariableSnapshot: Equatable {
    let characterID: UUID?
    let selectedPresetID: UUID?
    let chat: [String: JSONValue]?
    let messages: [String: [String: JSONValue]]
    let scopes: [String: [String: JSONValue]]

    @MainActor static func scopeKeys(store: AppStore, context: HelperRuntimeContext, scriptID: String) -> Set<String> {
        var keys: Set<String> = ["global", "script:\(scriptID)"]
        if let characterID = store.state.conversations.first(where: { $0.id == context.conversationID })?.characterID,
           context.presetID == nil { keys.insert("character:\(characterID.uuidString)") }
        if let presetID = context.presetID ?? store.sourcePreset(for: context.conversationID)?.id { keys.insert("preset:\(presetID.uuidString)") }
        let scripts: [TavernScript]
        if let presetID = context.presetID { scripts = store.activePresetScripts(presetID: presetID) }
        else { scripts = store.runtimeScriptProjection(conversationID: context.conversationID).all }
        for script in scripts {
            keys.insert("script:\(script.id)")
        }
        return keys
    }

    @MainActor static func capture(store: AppStore, context: HelperRuntimeContext, scopeKeys: Set<String>) -> Self? {
        let conversation = context.presetID == nil
            ? store.state.conversations.first { $0.id == context.conversationID } : nil
        guard context.presetID.map({ id in store.state.presets.contains { $0.id == id } }) ?? (conversation != nil) else { return nil }
        var messages: [String: [String: JSONValue]] = [:]
        for message in conversation?.messages ?? [] {
            if let variants = message.variants, !variants.isEmpty {
                for variant in variants {
                    let values = variant.id == message.activeVariantID ? message.helperData : variant.helperData
                    if let values { messages["\(message.id):\(variant.id)"] = values }
                }
            } else if let values = message.helperData { messages["\(message.id):\(message.id)"] = values }
        }
        if let pending = store.pendingGenerationVariables(conversationID: context.conversationID),
           context.presetID == nil { messages["\(pending.messageID):\(pending.variantID)"] = pending.data }
        return .init(characterID: conversation?.characterID, selectedPresetID: context.presetID ?? store.sourcePreset(for: context.conversationID)?.id,
                     chat: conversation?.variables,
                     messages: messages, scopes: store.state.helperVariables.filter {
            scopeKeys.contains($0.key) || $0.key.hasPrefix("extension:")
        })
    }

    func hasSameRuntime(as other: Self) -> Bool {
        characterID == other.characterID && selectedPresetID == other.selectedPresetID
    }
}

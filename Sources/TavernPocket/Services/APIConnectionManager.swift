import Foundation
import Observation

@MainActor @Observable final class APIConnectionManager {
    private struct CatalogOperation {
        let id = UUID()
        let startedAt = Date.now
    }

    private var states: [UUID: APIConnectionState] = [:]
    @ObservationIgnored private var operations: [UUID: CatalogOperation] = [:]
    @ObservationIgnored private var requests: [UUID: Task<[APIModel], Error>] = [:]
    @ObservationIgnored private var previousStates: [UUID: APIConnectionState] = [:]
    @ObservationIgnored private var generationOperations: [UUID: [UUID: Date]] = [:]

    func state(for id: UUID) -> APIConnectionState { states[id] ?? .init() }

    /// Drafts can copy settled results without inheriting an in-flight operation
    /// they do not own. The live shared state remains available through state().
    func settledState(for id: UUID) -> APIConnectionState {
        if state(for: id).status == .connecting { return previousStates[id] ?? .init() }
        return state(for: id)
    }

    func cancelConnection(_ id: UUID) {
        // A task that has just completed can still return its value after
        // cancel(). Revoke ownership first so that result cannot settle a
        // connection the user has already cancelled.
        guard let request = requests.removeValue(forKey: id) else { return }
        operations[id] = nil
        request.cancel()
        if let previous = previousStates.removeValue(forKey: id) { states[id] = previous }
    }

    func adopt(_ state: APIConnectionState, for id: UUID) {
        guard state.status != .connecting else { return }
        if states[id] == nil { states[id] = state }
        else { mergeResults(state, for: id) }
    }

    /// Saving an unchanged configuration may contribute a newer draft result,
    /// while shared catalog requests and generation tokens keep their lifetime.
    func mergeResults(_ incoming: APIConnectionState, for id: UUID) {
        guard incoming.status != .connecting else { return }
        var settled = settledState(for: id)
        var changed = false
        if let rejection = incoming.authenticationRejectedAt,
           rejection > (settled.authenticationRejectedAt ?? .distantPast) {
            settled.authenticationRejectedAt = rejection
            revokeOperations(for: id, startedOnOrBefore: rejection)
            if (settled.validationStartedAt ?? .distantPast) <= rejection {
                if case .failed = incoming.status { settled.status = incoming.status }
                else { settled.status = .unknown }
                settled.checkedAt = max(settled.checkedAt ?? .distantPast, rejection)
                settled.permitsGenerationRetry = false
                settled.retryValidationUpdatedAt = rejection
            }
            changed = true
        }
        if let updatedAt = incoming.modelsUpdatedAt, updatedAt > (settled.modelsUpdatedAt ?? .distantPast) {
            settled.models = incoming.models
            settled.modelsUpdatedAt = updatedAt
            changed = true
        }
        let verifiedAfterRejection = settled.authenticationRejectedAt.map { rejection in
            (incoming.validationStartedAt ?? .distantPast) > rejection
        } ?? true
        let acceptsStatus = incoming.status.isConnected ? verifiedAfterRejection : !settled.status.isConnected
        if acceptsStatus, let checkedAt = incoming.checkedAt, checkedAt > (settled.checkedAt ?? .distantPast) {
            settled.status = incoming.status
            settled.checkedAt = checkedAt
            if incoming.status.isConnected, let startedAt = incoming.validationStartedAt {
                settled.validationStartedAt = max(settled.validationStartedAt ?? .distantPast, startedAt)
            }
            changed = true
        }
        if let updatedAt = incoming.retryValidationUpdatedAt,
           updatedAt > (settled.retryValidationUpdatedAt ?? .distantPast),
           (incoming.permitsGenerationRetry ? verifiedAfterRejection : !settled.status.isConnected) {
            settled.permitsGenerationRetry = incoming.permitsGenerationRetry
            settled.retryValidationUpdatedAt = updatedAt
            changed = true
        }
        guard changed else { return }
        storeSettled(settled, for: id)
    }

    func invalidate(_ id: UUID) {
        revokeAllOperations(for: id)
        previousStates[id] = nil
        states[id] = nil
    }

    func connect(profile: APIProfile, apiKey: String, previewID: UUID? = nil) async {
        guard !Task.isCancelled else { return }
        if !profile.compatibilitySettings.modelCatalog.requestsCatalog {
            cancelConnection(profile.id)
            var configured = settledState(for: profile.id)
            do {
                let endpoint = try APIEndpoint(profile: profile)
                guard !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw APIClientError.invalidConfiguration(String(localized: "请先填写模型 ID，再检查手动配置。"))
                }
                var request = URLRequest(url: endpoint.baseURL)
                try profile.applyAuthentication(to: &request, apiKey: apiKey)
                if !configured.status.isConnected { configured.status = .manualConfigured }
            } catch { configured.status = .failed(error.localizedDescription) }
            configured.checkedAt = .now
            storeSettled(configured, for: profile.id)
            return
        }
        requests[profile.id]?.cancel()
        let operation = CatalogOperation()
        operations[profile.id] = operation
        let current = state(for: profile.id)
        let previous = current.status == .connecting ? (previousStates[profile.id] ?? .init()) : current
        previousStates[profile.id] = previous
        states[profile.id, default: .init()].status = .connecting
        let request = Task { try await APIClient().listModels(profile: profile, apiKey: apiKey, previewID: previewID) }
        requests[profile.id] = request
        defer {
            if operations[profile.id]?.id == operation.id {
                operations[profile.id] = nil
                requests[profile.id] = nil
                previousStates[profile.id] = nil
            }
        }
        do {
            let models = try await withTaskCancellationHandler {
                try await request.value
            } onCancel: {
                request.cancel()
            }
            try Task.checkCancellation()
            guard operations[profile.id]?.id == operation.id else { return }
            var verified = settledState(for: profile.id)
            let now = Date.now
            verified.models = models
            verified.modelsUpdatedAt = now
            verified.status = models.isEmpty ? .catalogEmpty : .catalogAvailable
            verified.checkedAt = now
            verified.permitsGenerationRetry = true
            verified.retryValidationUpdatedAt = now
            verified.validationStartedAt = max(verified.validationStartedAt ?? .distantPast, operation.startedAt)
            states[profile.id] = verified
        } catch {
            guard operations[profile.id]?.id == operation.id else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                states[profile.id] = previousStates[profile.id] ?? previous
                return
            }
            if Self.isAuthenticationFailure(error) {
                rejectAuthentication(for: profile.id, error: error)
                return
            }
            var settled = settledState(for: profile.id)
            guard !settled.status.isConnected else {
                states[profile.id] = settled
                return
            }
            if case let APIClientError.server(status, _) = error, [404, 405, 501].contains(status) {
                settled.status = .catalogUnsupported
            } else {
                settled.status = .failed(error.localizedDescription)
            }
            settled.checkedAt = .now
            states[profile.id] = settled
        }
    }

    func beginGeneration(profileID: UUID) -> UUID {
        let token = UUID()
        generationOperations[profileID, default: [:]][token] = .now
        return token
    }

    func recordGeneration(profileID: UUID, operationID: UUID, error: Error? = nil) {
        guard let startedAt = generationOperations[profileID]?.removeValue(forKey: operationID) else { return }
        if generationOperations[profileID]?.isEmpty == true { generationOperations[profileID] = nil }
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        if let error {
            if Self.isAuthenticationFailure(error) { rejectAuthentication(for: profileID, error: error) }
            return
        }
        var verified = settledState(for: profileID)
        let now = Date.now
        verified.status = .available
        verified.checkedAt = now
        verified.permitsGenerationRetry = true
        verified.retryValidationUpdatedAt = now
        verified.validationStartedAt = max(verified.validationStartedAt ?? .distantPast, startedAt)
        storeSettled(verified, for: profileID)
    }

    private func storeSettled(_ settled: APIConnectionState, for id: UUID) {
        if operations[id] != nil, state(for: id).status == .connecting {
            previousStates[id] = settled
            var loading = settled
            loading.status = .connecting
            states[id] = loading
        } else {
            previousStates[id] = nil
            states[id] = settled
        }
    }

    private func rejectAuthentication(for id: UUID, error: Error) {
        var rejected = settledState(for: id)
        let now = Date.now
        rejected.status = .failed(error.localizedDescription)
        rejected.checkedAt = now
        rejected.permitsGenerationRetry = false
        rejected.retryValidationUpdatedAt = now
        rejected.authenticationRejectedAt = now
        revokeAllOperations(for: id)
        storeSettled(rejected, for: id)
    }

    private func revokeAllOperations(for id: UUID) {
        operations[id] = nil
        requests.removeValue(forKey: id)?.cancel()
        generationOperations[id] = nil
    }

    private func revokeOperations(for id: UUID, startedOnOrBefore date: Date) {
        if let operation = operations[id], operation.startedAt <= date {
            operations[id] = nil
            requests.removeValue(forKey: id)?.cancel()
        }
        generationOperations[id] = generationOperations[id]?.filter { $0.value > date }
        if generationOperations[id]?.isEmpty == true { generationOperations[id] = nil }
    }

    private static func isAuthenticationFailure(_ error: Error) -> Bool {
        if case let APIClientError.server(status, _) = error { return status == 401 }
        return false
    }

}

extension APIClient {
    func listModels(profile: APIProfile, apiKey: String, previewID: UUID? = nil) async throws -> [APIModel] {
        let base = try APIEndpoint(profile: profile)
        let recipient = try ModelServiceRecipient(profile: profile)
        var cursor: String?
        var models: [APIModel] = []
        var seenCursors: Set<String> = []
        repeat {
            try Task.checkCancellation()
            guard var components = URLComponents(url: base.url(for: "models"), resolvingAgainstBaseURL: false) else {
                throw APIClientError.invalidEndpoint
            }
            switch profile.provider {
            case .anthropic:
                components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
                if let cursor { components.queryItems?.append(.init(name: "after_id", value: cursor)) }
            case .gemini:
                components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
                if let cursor { components.queryItems?.append(.init(name: "pageToken", value: cursor)) }
            case .openAICompatible: break
            }
            guard let url = components.url else { throw APIClientError.invalidEndpoint }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            try profile.applyAuthentication(to: &request, apiKey: apiKey)
            let raw = try JSONValue.decode(data: await perform(request, recipient: recipient, previewID: previewID))
            try Task.checkCancellation()
            let rows: [JSONValue]
            if let values = raw[profile.provider == .gemini ? "models" : "data"]?.arrayValue {
                rows = values
            } else if profile.provider == .gemini, raw.objectValue?.isEmpty == true {
                // Empty repeated fields can be omitted by the Gemini REST API.
                rows = []
            } else { throw APIClientError.invalidResponse }
            for row in rows {
                if profile.provider == .gemini {
                    guard row["supportedGenerationMethods"]?.arrayValue?.contains(.string("generateContent")) == true,
                          let name = row["name"]?.stringValue else { continue }
                    let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
                    guard !id.isEmpty else { continue }
                    models.append(.init(id: id, name: row["displayName"]?.stringValue ?? id,
                                        thinking: APIModelThinkingCapability(modelID: id, model: row, isGemini: true)))
                } else if let id = row["id"]?.stringValue, !id.isEmpty {
                    guard row["lifecycle"]?.stringValue != "retired" else { continue }
                    models.append(.init(id: id, name: row["display_name"]?.stringValue ?? row["name"]?.stringValue ?? id,
                                        thinking: profile.provider == .anthropic ? APIModelThinkingCapability(modelID: id, model: row) : nil))
                }
            }
            switch profile.provider {
            case .gemini: cursor = raw["nextPageToken"]?.stringValue?.nonEmpty
            case .anthropic:
                if raw["has_more"]?.boolValue == true {
                    guard let next = raw["last_id"]?.stringValue?.nonEmpty else { throw APIClientError.invalidResponse }
                    cursor = next
                } else { cursor = nil }
            case .openAICompatible: cursor = nil
            }
            if let cursor, !seenCursors.insert(cursor).inserted { throw APIClientError.invalidResponse }
            guard seenCursors.count < 100 else { throw APIClientError.invalidResponse }
        } while cursor != nil
        var seen: Set<String> = []
        return models.filter { seen.insert($0.id).inserted }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

nonisolated struct APIEndpoint {
    let baseURL: URL
    init(profile: APIProfile) throws {
        guard var components = URLComponents(string: profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query?.isEmpty != false, components.fragment?.isEmpty != false else { throw APIClientError.invalidEndpoint }
        components.scheme = components.scheme?.lowercased()
        components.host = host.lowercased()
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var hadResource = false
        if profile.provider == .gemini, path.hasSuffix(":generateContent") || path.hasSuffix(":streamGenerateContent") {
            if let range = path.range(of: "models/", options: .backwards), range.lowerBound == path.startIndex || path[path.index(before: range.lowerBound)] == "/" {
                path = String(path[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                hadResource = true
            }
        }
        for resource in ["chat/completions", "messages", "models"] {
            if path == resource { path = ""; hadResource = true; break }
            if path.hasSuffix("/" + resource) { path = String(path.dropLast(resource.count + 1)); hadResource = true; break }
        }
        if path.isEmpty && !hadResource { path = profile.provider == .gemini ? "v1beta" : "v1" }
        components.path = "/" + path
        components.queryItems = nil
        components.fragment = nil
        guard let url = components.url else { throw APIClientError.invalidEndpoint }
        baseURL = url
    }
    func url(for resource: String) -> URL { baseURL.appendingPathComponent(resource) }
}

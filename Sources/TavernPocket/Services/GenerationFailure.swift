import Foundation

/// Actionable, credential-free explanations shared by the alert and archived
/// partial message. Remote details have already passed request-key redaction.
nonisolated enum GenerationFailure {
    static func message(for error: Error) -> String {
        if let error = error as? APIClientError {
            if case let .server(status, detail) = error {
                let explanation: String
                switch status {
                case 400: explanation = String(localized: "请求参数或上下文不被模型接受，请检查预设与模型。")
                case 401: explanation = String(localized: "API 密钥无效或已过期，请更新连接中的密钥。")
                case 403: explanation = String(localized: "此密钥没有当前模型的访问权限，或请求被服务拒绝。")
                case 404: explanation = String(localized: "API 地址或模型不存在，请核对根地址和模型 ID。")
                case 408: explanation = String(localized: "服务等待超时，请稍后通过右箭头重试。")
                case 409: explanation = String(localized: "服务存在冲突或并发限制，请稍后重试。")
                case 413: explanation = String(localized: "请求内容过长，请减少聊天上下文、世界书或预设内容。")
                case 422: explanation = String(localized: "模型不支持当前请求参数，请检查预设设置。")
                case 429: explanation = String(localized: "服务限流或额度不足，请检查账户额度并稍后重试。")
                case 500...599: explanation = String(localized: "模型服务暂时异常或繁忙，请稍后重试。")
                default: explanation = String(localized: "模型服务拒绝了本次请求。")
                }
                return "\(explanation)\nHTTP \(status)：\(detail)"
            }
            return error.localizedDescription
        }
        if let network = error as? URLError {
            switch network.code {
            case .notConnectedToInternet: return String(localized: "当前没有网络连接，请联网后重试。")
            case .networkConnectionLost: return String(localized: "网络连接中断，已保留收到的内容，请检查网络后重试。")
            case .timedOut: return String(localized: "模型服务长时间没有返回数据，请稍后重试或检查服务状态。")
            case .cannotFindHost, .dnsLookupFailed: return String(localized: "无法解析 API 域名，请检查地址、网络和 DNS。")
            case .cannotConnectToHost: return String(localized: "无法连接 API 服务，请检查服务地址、端口和网络。")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return String(localized: "无法建立安全连接，请检查服务证书、设备时间与 API 地址。")
            case .dataNotAllowed, .internationalRoamingOff: return String(localized: "系统限制了此网络的数据访问，请检查蜂窝网络设置。")
            default: return String(localized: "网络请求失败（\(network.errorCode)）：\(network.localizedDescription)")
            }
        }
        if error is DecodingError { return String(localized: "API 返回的数据格式无法解析，请检查服务协议与 API 地址。") }
        return error.localizedDescription
    }
}

extension AppStore {
    var canGenerateWithCurrentConnection: Bool { generationConnectionFailure == nil }

    var generationConnectionFailure: String? { generationConnectionFailure(conversationID: state.selectedConversationID) }

    func generationConnectionFailure(conversationID: UUID? = nil) -> String? {
        let targetID = conversationID ?? state.selectedConversationID
        if let failure = generationRecoveryFailure(conversationID: targetID, checksRestoration: true) { return failure }
        let targetProfile = targetID.map { profile(for: $0) } ?? selectedProfile
        guard let profile = targetProfile else {
            return String(localized: "尚未配置模型连接，请先在设置中添加 API 连接。")
        }
        return generationConnectionFailure(profile: profile, apiKey: apiKey(for: profile), conversationID: targetID)
    }

    func generationConnectionFailure(profile: APIProfile, apiKey: String, conversationID: UUID? = nil) -> String? {
        connectionFailure(profile: profile, apiKey: apiKey, conversationID: conversationID ?? state.selectedConversationID,
                          checksRestoration: true)
    }

    private func connectionFailure(profile: APIProfile, apiKey: String, conversationID: UUID?, checksRestoration: Bool) -> String? {
        if let failure = generationRecoveryFailure(conversationID: conversationID, checksRestoration: checksRestoration) { return failure }
        let recipient: ModelServiceRecipient
        do { recipient = try ModelServiceRecipient(profile: profile) }
        catch { return error.localizedDescription }
        let mode = profile.compatibilitySettings.modelCatalog
        let allowed = ModelServiceConsent.shared.isAllowed(recipient)
        if mode.requestsCatalog && !allowed { return ModelServiceConsent.ConsentRequired().localizedDescription }
        guard !profile.requiresAPIKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "“\(profile.name)”没有 API 密钥，请先填写后连接。")
        }
        guard !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if !mode.requestsCatalog { return String(localized: "请先填写模型 ID，再检查手动配置。") }
            return String(localized: "“\(profile.name)”尚未选择模型，请先连接并选择模型。")
        }
        // A catalog refresh keeps the previously verified connection usable.
        let status = connections.settledState(for: profile.id).status
        guard status.satisfiesConnectionCheck(for: mode) else {
            if !mode.requestsCatalog { return String(localized: "请先在 API 连接中检查手动配置。") }
            return String(localized: "“\(profile.name)”尚未连接，请先连接 API 后发送。")
        }
        guard allowed else { return ModelServiceConsent.ConsentRequired().localizedDescription }
        return nil
    }

    func capturedGenerationConnectionFailure(profile: APIProfile, apiKey: String, conversationID: UUID? = nil) -> String? {
        guard let current = state.profiles.first(where: { $0.id == profile.id }),
              current.hasSameConnectionConfiguration(as: profile),
              self.apiKey(for: current).trimmingCharacters(in: .whitespacesAndNewlines)
                == apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return String(localized: "本次使用的 API 连接配置已变化，请重新发送。")
        }
        return connectionFailure(profile: profile, apiKey: apiKey, conversationID: conversationID ?? state.selectedConversationID,
                                 checksRestoration: false)
    }

    private func generationRecoveryFailure(conversationID: UUID?, checksRestoration: Bool) -> String? {
        guard !isRecovering else { return String(localized: "正在恢复资料，请稍后重试。") }
        let pending = conversationID.map { generationBackgroundExecution.hasPendingCheckpoint(conversationID: $0) } ?? false
        guard !pending, !checksRestoration || !generationBackgroundExecution.isRestoringCheckpoint else {
            return String(localized: "正在恢复后台回复，请稍后重试。")
        }
        return nil
    }

    @discardableResult
    func validateGenerationConnection(conversationID: UUID? = nil) -> Bool {
        if let failure = generationConnectionFailure(conversationID: conversationID) { statusMessage = failure; return false }
        return true
    }
}

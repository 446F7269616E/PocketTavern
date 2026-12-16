import Foundation
import Observation

nonisolated enum ExternalServicePurpose: String {
    case speech
}

nonisolated enum ExternalServiceConsent {
    private static let storageKey = "externalServiceConsent.v1"

    static func recipient(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = url.host?.lowercased() else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = url.port
        return origin.string
    }

    static func isAllowed(url: URL?, purpose: ExternalServicePurpose) -> Bool {
        guard let key = grantKey(url: url, purpose: purpose) else { return false }
        return UserDefaults.standard.stringArray(forKey: storageKey)?.contains(key) == true
    }

    static func setAllowed(_ allowed: Bool, url: URL?, purpose: ExternalServicePurpose) {
        guard let key = grantKey(url: url, purpose: purpose) else { return }
        var grants = Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? [])
        if allowed { grants.insert(key) } else { grants.remove(key) }
        UserDefaults.standard.set(grants.sorted(), forKey: storageKey)
    }

    static func reset() { UserDefaults.standard.removeObject(forKey: storageKey) }

    static func require(url: URL?, purpose: ExternalServicePurpose) throws {
        guard isAllowed(url: url, purpose: purpose) else { throw ConsentError.required }
    }

    private static func grantKey(url: URL?, purpose: ExternalServicePurpose) -> String? {
        recipient(for: url).map { purpose.rawValue + ":" + $0 }
    }

    private enum ConsentError: LocalizedError {
        case required

        var errorDescription: String? {
            String(localized: "请先在文字转语音设置中，允许向所示语音服务发送内容。")
        }
    }
}

nonisolated struct ModelServiceRecipient: Equatable, Sendable {
    let profileID: UUID
    let provider: APIProvider
    let baseURL: URL

    init(profile: APIProfile) throws {
        profileID = profile.id
        provider = profile.provider
        baseURL = try APIEndpoint(profile: profile).baseURL
    }

    var grantValue: String { provider.rawValue + ":" + baseURL.absoluteString }
    var displayName: String { baseURL.absoluteString }

    func matches(_ url: URL?) -> Bool {
        guard let url, let origin = ExternalServiceConsent.recipient(for: baseURL),
              ExternalServiceConsent.recipient(for: url) == origin, url.user == nil, url.password == nil else { return false }
        let scope = baseURL.path
        let path = url.path
        guard !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return false }
        return scope == "/" || path == scope || path.hasPrefix(scope + "/")
    }
}

@MainActor @Observable final class ModelServiceConsent {
    static let shared = ModelServiceConsent()
    private static let storageKey = "modelServiceConsent.v1"
    private var grants: [String: String]

    // Editor-only approval for catalog requests before saving a connection.
    private struct Preview {
        let profileID: UUID
        var recipient: ModelServiceRecipient?
    }
    private var previews: [UUID: Preview] = [:]

    private init() {
        grants = UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    func beginPreview(profileID: UUID) -> UUID {
        let id = UUID()
        previews[id] = Preview(profileID: profileID)
        return id
    }

    func hasPreview(_ id: UUID) -> Bool { previews[id] != nil }
    func keepPreviewGrant(_ id: UUID, matching recipient: ModelServiceRecipient?) {
        if previews[id]?.recipient != recipient { previews[id]?.recipient = nil }
    }
    func endPreview(_ id: UUID) { previews[id] = nil }
    func endAllPreviews() { previews.removeAll() }

    func isAllowed(_ recipient: ModelServiceRecipient) -> Bool {
        grants[recipient.profileID.uuidString] == recipient.grantValue
    }

    func isAllowed(_ recipient: ModelServiceRecipient, previewID: UUID?) -> Bool {
        guard let previewID else { return isAllowed(recipient) }
        return previews[previewID]?.recipient == recipient
    }

    func setAllowed(_ allowed: Bool, for recipient: ModelServiceRecipient, previewID: UUID? = nil) {
        if let previewID {
            guard previews[previewID]?.profileID == recipient.profileID else { return }
            if allowed { previews[previewID]?.recipient = recipient }
            else if isAllowed(recipient, previewID: previewID) { previews[previewID]?.recipient = nil }
            return
        }
        if allowed { grants[recipient.profileID.uuidString] = recipient.grantValue }
        else if isAllowed(recipient) { grants[recipient.profileID.uuidString] = nil }
        UserDefaults.standard.set(grants, forKey: Self.storageKey)
    }

    func remove(profileID: UUID) {
        previews = previews.filter { $0.value.profileID != profileID }
        removeSavedGrant(profileID: profileID)
    }

    func removeSavedGrant(profileID: UUID) {
        guard grants.removeValue(forKey: profileID.uuidString) != nil else { return }
        UserDefaults.standard.set(grants, forKey: Self.storageKey)
    }

    func reset() {
        endAllPreviews()
        grants = [:]
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
    }

    func transportDelegate(for destination: URL?, recipient: ModelServiceRecipient,
                           previewID: UUID? = nil) throws -> ServiceRecipientRedirectPolicy {
        guard recipient.matches(destination) else { throw APIClientError.invalidEndpoint }
        guard isAllowed(recipient, previewID: previewID) else { throw ConsentRequired() }
        return ServiceRecipientRedirectPolicy(modelRecipient: recipient, previewID: previewID)
    }

    nonisolated struct ConsentRequired: LocalizedError {
        var errorDescription: String? { String(localized: "请先在 API 连接中允许向此模型服务发送数据。") }
    }
}

nonisolated final class ServiceRecipientRedirectPolicy: NSObject, URLSessionTaskDelegate {
    let modelRecipient: ModelServiceRecipient?
    private let previewID: UUID?

    init(modelRecipient: ModelServiceRecipient? = nil, previewID: UUID? = nil) {
        self.modelRecipient = modelRecipient
        self.previewID = previewID
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let original = ExternalServiceConsent.recipient(for: task.originalRequest?.url),
              let destination = ExternalServiceConsent.recipient(for: request.url),
              original == destination,
              request.url?.user == nil, request.url?.password == nil else {
            completionHandler(nil)
            return
        }
        if let modelRecipient {
            guard modelRecipient.matches(request.url) else { completionHandler(nil); return }
            Task { @MainActor in
                completionHandler(ModelServiceConsent.shared.isAllowed(modelRecipient, previewID: previewID) ? request : nil)
            }
        } else { completionHandler(request) }
    }
}

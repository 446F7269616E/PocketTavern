import Foundation
import WebKit

/// A page/session-owned resource lifetime, shared only by documents belonging
/// to the same chat or standalone preset. No global URL cache or website store
/// is used, and this storage never owns a running document.
@MainActor final class HelperResourceCacheScope {
    private var retainedWebsiteDataStore: WKWebsiteDataStore?
    private var retainedResponseCache: URLCache?
    private let memoryCapacity: Int

    init(memoryCapacity: Int = 32 * 1_024 * 1_024) {
        self.memoryCapacity = max(0, memoryCapacity)
    }

    var websiteDataStore: WKWebsiteDataStore {
        if let retainedWebsiteDataStore { return retainedWebsiteDataStore }
        let created = WKWebsiteDataStore.nonPersistent()
        retainedWebsiteDataStore = created
        return created
    }

    fileprivate var responseCache: URLCache {
        if let retainedResponseCache { return retainedResponseCache }
        let created = URLCache(memoryCapacity: memoryCapacity, diskCapacity: 0, diskPath: nil)
        retainedResponseCache = created
        return created
    }

    /// Cache revocation does not delete author cookies, local storage or script
    /// variables. Releasing this scope ends its nonpersistent website lifetime.
    func clear() {
        retireResponseCache()
        retainedWebsiteDataStore?.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache],
                                             modifiedSince: .distantPast, completionHandler: {})
    }

    fileprivate func retireResponseCache() {
        // Running reads keep their retired instance. They cannot refill the
        // cache seen by a document that starts after a write or revocation.
        let retired = retainedResponseCache
        retainedResponseCache = nil
        retired?.removeAllCachedResponses()
    }
}

/// Explicit, document-owned resource transport. The caller grants capabilities;
/// this layer only validates and transfers bytes, without consulting app state.
@MainActor final class HelperResourceNetworking {
    private static let maximumConcurrentRequests = 4
    private static let maximumPendingRequests = 64
    private var transfers: [String: HelperResourceTransfer] = [:]
    private var running: Set<String> = []
    private var waiting: [String] = []
    // A supplied page scope survives a document reload/source handoff. Callers
    // without a page scope retain their own private memory cache. URLSession
    // owns HTTP freshness, validators, Vary and response cache directives.
    private let privateCacheScope = HelperResourceCacheScope()
    private var cacheScope: HelperResourceCacheScope?
    private var effectiveCacheScope: HelperResourceCacheScope { cacheScope ?? privateCacheScope }
    private var readKeys: [String: HelperResourceReadKey] = [:]
    private var runningReadKeys: Set<HelperResourceReadKey> = []

    func useCacheScope(_ scope: HelperResourceCacheScope?) {
        guard cacheScope !== scope else { return }
        // Cancellation belongs to this document; changing its identity must
        // neither cancel another document nor erase either scope's cache.
        cancelAll()
        cacheScope = scope
    }

    func fetch(_ payload: JSONValue) async throws -> JSONValue {
        let input = try HelperResourceRequest(payload)
        guard transfers[input.id] == nil else { throw HelperResourceNetworkError.duplicateRequest }
        guard transfers.count < Self.maximumPendingRequests else { throw HelperResourceNetworkError.tooManyRequests }
        try Task.checkCancellation()
        let requestCacheScope = effectiveCacheScope
        if input.invalidatesCache { requestCacheScope.retireResponseCache() }
        let transfer = HelperResourceTransfer(id: input.id, request: input.request, redirectPolicy: input.redirectPolicy,
                                              responseCache: input.mayUseCache ? requestCacheScope.responseCache : nil)
        transfers[input.id] = transfer
        readKeys[input.id] = input.readKey
        waiting.append(input.id)
        startWaitingTransfers()
        defer {
            if input.invalidatesCache { requestCacheScope.retireResponseCache() }
            if transfers[input.id] === transfer {
                removeTransfer(input.id)
                startWaitingTransfers()
            }
        }
        return try await withTaskCancellationHandler {
            try await transfer.result()
        } onCancel: {
            transfer.cancel()
        }
    }

    func cancel(_ requestID: String) {
        removeTransfer(requestID)?.cancel()
        startWaitingTransfers()
    }

    func cancelAll(discardCache: Bool = false) {
        let active = Array(transfers.values)
        transfers.removeAll()
        running.removeAll()
        waiting.removeAll()
        readKeys.removeAll()
        runningReadKeys.removeAll()
        if discardCache { effectiveCacheScope.clear() }
        for transfer in active { transfer.cancel() }
    }

    private func startWaitingTransfers() {
        while running.count < Self.maximumConcurrentRequests, !waiting.isEmpty {
            // Equivalent cacheable reads wait for their first response. They
            // then consult URLCache separately: no-store, stale or otherwise
            // unusable responses still cause each caller's own network request.
            // Scan past that group so unrelated URLs retain all four slots.
            guard let index = waiting.firstIndex(where: { id in
                readKeys[id].map { !runningReadKeys.contains($0) } ?? true
            }) else { break }
            let id = waiting.remove(at: index)
            guard let transfer = transfers[id] else { continue }
            running.insert(id)
            if let key = readKeys[id] { runningReadKeys.insert(key) }
            transfer.start()
        }
    }

    @discardableResult private func removeTransfer(_ id: String) -> HelperResourceTransfer? {
        let transfer = transfers.removeValue(forKey: id)
        if running.remove(id) != nil, let key = readKeys[id] { runningReadKeys.remove(key) }
        readKeys[id] = nil
        waiting.removeAll { $0 == id }
        return transfer
    }
}

nonisolated private struct HelperResourceReadKey: Hashable {
    struct Header: Hashable {
        let name: String
        let value: String
    }
    let url: String
    let method: String
    let headers: [Header]
    let redirect: HelperResourceRedirectPolicy
    let cachePolicy: UInt
}

nonisolated private enum HelperResourceRedirectPolicy: String, Hashable, Sendable {
    case follow, error, manual
}

nonisolated private struct HelperResourceRequest {
    static let maximumBodyBytes = 4 * 1_024 * 1_024
    private static let maximumURLBytes = 8_192
    private static let maximumHeaderCount = 64
    private static let maximumHeaderBytes = 32 * 1_024
    private static let forbiddenHeaders: Set<String> = [
        "accept-charset", "accept-encoding", "access-control-request-headers", "access-control-request-method",
        "connection", "content-length", "cookie", "cookie2", "date", "dnt", "expect", "host", "keep-alive",
        "origin", "referer", "set-cookie", "set-cookie2", "te", "trailer", "transfer-encoding", "upgrade", "via",
        "forwarded", "x-csrf-token"
    ]

    let id: String
    let request: URLRequest
    let redirectPolicy: HelperResourceRedirectPolicy
    let mayUseCache: Bool
    let invalidatesCache: Bool
    let readKey: HelperResourceReadKey?

    init(_ payload: JSONValue) throws {
        guard let id = payload["id"]?.stringValue, UUID(uuidString: id) != nil,
              let rawURL = payload["url"]?.stringValue, rawURL.utf8.count <= Self.maximumURLBytes,
              let url = URL(string: rawURL), Self.isAllowedURL(url),
              let redirectPolicy = HelperResourceRedirectPolicy(rawValue: payload["redirect"]?.stringValue ?? "follow") else {
            throw HelperResourceNetworkError.invalidRequest
        }
        let method = (payload["method"]?.stringValue ?? "GET").uppercased()
        guard Self.isToken(method), method.utf8.count <= 32,
              !["CONNECT", "TRACE", "TRACK"].contains(method) else { throw HelperResourceNetworkError.invalidRequest }
        let cacheMode = payload["cache"]?.stringValue ?? "default"
        let cachePolicy: URLRequest.CachePolicy
        switch cacheMode {
        case "default": cachePolicy = .useProtocolCachePolicy
        case "no-store", "reload": cachePolicy = .reloadIgnoringLocalCacheData
        case "no-cache": cachePolicy = .reloadRevalidatingCacheData
        case "force-cache": cachePolicy = .returnCacheDataElseLoad
        case "only-if-cached": cachePolicy = .returnCacheDataDontLoad
        default: throw HelperResourceNetworkError.invalidRequest
        }
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: 45)
        request.httpMethod = method
        request.httpShouldHandleCookies = false

        if let value = payload["headers"], value != .null {
            guard let pairs = value.arrayValue, pairs.count <= Self.maximumHeaderCount else {
                throw HelperResourceNetworkError.invalidHeaders
            }
            var byteCount = 0
            for pair in pairs {
                guard let fields = pair.arrayValue, fields.count == 2,
                      let name = fields[0].stringValue, let value = fields[1].stringValue,
                      Self.isToken(name), !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 || $0.value == 127 }) else {
                    throw HelperResourceNetworkError.invalidHeaders
                }
                byteCount += name.utf8.count + value.utf8.count
                guard byteCount <= Self.maximumHeaderBytes else { throw HelperResourceNetworkError.invalidHeaders }
                let normalized = name.lowercased()
                // Match browser-owned headers without importing native cookies,
                // origin identity, connection state or proxy credentials.
                if Self.forbiddenHeaders.contains(normalized) || normalized.hasPrefix("proxy-")
                    || normalized.hasPrefix("sec-") || normalized.hasPrefix("x-forwarded-") { continue }
                request.addValue(value, forHTTPHeaderField: name)
            }
        }
        if let value = payload["body"], value != .null {
            guard method != "GET", method != "HEAD", let encoded = value.stringValue,
                  encoded.utf8.count <= ((Self.maximumBodyBytes + 2) / 3) * 4,
                  let body = Data(base64Encoded: encoded), body.count <= Self.maximumBodyBytes else {
                throw HelperResourceNetworkError.invalidBody
            }
            request.httpBody = body
        }
        self.id = id
        self.request = request
        self.redirectPolicy = redirectPolicy
        // Only representation headers use this private cache. Explicit auth,
        // conditional/range requests and arbitrary custom credential headers
        // get independent uncached transfers, even if their URLs happen to match.
        let headers = (request.allHTTPHeaderFields ?? [:]).map {
            HelperResourceReadKey.Header(name: $0.key.lowercased(), value: $0.value)
        }.sorted { $0.name < $1.name }
        let mayUseCache = ["GET", "HEAD"].contains(method) && cacheMode != "no-store"
            && headers.allSatisfy { ["accept", "accept-language"].contains($0.name) }
        self.mayUseCache = mayUseCache
        self.invalidatesCache = !["GET", "HEAD", "OPTIONS"].contains(method)
        self.readKey = mayUseCache && ["default", "force-cache"].contains(cacheMode)
            ? HelperResourceReadKey(url: url.absoluteString, method: method, headers: headers,
                                    redirect: redirectPolicy, cachePolicy: cachePolicy.rawValue) : nil
    }

    static func isAllowedURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return false }
        return url.absoluteString.utf8.count <= maximumURLBytes
    }

    private static func isToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || [33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126].contains(byte)
        }
    }
}

/// URLSession delivers chunks on its serial delegate queue. The lock also
/// serializes cancellation from the caller's actor/task and continuation setup.
/// No callback can finish or resume a request more than once.
nonisolated private final class HelperResourceTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let maximumResponseBytes = 16 * 1_024 * 1_024
    private static let maximumRedirects = 20
    private static let recoverableTransportErrors: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
        .dnsLookupFailed, .notConnectedToInternet
    ]
    private static let omittedResponseHeaders: Set<String> = [
        "connection", "content-encoding", "content-length", "keep-alive", "proxy-authenticate", "proxy-authorization",
        "set-cookie", "set-cookie2", "te", "trailer", "transfer-encoding", "upgrade"
    ]

    private let id: String
    private let request: URLRequest
    private let redirectPolicy: HelperResourceRedirectPolicy
    private let responseCache: URLCache?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<JSONValue, Error>?
    private var terminalResult: Result<JSONValue, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var retryWork: DispatchWorkItem?
    private var retryCount = 0
    private var response: HTTPURLResponse?
    private var body = Data()
    private var receivedBytes = 0
    private var redirects = 0
    private var rejectedAuthentication = false

    init(id: String, request: URLRequest, redirectPolicy: HelperResourceRedirectPolicy, responseCache: URLCache?) {
        self.id = id
        self.request = request
        self.redirectPolicy = redirectPolicy
        self.responseCache = responseCache
    }

    func result() async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                if let terminalResult {
                    continuation.resume(with: terminalResult)
                    return
                }
                self.continuation = continuation
            }
        }
    }

    func start() {
        let dataTask: URLSessionDataTask? = lock.withLock {
            guard terminalResult == nil, task == nil else { return nil }
            retryWork = nil
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = responseCache
            configuration.urlCredentialStorage = nil
            configuration.httpCookieStorage = nil
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = request.cachePolicy
            configuration.timeoutIntervalForRequest = 45
            configuration.timeoutIntervalForResource = 120
            configuration.waitsForConnectivity = false
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)
            self.session = session
            self.task = task
            return task
        }
        dataTask?.resume()
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<JSONValue, Error>) {
        let pending: (CheckedContinuation<JSONValue, Error>?, URLSession?, URLSessionDataTask?, DispatchWorkItem?)? = lock.withLock {
            guard terminalResult == nil else { return nil }
            terminalResult = result
            let pending = (continuation, session, task, retryWork)
            continuation = nil
            session = nil
            task = nil
            retryWork = nil
            body.removeAll(keepingCapacity: false)
            return pending
        }
        guard let pending else { return }
        pending.3?.cancel()
        pending.2?.cancel()
        pending.1?.invalidateAndCancel()
        pending.0?.resume(with: result)
    }

    private func isCurrent(_ task: URLSessionTask) -> Bool {
        lock.withLock { terminalResult == nil && self.task === task }
    }

    /// A partial read has never been delivered to JavaScript, so a transient
    /// failure may restart a GET/HEAD once. Writes and HTTP errors are final.
    private func retryIfRecoverable(_ error: Error, task: URLSessionTask) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain,
              Self.recoverableTransportErrors.contains(URLError.Code(rawValue: error.code)),
              ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else { return false }
        let retry: (URLSession?, DispatchWorkItem)? = lock.withLock {
            guard terminalResult == nil, self.task === task, retryCount == 0 else { return nil }
            retryCount += 1
            let previousSession = session
            session = nil
            self.task = nil
            response = nil
            body.removeAll(keepingCapacity: false)
            receivedBytes = 0
            redirects = 0
            rejectedAuthentication = false
            let work = DispatchWorkItem { [weak self] in self?.start() }
            retryWork = work
            return (previousSession, work)
        }
        guard let retry else { return false }
        retry.0?.invalidateAndCancel()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(350), execute: retry.1)
        return true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard isCurrent(dataTask) else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, let finalURL = http.url,
              HelperResourceRequest.isAllowedURL(finalURL) else {
            completionHandler(.cancel)
            finish(.failure(HelperResourceNetworkError.invalidResponse))
            return
        }
        let hasBody = request.httpMethod != "HEAD" && ![204, 205, 304].contains(http.statusCode)
        if hasBody, http.expectedContentLength > Int64(Self.maximumResponseBytes) {
            completionHandler(.cancel)
            finish(.failure(HelperResourceNetworkError.responseTooLarge))
            return
        }
        let accepted = lock.withLock {
            guard terminalResult == nil, task === dataTask else { return false }
            self.response = http
            if hasBody, http.expectedContentLength > 0 { body.reserveCapacity(Int(http.expectedContentLength)) }
            return true
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = lock.withLock {
            guard terminalResult == nil, task === dataTask else { return false }
            guard data.count <= Self.maximumResponseBytes - receivedBytes else { return true }
            receivedBytes += data.count
            if request.httpMethod != "HEAD", let response, ![204, 205, 304].contains(response.statusCode) { body.append(data) }
            return false
        }
        if tooLarge { finish(.failure(HelperResourceNetworkError.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard isCurrent(task) else { return }
        let captured = lock.withLock { () -> (HTTPURLResponse, Data, Bool)? in
            guard terminalResult == nil, let response else { return nil }
            return (response, body, redirects > 0)
        }
        let rejectedHTTPAuthentication = lock.withLock { rejectedAuthentication }
            && captured.map { [401, 407].contains($0.0.statusCode) } == true
        if let error, !rejectedHTTPAuthentication {
            if retryIfRecoverable(error, task: task) { return }
            finish(.failure(HelperResourceNetworkError.transport((error as NSError).code)))
            return
        }
        guard let (response, body, redirected) = captured,
              let value = responseValue(response, body: body, redirected: redirected) else {
            finish(.failure(HelperResourceNetworkError.invalidResponse))
            return
        }
        finish(.success(value))
    }

    private func responseValue(_ response: HTTPURLResponse, body: Data, redirected: Bool, opaqueRedirect: Bool = false) -> JSONValue? {
        guard let url = response.url else { return nil }
        let headers = response.allHeaderFields.compactMap { name, value -> [String]? in
            let key = String(describing: name).lowercased()
            guard !Self.omittedResponseHeaders.contains(key) else { return nil }
            return [key, String(describing: value)]
        }.sorted { $0[0] < $1[0] }
        // URLSession exposes no original HTTP reason phrase. An empty statusText
        // is valid for Fetch, including HTTP/2, and avoids fabricating one.
        return .object([
            "id": .string(id), "url": .string(url.absoluteString),
            "status": .number(Double(response.statusCode)), "statusText": .string(""),
            "headers": .array(headers.map { .array($0.map(JSONValue.string)) }),
            "body": .string(body.base64EncodedString()), "redirected": .bool(redirected),
            "opaqueRedirect": .bool(opaqueRedirect)
        ])
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard isCurrent(task) else { completionHandler(nil); return }
        if redirectPolicy == .manual {
            completionHandler(nil)
            if let value = responseValue(response, body: Data(), redirected: false, opaqueRedirect: true) {
                finish(.success(value))
            } else { finish(.failure(HelperResourceNetworkError.invalidResponse)) }
            return
        }
        if redirectPolicy == .error {
            completionHandler(nil)
            finish(.failure(HelperResourceNetworkError.invalidRedirect))
            return
        }
        guard let url = request.url, HelperResourceRequest.isAllowedURL(url) else {
            completionHandler(nil)
            finish(.failure(HelperResourceNetworkError.invalidRedirect))
            return
        }
        let follows = lock.withLock {
            guard terminalResult == nil, redirects < Self.maximumRedirects else { return false }
            redirects += 1
            return true
        }
        guard follows else {
            completionHandler(nil)
            finish(.failure(HelperResourceNetworkError.invalidRedirect))
            return
        }
        var redirected = request
        redirected.httpShouldHandleCookies = false
        redirected.cachePolicy = self.request.cachePolicy
        for field in ["Cookie", "Cookie2", "Origin", "Referer", "Host", "Proxy-Authorization", "X-CSRF-Token"] { redirected.setValue(nil, forHTTPHeaderField: field) }
        if !Self.sameOrigin(response.url, url) { redirected.setValue(nil, forHTTPHeaderField: "Authorization") }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse,
                    completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void) {
        guard isCurrent(dataTask), responseCache != nil else { completionHandler(nil); return }
        completionHandler(CachedURLResponse(response: proposedResponse.response, data: proposedResponse.data,
                                            userInfo: proposedResponse.userInfo, storagePolicy: .allowedInMemoryOnly))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard isCurrent(task) else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            lock.withLock {
                rejectedAuthentication = true
                if self.response == nil, let response = challenge.failureResponse as? HTTPURLResponse { self.response = response }
            }
            completionHandler(.rejectProtectionSpace, nil)
        }
    }

    private static func sameOrigin(_ left: URL?, _ right: URL) -> Bool {
        guard let left, left.scheme?.lowercased() == right.scheme?.lowercased(),
              left.host?.lowercased() == right.host?.lowercased() else { return false }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return port(left) == port(right)
    }
}

nonisolated private enum HelperResourceNetworkError: LocalizedError {
    case invalidRequest, invalidHeaders, invalidBody, duplicateRequest, tooManyRequests
    case invalidResponse, responseTooLarge, invalidRedirect, transport(Int)

    var errorDescription: String? {
        switch self {
        case .invalidRequest: String(localized: "外部资源请求格式或地址无效。")
        case .invalidHeaders: String(localized: "外部资源请求头无效或超过限制。")
        case .invalidBody: String(localized: "外部资源请求体无效或超过 4 MiB。")
        case .duplicateRequest: String(localized: "外部资源请求标识正在使用。")
        case .tooManyRequests: String(localized: "等待加载的外部资源超过 64 个，请稍后重试。")
        case .invalidResponse: String(localized: "外部资源没有返回有效 HTTP 响应。")
        case .responseTooLarge: String(localized: "外部资源响应超过 16 MiB。")
        case .invalidRedirect: String(localized: "外部资源重定向无效或次数过多。")
        case .transport(let code): String(localized: "外部资源网络请求失败（\(code)）。")
        }
    }
}

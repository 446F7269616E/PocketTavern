import CryptoKit
import Foundation

nonisolated struct PluginRemoteSource: Sendable {
    let url: URL
    let repositoryURL: String?

    init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text),
              Self.accepts(components.url), let host = components.host else { throw PluginError.invalidSourceURL }
        components.scheme = "https"
        components.host = host.lowercased()
        components.fragment = nil
        guard let address = components.url else { throw PluginError.invalidSourceURL }
        url = address
        repositoryURL = GitHubPluginDownloader.canonicalRepositoryURL(for: address)
    }

    var storedURL: String? { url.query == nil ? (repositoryURL ?? url.absoluteString) : nil }

    func matches(storedAddress: String) -> Bool {
        guard let other = try? Self(storedAddress), let otherAddress = other.storedURL,
              let storedURL else { return false }
        if repositoryURL != nil, other.repositoryURL != nil {
            return storedURL.caseInsensitiveCompare(otherAddress) == .orderedSame
        }
        return storedURL == otherAddress
    }

    static func accepts(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
}

actor PluginSourceDownloader {
    private let repositoryDownloader = GitHubPluginDownloader()
    private static let maximumFileSize = 32 * 1_024 * 1_024
    private static let maximumArchiveSize = 128 * 1_024 * 1_024

    func download(_ source: PluginRemoteSource,
                  progress: @escaping @Sendable (PluginDownloadProgress) async -> Void) async throws -> PluginSnapshot {
        if let repository = source.repositoryURL {
            return try await repositoryDownloader.download(repositoryURL: repository, progress: progress)
        }

        await progress(.init(message: String(localized: "正在下载资源…")))
        let result = try await PluginDownloadHTTP.fetch(URLRequest(url: source.url)) { response in
            let format = try DirectPluginFormat(response: response, requestedURL: source.url)
            return format == .archive ? Self.maximumArchiveSize : Self.maximumFileSize
        }
        try Task.checkCancellation()
        let format = try DirectPluginFormat(response: result.response, requestedURL: source.url)
        let revision = SHA256.hash(data: result.data).map { String(format: "%02x", $0) }.joined() + "." + format.rawValue
        let version = String(localized: "下载文件")
        let storedAddress = source.storedURL ?? ""
        if format == .archive {
            let files = try PluginArchiveReader().extract(result.data)
            return .init(repositoryURL: storedAddress, revision: revision, versionReference: version, files: files, notices: [])
        }

        if format == .javascript {
            guard let script = String(data: result.data, encoding: .utf8),
                  let first = script.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) else {
                throw PluginError.unsupported(String(localized: "下载的 JavaScript 文件为空或不是 UTF-8 文本。"))
            }
            guard first != "<" else { throw DirectPluginFormat.unsupportedError }
        }
        let name = format.fileName(response: result.response, requestedURL: source.url)
        return .init(repositoryURL: storedAddress, revision: revision, versionReference: version,
                     files: [name: result.data], notices: [], standaloneFileName: name)
    }
}

nonisolated private enum DirectPluginFormat: String {
    case javascript = "js"
    case json
    case archive = "zip"

    static var unsupportedError: PluginError {
        .unsupported(String(localized: "请使用可直接下载 JavaScript、JSON 或 ZIP 文件的 HTTPS 地址。"))
    }

    init(response: HTTPURLResponse, requestedURL: URL) throws {
        let type = response.mimeType?.lowercased() ?? ""
        switch type {
        case "text/html", "application/xhtml+xml": throw Self.unsupportedError
        case "text/javascript", "application/javascript", "application/x-javascript", "application/ecmascript", "text/ecmascript":
            self = .javascript
        case "application/json", "text/json": self = .json
        case "application/zip", "application/x-zip-compressed": self = .archive
        default:
            let names = [response.suggestedFilename, response.url?.lastPathComponent, requestedURL.lastPathComponent].compactMap { $0 }
            guard let extensionFormat = names.lazy.compactMap(Self.formatForName).first else { throw Self.unsupportedError }
            self = extensionFormat
        }
    }

    private static func formatForName(_ name: String) -> Self? {
        let suffix = (name as NSString).pathExtension.lowercased()
        return suffix == "mjs" ? .javascript : Self(rawValue: suffix)
    }

    func fileName(response: HTTPURLResponse, requestedURL: URL) -> String {
        let names = [response.suggestedFilename, response.url?.lastPathComponent, requestedURL.lastPathComponent].compactMap { $0 }
        for name in names where Self.formatForName(name) == self {
            let base = (name as NSString).deletingPathExtension
            if base.utf8.count <= 200, GitHubPluginDownloader.isSafeRelativePath(base), !base.contains("/") {
                return base + "." + rawValue
            }
        }
        return "script." + rawValue
    }
}

nonisolated enum PluginDownloadHTTP {
    struct Response {
        let data: Data
        let response: HTTPURLResponse
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: PluginDownloadRedirectPolicy(), delegateQueue: nil)
    }()

    static func fetch(_ request: URLRequest, allowNotFound: Bool = false,
                      maximumBytes: @Sendable (HTTPURLResponse) throws -> Int) async throws -> Response {
        guard PluginRemoteSource.accepts(request.url) else { throw PluginError.invalidSourceURL }
        try Task.checkCancellation()
        do {
            let (bytes, rawResponse) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = rawResponse as? HTTPURLResponse,
                  PluginRemoteSource.accepts(response.url) else {
                throw PluginError.network(String(localized: "无效服务器响应。"))
            }
            if allowNotFound, response.statusCode == 404 { return .init(data: Data(), response: response) }
            try check(response)
            let limit = try maximumBytes(response)
            guard response.expectedContentLength <= Int64(limit) else { throw tooLarge }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(min(Int(response.expectedContentLength), 512 * 1_024)) }
            for try await byte in bytes {
                guard data.count < limit else { throw tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return .init(data: data, response: response)
        } catch let error as URLError where error.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        } catch is URLError {
            throw PluginError.network(String(localized: "无法访问下载地址。"))
        }
    }

    private static var tooLarge: PluginError {
        .unsupported(String(localized: "下载内容超过允许的大小。"))
    }

    private static func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300 where response.statusCode != 206: return
        case 403, 429: throw PluginError.network(String(localized: "访问受限或请求过于频繁，稍后可重试。"))
        case 404: throw PluginError.network(String(localized: "下载地址或文件不存在。"))
        default: throw PluginError.network(String(localized: "服务器返回 HTTP \(response.statusCode)。"))
        }
    }
}

nonisolated private final class PluginDownloadRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(PluginRemoteSource.accepts(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
}

import Foundation
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Owns temporary exports separately from the retained HTML document. Local
/// blobs arrive in bounded chunks; HTTP attachments use WebKit's download task.
@MainActor final class HelperResourceExporter: NSObject, WKDownloadDelegate {
    static let maximumBytes = 64 * 1_024 * 1_024
    private struct Transfer {
        let url: URL
        let handle: FileHandle
        let expectedBytes: Int
        var receivedBytes = 0
    }
    private struct Download {
        let task: WKDownload
        var url: URL?
    }
    private var transfers: [String: Transfer] = [:]
    private var downloads: [ObjectIdentifier: Download] = [:]
    private var pendingShares: [URL] = []
    private var sharing = false
    weak var webView: WKWebView?
    var report: ((String) -> Void)?

    func receive(_ payload: [String: Any]) throws {
        guard let action = payload["action"] as? String, let id = payload["id"] as? String,
              !id.isEmpty, id.utf8.count <= 100 else { throw failure(String(localized: "无效的资源导出请求")) }
        switch action {
        case "begin":
            guard transfers[id] == nil, transfers.count < 3,
                  let number = payload["size"] as? NSNumber,
                  number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
                  number.doubleValue >= 0, number.doubleValue <= Double(Self.maximumBytes) else {
                throw failure(String(localized: "资源过大或正在导出的资源过多，单个资源最多 64 MiB"))
            }
            let url = try destination(filename: payload["filename"] as? String ?? "", mimeType: payload["mimeType"] as? String)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                remove(url); throw failure(String(localized: "无法创建资源文件"))
            }
            do {
                transfers[id] = .init(url: url, handle: try FileHandle(forWritingTo: url), expectedBytes: number.intValue)
            } catch { remove(url); throw error }
        case "chunk":
            guard var transfer = transfers[id], let encoded = payload["data"] as? String,
                  encoded.utf8.count <= 350_000, let data = Data(base64Encoded: encoded),
                  data.count <= 256 * 1_024, transfer.receivedBytes + data.count <= transfer.expectedBytes else {
                discard(id); throw failure(String(localized: "资源数据不完整或超出允许大小"))
            }
            do { try transfer.handle.write(contentsOf: data) }
            catch { discard(id); throw error }
            transfer.receivedBytes += data.count
            transfers[id] = transfer
        case "finish":
            guard let transfer = transfers.removeValue(forKey: id) else { throw failure(String(localized: "资源导出已失效")) }
            try? transfer.handle.close()
            guard transfer.receivedBytes == transfer.expectedBytes else {
                remove(transfer.url); throw failure(String(localized: "资源数据不完整"))
            }
            share(transfer.url)
        case "cancel": discard(id)
        default: throw failure(String(localized: "不支持的资源导出请求"))
        }
    }

    func adopt(_ download: WKDownload, from webView: WKWebView) {
        guard downloads.count < 3 else {
            download.cancel(nil); report?(String(localized: "正在导出的资源过多，请等待当前资源完成")); return
        }
        self.webView = webView
        downloads[ObjectIdentifier(download)] = .init(task: download)
        download.delegate = self
    }

    /// A document cannot finish an old export after its conversation changes.
    /// A file already handed to the system share sheet has its own lifetime.
    func invalidate() {
        for id in Array(transfers.keys) { discard(id) }
        let old = Array(downloads.values)
        downloads.removeAll()
        for entry in old { entry.task.cancel(nil); if let url = entry.url { remove(url) } }
        pendingShares.forEach(remove)
        pendingShares.removeAll()
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let id = ObjectIdentifier(download)
        guard downloads[id] != nil, response.expectedContentLength <= Int64(Self.maximumBytes) else {
            report?(String(localized: "资源过大，单个资源最多 64 MiB")); completionHandler(nil); return
        }
        do {
            let url = try destination(filename: suggestedFilename, mimeType: response.mimeType)
            downloads[id]?.url = url
            completionHandler(url)
        } catch { report?(error.localizedDescription); completionHandler(nil) }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = downloads.removeValue(forKey: ObjectIdentifier(download)), let url = entry.url else { return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maximumBytes else {
            remove(url); report?(String(localized: "资源过大，单个资源最多 64 MiB")); return
        }
        share(url)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let url = entry.url { remove(url) }
        if (error as NSError).code != NSURLErrorCancelled { report?(String(localized: "资源下载失败：\(error.localizedDescription)")) }
    }

    private func destination(filename: String, mimeType: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TavernPocketExports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let forbidden = CharacterSet.controlCharacters.union(.init(charactersIn: "/\\:"))
        var name = filename.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        if name.isEmpty { name = "Export" }
        if name.utf8.count > 220 {
            let suffix = (name as NSString).pathExtension
            let preservedSuffix = suffix.utf8.count < 30 && !suffix.isEmpty ? "." + suffix : ""
            let stem = preservedSuffix.isEmpty ? name : (name as NSString).deletingPathExtension
            var bounded = ""
            for character in stem {
                guard bounded.utf8.count + String(character).utf8.count <= 190 else { break }
                bounded.append(character)
            }
            name = (bounded.isEmpty ? "Export" : bounded) + preservedSuffix
        }
        let type = mimeType?.split(separator: ";").first.map(String.init)
        if (name as NSString).pathExtension.isEmpty, let type, let suffix = UTType(mimeType: type)?.preferredFilenameExtension {
            name += "." + suffix
        }
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    private func discard(_ id: String) {
        guard let transfer = transfers.removeValue(forKey: id) else { return }
        try? transfer.handle.close()
        remove(transfer.url)
    }

    private func share(_ url: URL) {
        guard pendingShares.count < 8 else {
            remove(url); report?(String(localized: "待共享资源过多，请先完成当前共享")); return
        }
        pendingShares.append(url)
        presentNextShare()
    }

    private func presentNextShare() {
        guard !sharing, !pendingShares.isEmpty else { return }
        guard let webView, var presenter = webView.window?.rootViewController else {
            pendingShares.forEach(remove); pendingShares.removeAll()
            report?(String(localized: "资源已生成，但当前页面无法显示共享菜单"))
            return
        }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !(presenter is UIAlertController), !(presenter is UIActivityViewController) else {
            pendingShares.forEach(remove); pendingShares.removeAll()
            report?(String(localized: "请关闭当前菜单后重新导出资源"))
            return
        }
        let url = pendingShares.removeFirst()
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = webView
        activity.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
        sharing = true
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            Task { @MainActor [weak self] in
                self?.sharing = false
                self?.presentNextShare()
            }
        }
        presenter.present(activity, animated: true)
    }

    private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    private func failure(_ message: String) -> NSError { .init(domain: "TavernPocket.ResourceExport", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

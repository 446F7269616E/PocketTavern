import Foundation

/// Resolves a release tag or default branch to one immutable commit before reading files.
actor GitHubPluginDownloader {
    private let maximumFileSize = 32 * 1_024 * 1_024
    private let maximumSnapshotSize = 128 * 1_024 * 1_024

    func download(repositoryURL: String, progress: @escaping @Sendable (PluginDownloadProgress) async -> Void) async throws -> PluginSnapshot {
        let repository = try Repository(repositoryURL)
        await progress(.init(message: String(localized: "正在查找最新正式版本…")))
        let release = try await requestJSON(repository.apiPath + "/releases/latest", allowNotFound: true)
        let reference: String
        let label: String
        if let tag = release?["tag_name"]?.stringValue,
           release?["draft"]?.boolValue != true,
           release?["prerelease"]?.boolValue != true {
            reference = tag
            label = "Release \(tag)"
        } else {
            guard let metadata = try await requestJSON(repository.apiPath),
                  let branch = metadata["default_branch"]?.stringValue else {
                throw PluginError.network(String(localized: "无法读取默认分支。"))
            }
            reference = branch
            label = String(localized: "默认分支 \(branch)")
        }
        guard let commit = try await requestJSON(repository.apiPath + "/commits/" + Self.encodeComponent(reference)),
              let sha = commit["sha"]?.stringValue,
              let treeSHA = commit.value(at: ["commit", "tree", "sha"])?.stringValue else {
            throw PluginError.network(String(localized: "无法固定版本提交。"))
        }
        var notices: [String] = []
        // Prefer a built installation asset; source tags may intentionally omit dist/.
        let assets = release?["assets"]?.arrayValue?.filter { asset in
            (asset["name"]?.stringValue?.lowercased().hasSuffix(".zip") ?? false) &&
            (asset["size"]?.intValue ?? 0) <= maximumSnapshotSize
        } ?? []
        for asset in assets.prefix(8) {
            guard let name = asset["name"]?.stringValue,
                  let address = asset["browser_download_url"]?.stringValue,
                  let url = URL(string: address), url.scheme == "https", url.host == "github.com" else { continue }
            await progress(.init(message: String(localized: "下载发布附件 \(name)…")))
            do {
                let data = try await requestData(url, maximumBytes: maximumSnapshotSize)
                let files = try PluginArchiveReader().extract(data)
                guard let manifest = files["manifest.json"], let raw = try? JSONValue.decode(data: manifest),
                      let entry = raw["js"]?.stringValue, files[entry] != nil else {
                    throw PluginError.unsupported(String(localized: "发布附件未包含 manifest 指定的可运行 JS。"))
                }
                return .init(repositoryURL: repository.canonicalURL, revision: sha,
                             versionReference: label + " · " + name, files: files, notices: notices)
            } catch is CancellationError { throw CancellationError() }
            catch { notices.append(String(localized: "发布附件 \(name) 无法安装：\(error.localizedDescription)")) }
        }
        guard let tree = try await requestJSON(repository.apiPath + "/git/trees/\(treeSHA)?recursive=1"),
              let entries = tree["tree"]?.arrayValue else {
            throw PluginError.network(String(localized: "无法读取仓库文件列表。"))
        }
        guard tree["truncated"]?.boolValue != true else {
            throw PluginError.unsupported(String(localized: "来源返回的文件列表不完整，请使用插件 ZIP 下载地址。"))
        }
        var paths: [String] = []
        var expectedSize = 0
        for entry in entries {
            guard let path = entry["path"]?.stringValue else { continue }
            if entry["type"]?.stringValue == "commit" || entry["mode"]?.stringValue == "120000" {
                notices.append(String(localized: "未下载子模块或符号链接：\(path)"))
                continue
            }
            guard entry["type"]?.stringValue == "blob" else { continue }
            guard Self.isSafeRelativePath(path) else { throw PluginError.unsupported(String(localized: "仓库包含不合法的文件路径。")) }
            let size = entry["size"]?.intValue ?? 0
            guard size <= maximumFileSize else { throw PluginError.unsupported(String(localized: "单个插件文件超过 32 MB：\(path)")) }
            expectedSize += size
            paths.append(path)
        }
        guard paths.count <= 3_000, expectedSize <= maximumSnapshotSize else {
            throw PluginError.unsupported(String(localized: "插件仓库超过 3,000 个文件或 128 MB，请导入精简的插件目录。"))
        }
        var files: [String: Data] = [:]
        var downloadedSize = 0
        // Bound active transfers and preserve progress without spawning thousands of tasks.
        for offset in stride(from: 0, to: paths.count, by: 4) {
            try Task.checkCancellation()
            let batch = Array(paths[offset..<min(offset + 4, paths.count)])
            let downloaded = try await withThrowingTaskGroup(of: (String, Data).self) { group in
                for path in batch {
                    group.addTask { [self] in
                        let escaped = path.split(separator: "/").map { Self.encodeComponent(String($0)) }.joined(separator: "/")
                        let url = URL(string: "https://raw.githubusercontent.com/\(repository.owner)/\(repository.name)/\(sha)/\(escaped)")!
                        let data = try await self.requestData(url, maximumBytes: self.maximumFileSize)
                        return (path, data)
                    }
                }
                var result: [(String, Data)] = []
                for try await file in group { result.append(file) }
                return result
            }
            for (path, data) in downloaded {
                downloadedSize += data.count
                guard data.count <= maximumFileSize, downloadedSize <= maximumSnapshotSize else {
                    throw PluginError.unsupported(String(localized: "插件下载超过允许的文件大小。"))
                }
                files[path] = data
            }
            await progress(.init(message: String(localized: "下载 \(label)"), completedFiles: files.count, totalFiles: paths.count))
        }
        let normalized = try PluginArchiveReader().normalize(files)
        return .init(repositoryURL: repository.canonicalURL, revision: sha, versionReference: label, files: normalized, notices: notices)
    }

    private func requestJSON(_ path: String, allowNotFound: Bool = false) async throws -> JSONValue? {
        var request = URLRequest(url: URL(string: "https://api.github.com" + path)!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("TavernPocket", forHTTPHeaderField: "User-Agent")
        let result = try await PluginDownloadHTTP.fetch(request, allowNotFound: allowNotFound) { [maximumFileSize] _ in maximumFileSize }
        if result.response.statusCode == 404 { return nil }
        guard let json = try? JSONValue.decode(data: result.data) else { throw PluginError.network(String(localized: "来源返回了无效 JSON。")) }
        return json
    }

    private func requestData(_ url: URL, maximumBytes: Int) async throws -> Data {
        try await PluginDownloadHTTP.fetch(URLRequest(url: url)) { _ in maximumBytes }.data
    }

    static func canonicalRepositoryURL(for address: URL) -> String? {
        (try? Repository(address.absoluteString))?.canonicalURL
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") &&
        !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    private static func encodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? value
    }

    private struct Repository: Sendable {
        let owner: String
        let name: String
        var apiPath: String { "/repos/\(owner)/\(name)" }
        var canonicalURL: String { "https://github.com/\(owner)/\(name)" }

        init(_ source: String) throws {
            guard let url = URL(string: source.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme == "https", url.host?.lowercased() == "github.com",
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  url.port == nil || url.port == 443 else {
                throw PluginError.invalidSourceURL
            }
            var path = url.path
            if path.first == "/" { path.removeFirst() }
            if path.last == "/" { path.removeLast() }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw PluginError.invalidSourceURL }
            let ownerName = String(parts[0])
            var repositoryName = String(parts[1])
            if repositoryName.hasSuffix(".git") { repositoryName.removeLast(4) }
            let permitted = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
            guard isSafeRelativePath(ownerName), isSafeRelativePath(repositoryName),
                  ownerName.unicodeScalars.allSatisfy(permitted.contains),
                  repositoryName.unicodeScalars.allSatisfy(permitted.contains) else { throw PluginError.invalidSourceURL }
            owner = ownerName
            name = repositoryName
        }
    }
}

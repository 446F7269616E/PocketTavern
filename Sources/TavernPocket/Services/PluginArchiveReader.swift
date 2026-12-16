import Foundation
import zlib

/// Reads standard ZIP release assets (stored/deflate), including data-descriptor archives.
/// Central-directory lengths bound allocations and forbid paths outside the plugin folder.
nonisolated struct PluginArchiveReader {
    func extract(_ archive: Data) throws -> [String: Data] {
        let bytes = [UInt8](archive)
        guard bytes.count >= 22 else { throw PluginError.unsupported(String(localized: "ZIP 文件不完整。")) }
        var end: Int?
        for offset in stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1) {
            if value32(bytes, offset) == 0x06054b50,
               offset + 22 + Int(value16(bytes, offset + 20)) == bytes.count { end = offset; break }
        }
        guard let end, value16(bytes, end + 4) == 0, value16(bytes, end + 6) == 0 else { throw PluginError.unsupported(String(localized: "不支持分卷 ZIP。")) }
        let count = Int(value16(bytes, end + 10))
        let directorySize = Int(value32(bytes, end + 12))
        var cursor = Int(value32(bytes, end + 16))
        guard count < 0xffff, count <= 3_000, cursor >= 0, cursor + directorySize <= end else { throw PluginError.unsupported(String(localized: "ZIP 过大、目录损坏或使用 ZIP64。")) }
        var files: [String: Data] = [:]
        var totalSize = 0
        for _ in 0..<count {
            guard cursor + 46 <= bytes.count, value32(bytes, cursor) == 0x02014b50 else { throw PluginError.unsupported(String(localized: "ZIP 文件目录损坏。")) }
            let flags = value16(bytes, cursor + 8), method = value16(bytes, cursor + 10)
            let expectedCRC = value32(bytes, cursor + 16)
            let compressedSize = Int(value32(bytes, cursor + 20)), size = Int(value32(bytes, cursor + 24))
            let nameLength = Int(value16(bytes, cursor + 28)), extraLength = Int(value16(bytes, cursor + 30)), commentLength = Int(value16(bytes, cursor + 32))
            let attributes = value32(bytes, cursor + 38), local = Int(value32(bytes, cursor + 42))
            guard cursor + 46 + nameLength + extraLength + commentLength <= bytes.count else { throw PluginError.unsupported(String(localized: "ZIP 文件名损坏。")) }
            let nameBytes = Data(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
            guard let path = String(data: nameBytes, encoding: .utf8) else { throw PluginError.unsupported(String(localized: "ZIP 文件名需使用 UTF-8。")) }
            cursor += 46 + nameLength + extraLength + commentLength
            if path.hasSuffix("/") { continue }
            guard GitHubPluginDownloader.isSafeRelativePath(path), flags & 1 == 0, (attributes >> 16) & 0xf000 != 0xa000 else { throw PluginError.unsupported(String(localized: "ZIP 包含不安全路径、加密文件或符号链接。")) }
            totalSize += size
            guard size <= 32 * 1_024 * 1_024, totalSize <= 128 * 1_024 * 1_024 else { throw PluginError.unsupported(String(localized: "ZIP 解压后超过大小限制。")) }
            guard local + 30 <= bytes.count, value32(bytes, local) == 0x04034b50 else { throw PluginError.unsupported(String(localized: "ZIP 文件头损坏。")) }
            let dataStart = local + 30 + Int(value16(bytes, local + 26)) + Int(value16(bytes, local + 28))
            guard dataStart >= 0, dataStart + compressedSize <= bytes.count else { throw PluginError.unsupported(String(localized: "ZIP 数据不完整。")) }
            let compressed = Data(bytes[dataStart..<(dataStart + compressedSize)])
            let data: Data
            switch method {
            case 0: data = compressed
            case 8: data = try inflateRaw(compressed, size: size)
            default: throw PluginError.unsupported(String(localized: "ZIP 使用了不支持的压缩方式。"))
            }
            guard data.count == size else { throw PluginError.unsupported(String(localized: "ZIP 解压长度不一致。")) }
            let actualCRC = data.withUnsafeBytes { buffer in crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
            guard UInt32(actualCRC) == expectedCRC else { throw PluginError.unsupported(String(localized: "ZIP 文件校验失败。")) }
            guard files[path] == nil else { throw PluginError.unsupported(String(localized: "ZIP 包含重名文件。")) }
            files[path] = data
        }
        return try normalize(files)
    }

    /// A release may wrap its plugin in one directory. Locate a valid manifest with its JS entry.
    func normalize(_ files: [String: Data]) throws -> [String: Data] {
        var candidates: [String] = []
        var sourceOnlyCandidates: [String] = []
        for path in files.keys where path == "manifest.json" || path.hasSuffix("/manifest.json") {
            guard let data = files[path], let raw = try? JSONValue.decode(data: data),
                  raw["display_name"]?.stringValue != nil, let js = raw["js"]?.stringValue,
                  GitHubPluginDownloader.isSafeRelativePath(js) else { continue }
            let prefix = String(path.dropLast("manifest.json".count))
            sourceOnlyCandidates.append(prefix)
            if files[prefix + js] != nil { candidates.append(prefix) }
        }
        if candidates.contains("") { return files }
        // Preserve a source-only plugin, letting the adapter report its missing built entry.
        if candidates.isEmpty { candidates = sourceOnlyCandidates }
        candidates.sort { $0.count < $1.count }
        guard let prefix = candidates.first else { throw PluginError.invalidManifest }
        guard candidates.filter({ $0.count == prefix.count }).count == 1 else {
            throw PluginError.unsupported(String(localized: "仓库中存在多个插件入口，请导入需要的插件子目录。"))
        }
        return Dictionary(uniqueKeysWithValues: files.compactMap { path, data in
            guard path.hasPrefix(prefix) else { return nil }
            return (String(path.dropFirst(prefix.count)), data)
        })
    }

    private func inflateRaw(_ compressed: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw PluginError.unsupported(String(localized: "无法初始化 ZIP 解压。")) }
        defer { inflateEnd(&stream) }
        var output = Data(count: max(size, 1))
        let status = compressed.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(compressed.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(max(size, 1))
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == uLong(size) else { throw PluginError.unsupported(String(localized: "ZIP 数据解压失败。")) }
        output.count = size
        return output
    }

    private func value16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0xffff }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }
    private func value32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0xffff_ffff }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

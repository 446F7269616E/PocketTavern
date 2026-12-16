import Foundation
import zlib

/// A single portable backup member. The ZIP directory never supplies a filesystem path.
nonisolated struct BackupZIP {
    private static let name = Data("PocketTavern.ptbackup".utf8)
    private static let blockSize = 256 * 1024
    private let size: UInt64
    private var compressed: UInt64 = 0
    private var crc: UInt32 = 0

    // Reserve room for deflate expansion and the central directory near 4 GiB.
    private var extended: Bool { size >= 4_000_000_000 }
    private var version: UInt16 { extended ? 45 : 20 }

    private func header(central: Bool) -> Data {
        var bytes = Data()
        bytes.appendLE(central ? UInt32(0x02014b50) : UInt32(0x04034b50))
        if central { bytes.appendLE(version) }
        bytes.appendLE(version)
        bytes.appendLE(UInt16(0))
        bytes.appendLE(UInt16(Z_DEFLATED))
        bytes.appendLE(UInt16(0))
        bytes.appendLE(UInt16(33))
        bytes.appendLE(crc)
        bytes.appendLE(extended ? UInt32.max : UInt32(clamping: compressed))
        bytes.appendLE(extended ? UInt32.max : UInt32(clamping: size))
        bytes.appendLE(UInt16(Self.name.count))
        bytes.appendLE(UInt16(extended ? 20 : 0))
        if central { bytes.append(Data(count: 14)) }
        bytes.append(Self.name)
        if extended {
            bytes.appendLE(UInt16(1))
            bytes.appendLE(UInt16(16))
            bytes.appendLE(size)
            bytes.appendLE(compressed)
        }
        return bytes
    }

    private func directory(at offset: UInt64) -> Data {
        var data = header(central: true)
        let length = UInt64(data.count)
        if extended {
            data.appendLE(UInt32(0x06064b50))
            data.appendLE(UInt64(44))
            data.appendLE(version)
            data.appendLE(version)
            data.appendLE(UInt64(0))
            data.appendLE(UInt64(1))
            data.appendLE(UInt64(1))
            data.appendLE(length)
            data.appendLE(offset)
            data.appendLE(UInt32(0x07064b50))
            data.appendLE(UInt32(0))
            data.appendLE(offset + length)
            data.appendLE(UInt32(1))
        }
        data.appendLE(UInt32(0x06054b50))
        data.appendLE(UInt32(0))
        data.appendLE(UInt16(1))
        data.appendLE(UInt16(1))
        data.appendLE(UInt32(length))
        data.appendLE(extended ? UInt32.max : UInt32(clamping: offset))
        data.appendLE(UInt16(0))
        return data
    }

    static func write(to file: FileHandle, size: UInt64, progress: Progress,
                      produce: (_ write: (Data) throws -> Void) throws -> Void) throws {
        var archive = Self(size: size)
        try file.write(contentsOf: archive.header(central: false))
        let start = try file.offset()
        progress.totalUnitCount = Int64(clamping: size)
        var stream = z_stream()
        var buffer = Data(count: blockSize)
        var processed: UInt64 = 0
        try withUnsafeMutablePointer(to: &stream) { pointer in
            guard deflateInit2_(pointer, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw CocoaError(.fileWriteUnknown)
            }
            defer { deflateEnd(pointer) }
            func encode(_ bytes: Data, final: Bool) throws {
                try bytes.withUnsafeBytes { raw in
                    let base = raw.bindMemory(to: Bytef.self).baseAddress
                    pointer.pointee.next_in = UnsafeMutablePointer(mutating: base)
                    pointer.pointee.avail_in = uInt(raw.count)
                    if !bytes.isEmpty { archive.crc = UInt32(crc32(uLong(archive.crc), base, uInt(raw.count))) }
                    while true {
                        if progress.isCancelled { throw CancellationError() }
                        try Task.checkCancellation()
                        let status = buffer.withUnsafeMutableBytes { output in
                            pointer.pointee.next_out = output.bindMemory(to: Bytef.self).baseAddress
                            pointer.pointee.avail_out = uInt(output.count)
                            return deflate(pointer, final ? Z_FINISH : Z_NO_FLUSH)
                        }
                        guard status == Z_OK || status == Z_STREAM_END else { throw CocoaError(.fileWriteUnknown) }
                        let count = blockSize - Int(pointer.pointee.avail_out)
                        if count > 0 { try file.write(contentsOf: buffer.prefix(count)) }
                        if final ? status == Z_STREAM_END : pointer.pointee.avail_in == 0 { break }
                    }
                }
            }
            try produce { chunk in
                guard !chunk.isEmpty else { return }
                try encode(chunk, final: false)
                processed += UInt64(chunk.count)
                progress.completedUnitCount = Int64(clamping: processed)
            }
            guard processed == size else { throw CocoaError(.fileReadCorruptFile) }
            try encode(Data(), final: true)
        }
        let end = try file.offset()
        archive.compressed = end - start
        try file.write(contentsOf: archive.directory(at: end))
        try file.seek(toOffset: 0)
        try file.write(contentsOf: archive.header(central: false))
        try file.synchronize()
    }

    static func isLocalBackup(_ file: URL) throws -> Bool {
        switch file.pathExtension.lowercased() {
        case "ptbackup": return true
        case "zip":
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            guard let header = try input.read(upToCount: 30 + name.count) else { return false }
            return header.starts(with: [0x50, 0x4b, 0x03, 0x04]) && header.dropFirst(30) == name
        default: return false
        }
    }

    static func extract(from url: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let corrupt = CocoaError(.fileReadCorruptFile)
        let length = try input.seekToEnd()
        try input.seek(toOffset: 0)
        func read(_ count: Int) throws -> Data {
            guard let data = try input.read(upToCount: count), data.count == count else { throw corrupt }
            return data
        }
        let fixed = try read(30)
        guard fixed.readLE(UInt32.self, at: 0) == 0x04034b50 else { throw corrupt }
        let extraLength = Int(fixed.readLE(UInt16.self, at: 28))
        guard extraLength == 0 || extraLength == 20 else { throw corrupt }
        let local = fixed + (try read(name.count + extraLength))
        let size = extraLength == 0 ? UInt64(fixed.readLE(UInt32.self, at: 22))
            : local.readLE(UInt64.self, at: 34 + name.count)
        let compressed = extraLength == 0 ? UInt64(fixed.readLE(UInt32.self, at: 18))
            : local.readLE(UInt64.self, at: 42 + name.count)
        let archive = Self(size: size, compressed: compressed, crc: fixed.readLE(UInt32.self, at: 14))
        let start = UInt64(local.count)
        guard local == archive.header(central: false), compressed <= length - start else { throw corrupt }
        let end = start + compressed
        let directory = archive.directory(at: end)
        guard length - end == UInt64(directory.count) else { throw corrupt }
        try input.seek(toOffset: end)
        guard try read(directory.count) == directory else { throw corrupt }
        try input.seek(toOffset: start)
        if let free = try FileManager.default.attributesOfFileSystem(forPath: destination.deletingLastPathComponent().path)[.systemFreeSize] as? NSNumber,
           size > free.uint64Value { throw CocoaError(.fileWriteOutOfSpace) }
        try Data().write(to: destination, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var stream = z_stream()
        var buffer = Data(count: blockSize)
        var remaining = compressed
        var written: UInt64 = 0
        var checksum: uLong = 0
        try withUnsafeMutablePointer(to: &stream) { pointer in
            guard inflateInit2_(pointer, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw corrupt }
            defer { inflateEnd(pointer) }
            var status = Z_OK
            while status != Z_STREAM_END {
                let count = Int(min(UInt64(blockSize), remaining))
                let chunk = count == 0 ? Data() : try read(count)
                remaining -= UInt64(count)
                try chunk.withUnsafeBytes { raw in
                    pointer.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                    pointer.pointee.avail_in = uInt(raw.count)
                    repeat {
                        try Task.checkCancellation()
                        let produced = buffer.withUnsafeMutableBytes { out in
                            let base = out.bindMemory(to: Bytef.self).baseAddress
                            pointer.pointee.next_out = base
                            pointer.pointee.avail_out = uInt(out.count)
                            status = inflate(pointer, Z_NO_FLUSH)
                            let bytes = uInt(out.count) - pointer.pointee.avail_out
                            checksum = crc32(checksum, base, bytes)
                            return Int(bytes)
                        }
                        guard status == Z_OK || status == Z_STREAM_END, UInt64(produced) <= size - written else { throw corrupt }
                        written += UInt64(produced)
                        if produced > 0 { try output.write(contentsOf: buffer.prefix(produced)) }
                    } while pointer.pointee.avail_in > 0 && status != Z_STREAM_END
                }
            }
            guard remaining == 0, pointer.pointee.avail_in == 0, written == size, checksum == archive.crc else { throw corrupt }
        }
    }
}

private extension Data {
    nonisolated mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    nonisolated func readLE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
    }
}

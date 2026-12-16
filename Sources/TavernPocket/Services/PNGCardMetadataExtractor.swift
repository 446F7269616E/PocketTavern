import Foundation

enum PNGCardMetadataError: LocalizedError {
    case invalidPNG
    case malformedChunk
    case metadataNotFound
    case invalidMetadata

    var errorDescription: String? {
        switch self {
        case .invalidPNG: String(localized: "该文件不是有效的 PNG 图片。")
        case .malformedChunk: String(localized: "PNG 元数据块不完整。")
        case .metadataNotFound: String(localized: "图片未包含 SillyTavern 角色卡元数据（chara 或 ccv3）。")
        case .invalidMetadata: String(localized: "角色卡元数据不是有效 JSON。")
        }
    }
}

/// SillyTavern writes card JSON as Base64 text in PNG `tEXt` chunks. The newest
/// `ccv3` payload takes precedence over `chara`, matching SillyTavern's parser.
struct PNGCardMetadataExtractor {
    func extract(from data: Data) throws -> (raw: JSONValue, source: CharacterCardSource) {
        var stream = try PNGMetadataChunks(data: data)
        var payloads: [String: String] = [:]
        var ended = false
        while let chunk = try stream.next() {
            if chunk.kind == 0x49454E44 {
                guard chunk.body.isEmpty else { throw PNGCardMetadataError.malformedChunk }
                ended = true
                break
            }
            guard chunk.kind == 0x74455874, let separator = chunk.body.firstIndex(of: 0) else { continue }
            let keyword = String(decoding: chunk.body[..<separator], as: UTF8.self).lowercased()
            guard ["ccv3", "chara"].contains(keyword), payloads[keyword] == nil else { continue }
            let bytes = chunk.body[chunk.body.index(after: separator)...]
            if let value = String(data: Data(bytes), encoding: .isoLatin1) { payloads[keyword] = value }
        }
        guard ended else { throw PNGCardMetadataError.malformedChunk }
        for (keyword, source) in [("ccv3", CharacterCardSource.pngCCV3), ("chara", .pngChara)] {
            guard let encoded = payloads[keyword] else { continue }
            guard let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  let value = try? JSONValue.decode(data: bytes), value.objectValue != nil else {
                throw PNGCardMetadataError.invalidMetadata
            }
            return (value, source)
        }
        throw PNGCardMetadataError.metadataNotFound
    }
}

nonisolated private struct PNGMetadataChunks {
    struct Chunk {
        let kind: UInt32
        let body: Data.SubSequence
    }
    let data: Data
    var cursor: Data.Index

    init(data: Data) throws {
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw PNGCardMetadataError.invalidPNG }
        self.data = data
        cursor = data.startIndex + 8
    }

    mutating func next() throws -> Chunk? {
        guard cursor < data.endIndex else { return nil }
        guard data.endIndex - cursor >= 12 else { throw PNGCardMetadataError.malformedChunk }
        let count = Int(integer(at: cursor))
        guard count <= data.endIndex - cursor - 12 else { throw PNGCardMetadataError.malformedChunk }
        let kind = integer(at: cursor + 4)
        let start = cursor + 8
        cursor += 12 + count
        return Chunk(kind: kind, body: data[start..<(start + count)])
    }

    private func integer(at index: Data.Index) -> UInt32 {
        UInt32(data[index]) << 24 | UInt32(data[index + 1]) << 16
            | UInt32(data[index + 2]) << 8 | UInt32(data[index + 3])
    }
}

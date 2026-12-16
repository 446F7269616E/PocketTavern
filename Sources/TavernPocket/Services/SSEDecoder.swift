import Foundation

nonisolated struct SSEEvent: Sendable {
    let name: String
    let data: String
}

/// UTF-8 SSE framing following the HTML Standard. It accepts LF, CRLF and CR,
/// preserves multi-line data, and discards an event that lacks its blank-line
/// delimiter at EOF. Event IDs/retry never trigger automatic request replay.
nonisolated struct SSEDecoder {
    private var line: [UInt8] = []
    private var dataLines: [String] = []
    private var eventName = ""
    private var eventBytes = 0
    private var firstLine = true
    private var skipLineFeed = false
    private static let maximumLineBytes = 4 * 1_024 * 1_024
    private static let maximumEventBytes = 8 * 1_024 * 1_024

    mutating func consume(_ byte: UInt8) throws -> SSEEvent? {
        if skipLineFeed {
            skipLineFeed = false
            if byte == 10 { return nil }
        }
        if byte == 13 {
            skipLineFeed = true
            return try consumeLine()
        }
        if byte == 10 { return try consumeLine() }
        guard line.count < Self.maximumLineBytes else { throw APIStreamingError.responseTooLarge }
        line.append(byte)
        return nil
    }

    private mutating func consumeLine() throws -> SSEEvent? {
        var value = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if firstLine {
            firstLine = false
            if value.hasPrefix("\u{feff}") { value.removeFirst() }
        }
        if value.isEmpty {
            let event = dataLines.isEmpty ? nil : SSEEvent(
                name: eventName.isEmpty ? "message" : eventName,
                data: dataLines.joined(separator: "\n")
            )
            dataLines.removeAll(keepingCapacity: true)
            eventName = ""
            eventBytes = 0
            return event
        }
        if value.hasPrefix(":") { return nil }
        let colon = value.firstIndex(of: ":")
        let field = colon.map { String(value[..<$0]) } ?? value
        var content = colon.map { String(value[value.index(after: $0)...]) } ?? ""
        if content.hasPrefix(" ") { content.removeFirst() }
        switch field {
        case "data":
            eventBytes += content.utf8.count + 1
            guard eventBytes <= Self.maximumEventBytes else { throw APIStreamingError.responseTooLarge }
            dataLines.append(content)
        case "event": eventName = content
        default: break
        }
        return nil
    }
}

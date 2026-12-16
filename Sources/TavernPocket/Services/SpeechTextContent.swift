import Foundation

/// Offline extraction only: never instantiate a web view or an HTML attributed
/// string importer, either of which could load an author's remote resources.
nonisolated enum SpeechTextContent {
    static func plainText(from source: String) -> String {
        guard source.utf8.count <= 4 * 1_024 * 1_024 else { return "" }
        let html = MessageHTMLContent(source, renderCodeBlocks: true).source
        let fences = try! NSRegularExpression(pattern: #"(?ims)^ {0,3}(`{3,}|~{3,})[ \t]*(?:html|htm)\b[^\r\n]*\r?\n(.*?)^ {0,3}\1[ \t]*\r?$"#)
        let prose = fences.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "$2")
        let visible = visibleHTML(prose)
        let decoded = decodeEntities(visible)
        guard let markdown = try? AttributedString(markdown: decoded, options: .init(interpretedSyntax: .full)) else {
            return normalized(decoded)
        }
        var result = "", previousBlock: Int?
        for run in markdown.runs {
            if run.imageURL != nil { continue }
            if run.inlinePresentationIntent?.contains(.code) == true { continue }
            let intents = run.presentationIntent?.components ?? []
            if intents.contains(where: { if case .codeBlock = $0.kind { return true }; return false }) { continue }
            let block = intents.first?.identity
            if let previousBlock, block != previousBlock { result += "\n" }
            result += String(markdown[run.range].characters)
            previousBlock = block
        }
        return normalized(result)
    }

    /// Bound both UTF-16 and provider character counts, preserving whole Unicode
    /// characters and preferring sentence/paragraph ends near a segment boundary.
    static func segments(_ text: String, limit: Int = 3_500) throws -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = [], start = text.startIndex
        let breaks = CharacterSet(charactersIn: "。！？!?；;\n")
        while start < text.endIndex {
            try Task.checkCancellation()
            var end = start, preferred: String.Index?, length = 0
            while end < text.endIndex {
                let next = text.index(after: end)
                let width = text[end..<next].utf16.count
                if length + width > limit { break }
                length += width
                if length >= limit / 2, text[end].unicodeScalars.contains(where: breaks.contains) { preferred = next }
                end = next
            }
            guard end > start else { throw SpeechPlaybackError.textTooLong }
            if end < text.endIndex, let preferred { end = preferred }
            let segment = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !segment.isEmpty { result.append(segment) }
            start = end
        }
        return result
    }

    private static let omitted: Set<String> = [
        "script", "style", "head", "template", "noscript", "iframe", "object", "svg", "canvas",
        "think", "thinking", "reasoning", "analysis", "updatevariable", "jsonpatch", "stat_data"
    ]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "blockquote", "br", "hr"]
    private static let voidTags: Set<String> = ["br", "hr", "img", "input", "meta", "link", "source", "wbr", "embed", "area", "base", "col", "param", "track"]

    private static func visibleHTML(_ source: String) -> String {
        var output = "", index = source.startIndex
        var suppressed: [String] = []
        while index < source.endIndex {
            guard source[index] == "<" else {
                if suppressed.isEmpty { output.append(source[index]) }
                index = source.index(after: index)
                continue
            }
            if source[index...].hasPrefix("<!--") {
                index = source.range(of: "-->", range: index..<source.endIndex)?.upperBound ?? source.endIndex
                continue
            }
            var end = source.index(after: index), quote: Character?
            while end < source.endIndex {
                let character = source[end]
                if let current = quote { if character == current { quote = nil } }
                else if character == "\"" || character == "'" { quote = character }
                else if character == ">" { break }
                end = source.index(after: end)
            }
            guard end < source.endIndex else {
                if suppressed.isEmpty { output.append(contentsOf: source[index...]) }
                break
            }
            let raw = String(source[source.index(after: index)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            let closing = raw.hasPrefix("/")
            let body = closing ? raw.dropFirst() : raw[...]
            let name = String(body.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })).lowercased()
            guard body.first?.isLetter == true, !name.isEmpty else {
                if suppressed.isEmpty, !raw.hasPrefix("!") { output.append(contentsOf: source[index...end]) }
                index = source.index(after: end); continue
            }
            if closing {
                if let last = suppressed.lastIndex(of: name) { suppressed.removeSubrange(last...) }
            } else if !raw.hasSuffix("/"), !voidTags.contains(name),
                      !suppressed.isEmpty || omitted.contains(name) || isHidden(raw) {
                suppressed.append(name)
            }
            if suppressed.isEmpty, blocks.contains(name) { output += "\n" }
            index = source.index(after: end)
        }
        return output
    }

    private static func isHidden(_ tag: String) -> Bool {
        tag.range(of: #"(?i)\s(?:hidden(?:\s|=|$)|aria-hidden\s*=\s*["']?true\b)|(?:display\s*:\s*none|visibility\s*:\s*hidden)"#, options: .regularExpression) != nil
    }

    private static func decodeEntities(_ source: String) -> String {
        let names = ["amp":"&", "lt":"<", "gt":">", "quot":"\"", "apos":"'", "nbsp":" ", "mdash":"—", "ndash":"–", "hellip":"…", "ldquo":"“", "rdquo":"”", "lsquo":"‘", "rsquo":"’"]
        let pattern = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
        var result = source
        for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).reversed() {
            guard let range = Range(match.range, in: result), let keyRange = Range(match.range(at: 1), in: source) else { continue }
            let key = String(source[keyRange])
            let code = key.hasPrefix("#x") ? UInt32(key.dropFirst(2), radix: 16) : key.hasPrefix("#") ? UInt32(key.dropFirst()) : nil
            let replacement = code.flatMap(Unicode.Scalar.init).map(String.init) ?? names[key]
            if let replacement { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: #"[\t ]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n[\s\n]*\n"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

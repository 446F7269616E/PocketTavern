import Foundation
import JavaScriptCore
#if canImport(FoundationXML)
import FoundationXML
#endif

nonisolated struct CodeSyntaxSpan: Equatable, Sendable {
    let text: String
    let scope: String?
}

/// A bundled parser handles syntax; code is never evaluated. One serial context
/// serves completed code blocks off the UI actor, with a bounded theme-free cache.
actor CodeSyntaxHighlighter {
    static let shared = CodeSyntaxHighlighter()
    nonisolated static let highlightLimit = 64 * 1024
    nonisolated static let autoHighlightLimit = 8 * 1024
    nonisolated static let autoHighlightLanguages = [
        "bash", "cpp", "csharp", "css", "go", "java", "javascript", "json", "kotlin",
        "python", "rust", "sql", "swift", "typescript", "xml", "yaml"
    ]
    private let librarySource: String?
    private var context: JSContext?
    private var attemptedLoad = false
    private var cache: [String: [CodeSyntaxSpan]] = [:]
    private var order: [String] = []
    private var cachedBytes = 0

    init(librarySource: String? = nil) { self.librarySource = librarySource }

    func highlight(_ source: String, language: String?) -> [CodeSyntaxSpan] {
        let plain = [CodeSyntaxSpan(text: source, scope: nil)]
        let language = language?.split(whereSeparator: \.isWhitespace).first?.lowercased()
        let size = source.utf8.count
        guard size > 0, size <= Self.highlightLimit,
              language != nil || size <= Self.autoHighlightLimit else { return plain }
        let key = (language ?? "") + "\n" + source
        if let cached = cache[key] { return cached }
        guard let context = preparedContext(), let engine = context.objectForKeyedSubscript("hljs"),
              !engine.isUndefined else { return plain }
        context.exception = nil
        let result: JSValue?
        if let language {
            guard engine.invokeMethod("getLanguage", withArguments: [language])?.isUndefined == false else { return plain }
            result = engine.invokeMethod("highlight", withArguments: [source, ["language": language, "ignoreIllegals": true]])
        } else {
            result = engine.invokeMethod("highlightAuto", withArguments: [source, Self.autoHighlightLanguages])
            guard (result?.forProperty("relevance")?.toInt32() ?? 0) > 0 else { return plain }
        }
        guard context.exception == nil, let html = result?.forProperty("value")?.toString() else { return plain }
        // XML normalizes CR and CRLF unless CR is represented by a reference.
        let escaped = html.replacingOccurrences(of: "\r", with: "&#13;")
        let parser = XMLParser(data: Data(("<code>" + escaped + "</code>").utf8))
        let tokens = HighlightTokenParser()
        parser.delegate = tokens
        guard parser.parse(), tokens.spans.map(\.text).joined().utf8.elementsEqual(source.utf8) else { return plain }
        let spans = tokens.spans
        let cost = key.utf8.count * 2
        cache[key] = spans; order.append(key); cachedBytes += cost
        while order.count > 128 || cachedBytes > 2 * 1024 * 1024 {
            let oldest = order.removeFirst()
            cachedBytes -= oldest.utf8.count * 2
            cache[oldest] = nil
        }
        return spans
    }

    private func preparedContext() -> JSContext? {
        if attemptedLoad { return context }
        attemptedLoad = true
        let source = librarySource ?? Bundle.main.url(forResource: "highlight-11.11.1.min", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        guard let source, let candidate = JSContext() else { return nil }
        candidate.evaluateScript(source)
        guard candidate.exception == nil else { return nil }
        context = candidate
        return candidate
    }
}

nonisolated private final class HighlightTokenParser: NSObject, XMLParserDelegate {
    private var scopes: [String?] = []
    private var buffer = ""
    private var bufferScope: String?
    private(set) var spans: [CodeSyntaxSpan] = []
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        scopes.append(attributeDict["class"] ?? scopes.last.flatMap { $0 })
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = scopes.popLast() }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        let scope = scopes.last.flatMap { $0 }
        if scope != bufferScope { flush(); bufferScope = scope }
        buffer += string
    }

    func parserDidEndDocument(_ parser: XMLParser) { flush() }

    private func flush() {
        guard !buffer.isEmpty else { return }
        spans.append(.init(text: buffer, scope: bufferScope))
        buffer = ""
    }
}

import Foundation
import JavaScriptCore

/// Classifies transformed display text using the same Markdown grammar as the
/// mixed WebKit renderer. Author documents still go straight to the HTML parser.
nonisolated struct MessageHTMLContent {
    enum Format: Equatable { case document, fragment, markdown }

    let source: String
    let format: Format
    let containsHTML: Bool
    let containsStructuredMarkdown: Bool
    let requiresWebClassification: Bool

    init(_ text: String, renderCodeBlocks: Bool = false, renderMarkdown: Bool = true) {
        let sourceRange = text.contains("<") ? NSRange(text.startIndex..., in: text) : nil
        // A document header at the top level is unambiguously HTML. Send it to
        // WebKit without lexing its author styles and scripts as Markdown.
        if let sourceRange, Self.topLevelDocumentStart.firstMatch(in: text, range: sourceRange) != nil {
            source = text
            format = .document
            containsHTML = true
            containsStructuredMarkdown = false
            requiresWebClassification = false
            return
        }
        let hasTagCandidate = sourceRange.map { Self.htmlTag.firstMatch(in: text, range: $0) != nil } ?? false
        let classification = hasTagCandidate
            ? MarkdownHTMLClassifier.shared.classify(text, renderCodeBlocks: renderCodeBlocks, renderMarkdown: renderMarkdown)
            : nil
        let unwrapped = classification?.standaloneCode
        source = unwrapped ?? text
        containsHTML = unwrapped != nil || classification?.containsHTML == true
        containsStructuredMarkdown = classification?.containsMarkdown == true
        // The bundled lexer in WebKit can still inspect these candidates. Do
        // not turn a failed native classification into an ordinary text row.
        requiresWebClassification = hasTagCandidate && classification == nil

        guard unwrapped != nil || classification?.startsWithHTML == true else {
            format = .markdown
            return
        }
        let candidate = source.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{feff}")))
        let range = NSRange(candidate.startIndex..., in: candidate)
        if unwrapped != nil, Self.documentStart.firstMatch(in: candidate, range: range) != nil {
            format = .document
        } else if unwrapped != nil || (!containsStructuredMarkdown && candidate.hasSuffix(">")) {
            format = .fragment
        } else {
            format = .markdown
        }
    }

    var usesNativeParser: Bool { format != .markdown }

    /// A visible author page can ask before initializing declared network
    /// dependencies. Ordinary prose links are not treated as fetch requests.
    static func hasExternalResourceReferences(_ source: String) -> Bool {
        externalResourceReference.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil
    }

    private static let externalResourceReference = try! NSRegularExpression(
        pattern: #"(?is)(?:<(?:script|link|img|iframe|source|video|audio|track|embed|object|base)\b[^>]*(?:src|href|poster|data)\s*=\s*['"`]?\s*|(?:@import\s*|url\s*\(\s*|\bimport\s*(?:\(\s*)?|\bfrom\s+|\bfetch\s*\(\s*|\.(?:load|get|getScript)\s*\(\s*)['"`]?\s*)(?:https?:)?//"#)

    static func containsHTML(_ text: String, renderCodeBlocks: Bool = false) -> Bool {
        MessageHTMLContent(text, renderCodeBlocks: renderCodeBlocks).containsHTML
    }

    static let htmlCodeLanguages = ["html", "htm"]
    // A standalone preview must start as markup. A tag string elsewhere in
    // unnamed code is insufficient to promote the entire sample to a page.
    static let htmlCodePrefix = #"^(?:\s|<!--(?:(?!-->)[\s\S])*-->)*"#

    static func htmlCodePolicyBootstrap(_ policyJSON: String) -> String {
        "window.__tpHTMLCodePolicy=\(policyJSON);window.__tpSelectHTMLPreviews=\(htmlCodePreviewFactory)(window.__tpHTMLCodePolicy);"
    }

    /// The same top-level token selection drives the native display route
    /// and WebKit's rendering. Never walk into a Markdown container here.
    fileprivate static let htmlCodePreviewFactory = #"""
    (({enabled, markdownEnabled, tagPattern, htmlPrefix, languages}) => {
      const startsWithTag = new RegExp(htmlPrefix + '(?:' + tagPattern + ')', 'i');
      const startsWithDocument = new RegExp(htmlPrefix + '(?:<!doctype\\s+html(?=[\\s>])|<html(?=[\\s>]))', 'i');
      const htmlLanguages = new Set(languages);
      const commentOnly = /^\s*(?:<!--(?:(?!-->)[\s\S])*-->\s*)+$/;
      const isClosedCode = token => {
        if (token.codeBlockStyle === 'indented') return true;
        const opening = token.raw.match(/^ {0,3}(`{3,}|~{3,})[^\n]*\n/);
        const closing = token.raw.trimEnd().split('\n').at(-1).match(/^ {0,3}(`{3,}|~{3,})$/);
        return !!opening && !!closing && closing[1][0] === opening[1][0] && closing[1].length >= opening[1].length;
      };
      return tokens => {
        const previews = new Set();
        if (!enabled) return {previews, standalone: null};
        const visible = tokens.filter(token => token.type !== 'space' && (token.type !== 'html' || !commentOnly.test(token.raw)));
        const standalone = visible.length === 1 ? visible[0] : null;
        for (const token of tokens) {
          if (token.type !== 'code' || !startsWithTag.test(token.text) || !isClosedCode(token)) continue;
          const language = (token.lang || '').trim().split(/\s+/)[0].toLowerCase();
          if (language && !htmlLanguages.has(language)) continue;
          if (token === standalone || !markdownEnabled
              || (token.codeBlockStyle !== 'indented' && (language || startsWithDocument.test(token.text)))) {
            previews.add(token);
          }
        }
        return {previews, standalone};
      };
    })
    """#

    static func securityPolicy(runScripts: Bool, allowExternalResources: Bool) -> String {
        let allowExternalResources = AppEdition.allowsExternalResources && allowExternalResources
        let remote = allowExternalResources ? "https: http:" : ""
        let runsAuthorScripts = AppEdition.allowsAuthorCode && runScripts
        let scripts = runsAuthorScripts ? "'unsafe-inline' 'unsafe-eval' blob: data: \(remote)" : "'none'"
        let workers = runsAuthorScripts ? "blob: data: \(remote)" : "'none'"
        let frameSources = AppEdition.allowsAuthorCode ? "about: blob: data: \(remote)" : "about: blob: data:"
        // Imported HTML often declares its CDN/site directory with <base>.
        // Disallowing every base even after consent resolves relative assets
        // against the synthetic host instead. The fetch directives still gate
        // every resulting request, and an unapproved remote base stays blocked.
        let base = allowExternalResources ? "https: http:" : "'none'"
        // Generated resources remain local even with external networking off.
        // Blob-backed styles/fonts, workers and fetch(blob/data) are normal
        // browser APIs used by reusable HTML widgets and resource exporters.
        return "default-src 'none'; script-src \(scripts); style-src 'unsafe-inline' blob: data: \(remote); img-src data: blob: \(remote); media-src data: blob: \(remote); font-src data: blob: \(remote); connect-src blob: data: \(AppEdition.allowsAuthorCode && allowExternalResources ? "https: http: wss: ws:" : ""); worker-src \(workers); frame-src \(frameSources); base-uri \(base); form-action 'none'"
    }

    /// Insert support metadata before author scripts while preserving the
    /// document's actual head/body and parser-time script lifecycle.
    func document(supportHead: String) -> String {
        guard format == .document else {
            let body = format == .fragment ? source : "<div id=\"tp-content\"></div>"
            return "<!doctype html><html><head>\(supportHead)</head><body>\(body)</body></html>"
        }
        var result = source
        if let location = Self.headInsertion(in: result) {
            let metadata = location.hasExplicitHead ? supportHead : "<head>\(supportHead)</head>"
            result.insert(contentsOf: metadata, at: location.index)
        } else {
            result = "<!doctype html><html><head>\(supportHead)</head>\(result)</html>"
        }
        return result
    }

    static let htmlTagPattern = #"<!doctype\s+html\b|</?(?:html|head|title|base|meta|link|body|main|header|footer|nav|aside|address|div|span|p|br|hr|a|h[1-6]|hgroup|b|strong|em|i|u|s|small|sup|sub|abbr|bdi|bdo|cite|data|dfn|kbd|mark|q|rp|rt|ruby|samp|time|var|wbr|blockquote|pre|code|figure|figcaption|ul|ol|li|dl|dt|dd|menu|section|article|search|ins|del|center|font|big|strike|tt|style|script|noscript|iframe|object|param|embed|details|summary|dialog|template|slot|table|thead|tbody|tfoot|tr|td|th|caption|col|colgroup|img|picture|map|area|source|track|video|audio|canvas|button|form|input|label|select|option|optgroup|datalist|output|progress|meter|textarea|fieldset|legend|svg|path|math|[a-z][a-z0-9._-]*-[a-z0-9._-]*)(?=[\s/>])"#
    private static let htmlTag = try! NSRegularExpression(pattern: htmlTagPattern, options: .caseInsensitive)
    private static let documentStart = try! NSRegularExpression(pattern: #"(?is)^(?:\s|(?><!--.*?-->))*(?:<!doctype\s+html\b|<html(?=[\s>])|<head(?=[\s>])|<body(?=[\s>]))"#)
    // Keep four-space and tab-indented examples on the Markdown path, also
    // after leading blank lines or HTML comments.
    private static let topLevelDocumentStart = try! NSRegularExpression(
        pattern: #"(?is)^\x{FEFF}?(?:[ \t]*(?:\r\n|\n|\r))* {0,3}(?:(?><!--.*?-->)[ \t]*(?:(?:\r\n|\n|\r)(?:[ \t]*(?:\r\n|\n|\r))* {0,3})?)*(?:<!doctype\s+html(?=[\s>])|<(?:html|head|body)(?=[\s>]))"#)

    private static let documentPreamble = try! NSRegularExpression(
        pattern: #"(?is)(?:[\s\x{FEFF}]|(?><!--.*?-->))*+<(html|head|!doctype\s+html)(?=[\s>])(?:[^<>"']|"[^"]*"|'[^']*')*>"#)

    /// Only an explicit head in the document preamble can precede metadata.
    /// Later tags can belong to the body, a template or a script string.
    private static func headInsertion(in source: String) -> (index: String.Index, hasExplicitHead: Bool)? {
        var cursor = source.startIndex
        // At most the doctype, html and head tags are relevant.
        for _ in 0..<3 {
            guard let match = documentPreamble.firstMatch(in: source, options: .anchored, range: NSRange(cursor..., in: source)),
                  let token = Range(match.range, in: source),
                  let name = Range(match.range(at: 1), in: source) else { break }
            cursor = token.upperBound
            if source[name].lowercased() == "head" { return (cursor, true) }
        }
        return cursor == source.startIndex ? nil : (cursor, false)
    }
}

/// The bundled lexer runs in a private context with no browser or host bridge.
/// Ordinary text bypasses it. Serialize access for native callers on any actor.
nonisolated private final class MarkdownHTMLClassifier: @unchecked Sendable {
    struct Classification {
        let containsHTML: Bool
        let startsWithHTML: Bool
        let containsMarkdown: Bool
        let standaloneCode: String?
    }

    static let shared = MarkdownHTMLClassifier()
    private let lock = NSLock()
    private let classifier: JSValue? = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "marked-15.0.12.umd", withExtension: "js"),
              let library = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript(library)
        guard context.exception == nil else { return nil }
        return context.evaluateScript(MarkdownHTMLClassifier.classifierSource)
    }()

    func classify(_ text: String, renderCodeBlocks: Bool, renderMarkdown: Bool) -> Classification? {
        lock.withLock {
            guard let result = classifier?.call(withArguments: [
                text, renderCodeBlocks, renderMarkdown, MessageHTMLContent.htmlTagPattern,
                MessageHTMLContent.htmlCodePrefix, MessageHTMLContent.htmlCodeLanguages
            ]), let values = result.toDictionary(),
                  let containsHTML = values["containsHTML"] as? Bool,
                  let startsWithHTML = values["startsWithHTML"] as? Bool,
                  let containsMarkdown = values["containsMarkdown"] as? Bool else { return nil }
            return Classification(containsHTML: containsHTML, startsWithHTML: startsWithHTML,
                                  containsMarkdown: containsMarkdown,
                                  standaloneCode: values["standaloneCode"] as? String)
        }
    }

    private static let classifierSource = #"""
    ((source, renderCodeBlocks, renderMarkdown, tagPattern, htmlPrefix, htmlLanguages) => {
      const markdownSource = source.replace(/^\uFEFF/, '');
      const tokens = marked.lexer(markdownSource).filter(token => token.type !== 'space');
      const startsWithTag = new RegExp(htmlPrefix + '(?:' + tagPattern + ')', 'i');
      // Marked can represent an HTML block as one raw token. Skip comments
      // and consume quoted attributes before checking the next tag.
      const htmlLexemes = /<!--[\s\S]*?(?:-->|$)|<!doctype\s+html\b[^>]*>|<\/?[a-z][\w:.-]*(?=[\s/>])(?:[^<>"']|"[^"]*"|'[^']*')*>/gi;
      const selectPreviews = \#(MessageHTMLContent.htmlCodePreviewFactory);
      const {previews, standalone} = selectPreviews({
        enabled: renderCodeBlocks, markdownEnabled: renderMarkdown, tagPattern, htmlPrefix, languages: htmlLanguages
      })(tokens);
      const standaloneCode = previews.has(standalone) ? standalone.text : null;
      const ordinary = new Set(['space', 'paragraph', 'text', 'escape', 'html', 'br']);
      let containsHTML = previews.size > 0, containsMarkdown = false;
      marked.walkTokens(tokens, token => {
        if (!containsHTML && token.type === 'html') {
          for (const [tag] of token.raw.matchAll(htmlLexemes)) {
            if (!startsWithTag.test(tag)) continue;
            containsHTML = true;
            break;
          }
        }
        if (!ordinary.has(token.type)) containsMarkdown = true;
      });
      const first = tokens[0];
      const startsWithHTML = containsHTML && (first?.type === 'html' || first?.tokens?.[0]?.type === 'html')
        && startsWithTag.test(markdownSource);
      return {containsHTML, startsWithHTML, containsMarkdown, standaloneCode};
    })
    """#
}

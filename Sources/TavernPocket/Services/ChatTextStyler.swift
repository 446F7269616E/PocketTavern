import SwiftUI
import UIKit

/// Small carry state, independent of the number of received streaming chunks.
struct ChatQuoteStreamState {
    fileprivate var closingQuote: Character?
    fileprivate var escaped = false
    fileprivate var previous: Character?
    fileprivate var pendingBackticks = 0
    fileprivate var codeDelimiter: Int?
    mutating func reset() { self = .init() }
}

/// Native semantic colors; explicit inline HTML colors take precedence. Text and
/// formatting metadata are presentation only and never enter the model history.
@MainActor enum ChatTextStyler {
    private static let quotes = try? NSRegularExpression(pattern: #"(?s)“[^”]*”|「[^」]*」|『[^』]*』|＂[^＂]*＂|＇[^＇]*＇|\"(?:[^\"\\]|\\.)*\"|‘[^’]*’|(?<![A-Za-z0-9])'(?:[^'\\]|\\.)*'(?![A-Za-z0-9])"#)

    static func style(_ source: AttributedString, appearance: ChatAppearance, accent: Color) -> AttributedString {
        var result = source
        for run in source.runs {
            guard run.foregroundColor == nil else { continue }
            let intents = run.inlinePresentationIntent ?? []
            if intents.contains(.code) || isCodeBlock(run.presentationIntent) { continue }
            if intents.contains(.stronglyEmphasized), let color = appearance.boldColor {
                result[run.range].foregroundColor = color.color
            } else if intents.contains(.emphasized), let color = appearance.italicColor {
                result[run.range].foregroundColor = color.color
            } else if let color = appearance.bodyColor { result[run.range].foregroundColor = color.color }
        }
        let plain = String(source.characters)
        if let quotes {
            for match in quotes.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let stringRange = Range(match.range, in: plain),
                      let lower = AttributedString.Index(stringRange.lowerBound, within: source),
                      let upper = AttributedString.Index(stringRange.upperBound, within: source) else { continue }
                // Explicit author colors and inline code keep their meaning.
                let quotedRuns = source[lower..<upper].runs
                guard quotedRuns.first?.inlinePresentationIntent?.contains(.code) != true,
                      quotedRuns.last?.inlinePresentationIntent?.contains(.code) != true else { continue }
                for run in source[lower..<upper].runs where run.foregroundColor == nil && !(run.inlinePresentationIntent?.contains(.code) ?? false) && !isCodeBlock(run.presentationIntent) {
                    // Slicing runs preserves their original full range. Only
                    // color the intersection, never the entire surrounding run.
                    let start = max(lower, run.range.lowerBound)
                    let end = min(upper, run.range.upperBound)
                    if start < end { result[start..<end].foregroundColor = appearance.quoteColor?.color ?? accent }
                }
            }
        }
        return result
    }

    private static func isCodeBlock(_ intent: PresentationIntent?) -> Bool {
        intent?.components.contains { if case .codeBlock = $0.kind { return true }; return false } == true
    }

    /// Style only newly appended text. Never joins or reparses the existing
    /// transcript; the caller resets carry state when a stream replaces text.
    static func attributedFragment(_ text: String, state: inout ChatQuoteStreamState,
                                   quoteColor: UIColor, baseAttributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes)
        var offset = 0
        var quoteStart: Int?
        func finishQuoteRun() {
            guard let start = quoteStart else { return }
            result.addAttribute(.foregroundColor, value: quoteColor, range: NSRange(location: start, length: offset - start))
            quoteStart = nil
        }
        func asciiWord(_ value: Character?) -> Bool {
            guard let value else { return false }
            return value.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) || (48...57).contains($0.value) }
        }
        for character in text {
            let length = character.utf16.count
            if character == "`" {
                finishQuoteRun()
                state.pendingBackticks += 1
                state.previous = character; offset += length; continue
            }
            if state.pendingBackticks > 0 {
                if let delimiter = state.codeDelimiter {
                    if state.pendingBackticks == delimiter || delimiter >= 3 && state.pendingBackticks >= 3 { state.codeDelimiter = nil }
                } else { state.codeDelimiter = state.pendingBackticks }
                state.pendingBackticks = 0
            }
            if state.codeDelimiter == nil {
                var quoted = state.closingQuote != nil
                if state.escaped { state.escaped = false }
                else if character == "\\" { state.escaped = true }
                else if let closing = state.closingQuote {
                    if character == closing { state.closingQuote = nil }
                } else if let closing = quotePairs[character], character != "'" || !asciiWord(state.previous) {
                    state.closingQuote = closing; quoted = true
                }
                if quoted {
                    if quoteStart == nil { quoteStart = offset }
                } else { finishQuoteRun() }
            }
            state.previous = character; offset += length
        }
        finishQuoteRun()
        return result
    }

    private static let quotePairs: [Character: Character] = ["“":"”", "‘":"’", "「":"」", "『":"』", "＂":"＂", "＇":"＇", "\"":"\"", "'":"'"]
}

/// A small native path for pure inline HTML. Layouts, scripts, stylesheets and
/// unsupported CSS remain in WebKit rather than losing author behavior.
@MainActor final class NativeInlineHTML: NSObject, XMLParserDelegate {
    private struct Style {
        var color: ChatColor?
        var bold = false
        var italic = false
        var code = false
    }
    private var stack = [Style()]
    private var output = AttributedString()
    private var unsupported = false

    static func parse(_ source: String) -> AttributedString? {
        guard source.utf8.count <= 131_072, source.contains("<"),
              !source.contains("*"), !source.contains("`"), !source.contains("["),
              !source.contains("_"), !source.contains("<!"), !source.contains("<?") else { return nil }
        let normalized = source.replacingOccurrences(of: #"<br\s*/?>"#, with: "<br/>", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "&nbsp;", with: "&#160;")
        guard let data = ("<tp-root>" + normalized + "</tp-root>").data(using: .utf8) else { return nil }
        let renderer = NativeInlineHTML()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = renderer
        guard parser.parse(), !renderer.unsupported else { return nil }
        return renderer.output
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        let tag = name.lowercased()
        guard ["tp-root", "span", "font", "b", "strong", "i", "em", "code", "br", "q"].contains(tag) else {
            unsupported = true; parser.abortParsing(); return
        }
        var style = stack.last ?? Style()
        if tag == "b" || tag == "strong" { style.bold = true }
        if tag == "i" || tag == "em" { style.italic = true }
        if tag == "code" { style.code = true }
        for (attribute, value) in attributes {
            if attribute.lowercased() == "color", tag == "font", let color = ChatColor(css: value) { style.color = color }
            else if attribute.lowercased() == "style" {
                for declaration in value.split(separator: ";") {
                    let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    guard pair.count == 2 else { unsupported = true; continue }
                    switch pair[0] {
                    case "color":
                        if let color = ChatColor(css: pair[1]) { style.color = color } else { unsupported = true }
                    case "font-weight": if pair[1] == "bold" || (Int(pair[1]) ?? 0) >= 600 { style.bold = true } else if pair[1] != "normal" { unsupported = true }
                    case "font-style": if pair[1] == "italic" { style.italic = true } else if pair[1] != "normal" { unsupported = true }
                    default: unsupported = true
                    }
                }
            } else { unsupported = true }
        }
        stack.append(style)
        if tag == "br" { append("\n") }
        if tag == "q" { append("“") }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name.lowercased() == "q" { append("”") }
        if stack.count > 1 { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { append(string) }

    private func append(_ text: String) {
        let style = stack.last ?? Style()
        var value = AttributedString(text)
        if let color = style.color { value.foregroundColor = color.color }
        var intents: InlinePresentationIntent = []
        if style.bold { intents.insert(.stronglyEmphasized) }
        if style.italic { intents.insert(.emphasized) }
        if style.code { intents.insert(.code) }
        if !intents.isEmpty { value.inlinePresentationIntent = intents }
        output += value
    }
}

import SwiftUI

@MainActor final class MessagePresentation {
    let text: String
    let reasoning: String?
    private let transformed: Bool
    private let appearance: ChatAppearance
    private let accent: Color
    private let allowsNativeHTML: Bool
    private let renderMarkdown: Bool
    private let renderCodeBlocks: Bool

    init(text: String, reasoning: String?, transformed: Bool, appearance: ChatAppearance, accent: Color,
         allowsNativeHTML: Bool, renderMarkdown: Bool, renderCodeBlocks: Bool) {
        self.text = text
        self.reasoning = reasoning
        self.transformed = transformed
        self.appearance = appearance
        self.accent = accent
        self.allowsNativeHTML = allowsNativeHTML
        self.renderMarkdown = renderMarkdown
        self.renderCodeBlocks = renderCodeBlocks
    }

    // A saved list preview needs only the display transform. Defer layout work
    // until a transcript actually asks to render this same projection.
    private struct Rendering {
        let markdown: AttributedString
        let nativeMarkdown: NativeMarkdownContent?
        let containsHTML: Bool
        let hasHTMLDisplayTransform: Bool
    }
    private lazy var rendering = makeRendering()
    private(set) lazy var listSnippet = String(MessageSnippet.plainText(text, limit: 4_096).prefix(180))
    var markdown: AttributedString { rendering.markdown }
    var nativeMarkdown: NativeMarkdownContent? { rendering.nativeMarkdown }
    var containsHTML: Bool { rendering.containsHTML }
    var hasHTMLDisplayTransform: Bool { rendering.hasHTMLDisplayTransform }

    private func makeRendering() -> Rendering {
        let classification = MessageHTMLContent(text, renderCodeBlocks: renderCodeBlocks, renderMarkdown: renderMarkdown)
        let hasHTML = classification.containsHTML || classification.requiresWebClassification
        // Imported display rules can build an interactive page for either
        // speaker. Keep that provenance in the cached display projection.
        let hasHTMLDisplayTransform = classification.containsHTML && transformed
        let nativeHTML: AttributedString?
        if classification.containsHTML, allowsNativeHTML, appearance.customCSS?.isEmpty ?? true,
           !classification.containsStructuredMarkdown,
           let inline = NativeInlineHTML.parse(text) {
            nativeHTML = inline
        } else {
            nativeHTML = nil
        }
        // Never feed disabled HTML into Markdown: its parser can discard tags
        // and author script/style source. Show the original projection instead.
        let allowsMarkdown = renderMarkdown && !(hasHTML && !allowsNativeHTML)
        let styled: AttributedString
        if hasHTML && allowsNativeHTML && nativeHTML == nil {
            // WebKit owns this projection; native text is rebuilt if HTML is disabled.
            styled = AttributedString()
        } else {
            let markdown = nativeHTML ?? (allowsMarkdown
                ? ((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                : AttributedString(text))
            styled = ChatTextStyler.style(markdown, appearance: appearance, accent: accent)
        }
        return Rendering(markdown: styled,
                         nativeMarkdown: hasHTML || !allowsMarkdown ? nil : NativeMarkdownContent(source: text, fallback: styled, appearance: appearance, accent: accent),
                         containsHTML: hasHTML && nativeHTML == nil, hasHTMLDisplayTransform: hasHTMLDisplayTransform)
    }
}

@MainActor final class MessagePresentationCache {
    private final class Entry: NSObject {
        let raw: String
        let rawReasoning: String?
        let characterID: UUID?
        let presetID: UUID?
        let presetRegex: [JSONValue]
        let macros: [String: String]
        let role: ChatMessage.Role
        let depth: Int?
        let appearance: ChatAppearance
        let allowsNativeHTML: Bool
        let renderMarkdown: Bool
        let renderCodeBlocks: Bool
        let accent: Color
        let generationState: MessageGenerationState?
        let variantID: UUID
        let value: MessagePresentation
        init(message: ChatMessage, characterID: UUID?, presetID: UUID?, presetRegex: [JSONValue], macros: [String: String], depth: Int?, appearance: ChatAppearance, accent: Color, allowsNativeHTML: Bool, renderMarkdown: Bool, renderCodeBlocks: Bool, value: MessagePresentation) {
            self.presetRegex = presetRegex
            self.renderMarkdown = renderMarkdown
            self.renderCodeBlocks = renderCodeBlocks
            raw = message.content; rawReasoning = message.reasoning; role = message.role; self.depth = depth; self.appearance = appearance; self.allowsNativeHTML = allowsNativeHTML
            self.characterID = characterID; self.presetID = presetID; self.value = value
            self.macros = macros
            self.accent = accent; generationState = message.generationState
            variantID = message.activeVariantID
        }
    }
    private let entries = NSCache<NSString, Entry>()
    init() { entries.countLimit = 256; entries.totalCostLimit = 8 * 1_024 * 1_024 }
    func removeAll() { entries.removeAllObjects() }
    func value(message: ChatMessage, conversationID: UUID?, characterID: UUID?, presetID: UUID?, presetRegex: [JSONValue] = [], macros: [String: String], depth: Int?, appearance: ChatAppearance, accent: Color, allowsNativeHTML: Bool, renderMarkdown: Bool, renderCodeBlocks: Bool, transform: () -> String, transformReasoning: () -> String?) -> MessagePresentation {
        let key = "\(conversationID?.uuidString ?? "unbound"):\(message.id.uuidString)" as NSString
        if let cached = entries.object(forKey: key), cached.raw == message.content, cached.rawReasoning == message.reasoning,
           cached.characterID == characterID, cached.presetID == presetID, cached.role == message.role,
           cached.presetRegex == presetRegex, cached.macros == macros,
           cached.depth == depth, cached.appearance == appearance, cached.accent == accent,
           cached.generationState == message.generationState, cached.variantID == message.activeVariantID,
           cached.allowsNativeHTML == allowsNativeHTML, cached.renderMarkdown == renderMarkdown,
           cached.renderCodeBlocks == renderCodeBlocks { return cached.value }
        let text = transform()
        let value = MessagePresentation(text: text, reasoning: transformReasoning(),
                                        transformed: message.role != .system && text != message.content,
                                        appearance: appearance, accent: accent, allowsNativeHTML: allowsNativeHTML,
                                        renderMarkdown: renderMarkdown, renderCodeBlocks: renderCodeBlocks)
        entries.setObject(Entry(message: message, characterID: characterID, presetID: presetID, presetRegex: presetRegex, macros: macros, depth: depth, appearance: appearance, accent: accent, allowsNativeHTML: allowsNativeHTML, renderMarkdown: renderMarkdown, renderCodeBlocks: renderCodeBlocks, value: value),
                          forKey: key, cost: (text.utf8.count + message.content.utf8.count) * 2)
        return value
    }
}

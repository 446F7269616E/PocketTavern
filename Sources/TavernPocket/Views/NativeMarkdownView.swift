import SwiftUI
import UIKit

/// All vertical sizing belongs to the transcript. Only wide tables scroll on
/// their own horizontal axis; prose and code wrap to the available bubble width.
struct NativeMarkdownView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.chatTranscriptLayoutContext) private var layoutContext
    let content: NativeMarkdownContent
    let fontSize: CGFloat
    var runtimeContext: HelperRuntimeContext? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(content.blocks) { block in
                HStack(alignment: .top, spacing: 8) {
                    if block.quoteDepth > 0 {
                        HStack(spacing: 4) {
                            ForEach(0..<block.quoteDepth, id: \.self) { _ in
                                Rectangle().fill(.tint.opacity(0.55)).frame(width: 3)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    if let marker = block.marker {
                        Text(verbatim: marker).foregroundStyle(.secondary)
                            .opacity(block.isListContinuation ? 0 : 1)
                            .accessibilityHidden(block.isListContinuation)
                    }
                    blockContent(block)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, CGFloat(max(0, block.listDepth - 1)) * fontSize)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder private func blockContent(_ block: NativeMarkdownContent.Block) -> some View {
        if let table = block.table {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    ForEach(table.rows) { row in
                        GridRow {
                            ForEach(table.columns.indices, id: \.self) { column in
                                Text(row.cells[column] ?? AttributedString())
                                    .scrollDisabled(true)
                                    .fontWeight(row.isHeader ? .semibold : .regular)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .gridColumnAlignment(alignment(table.columns[column].alignment))
                            }
                        }
                        if row.isHeader { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(10)
            }
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .fixedSize(horizontal: false, vertical: true)
        } else {
            switch block.kind {
            case .paragraph:
                inlineContent(block)
            case let .heading(level):
                inlineContent(block)
                    .font(.system(size: fontSize * (1 + CGFloat(max(0, 4 - level)) * 0.15), weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            case let .code(language):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(verbatim: language ?? String(localized: "代码"))
                            .font(.caption).foregroundStyle(.secondary)
                            .scrollDisabled(true)
                        Spacer(minLength: 8)
                        Button {
                            UIPasteboard.general.string = String(block.text.characters)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).accessibilityLabel(String(localized: "复制代码"))
                    }
                    HighlightedCodeText(source: String(block.text.characters), language: language)
                        .scrollDisabled(true)
                        .font(.system(size: fontSize, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            case .separator:
                Divider()
            }
        }
    }

    @ViewBuilder private func inlineContent(_ block: NativeMarkdownContent.Block) -> some View {
        if block.inlineParts.isEmpty {
            Text(block.text)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(block.inlineParts) { part in
                    if let url = part.imageURL {
                        if store.runtimeConfiguration.mayLoadExternalResources,
                           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                            if let runtimeContext, let image = layoutContext?.markdownImage(context: runtimeContext, url: url) {
                                image.resizable().scaledToFit()
                                    .accessibilityLabel(String(part.text.characters))
                            } else {
                                AsyncImage(url: url) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFit()
                                            .accessibilityLabel(String(part.text.characters))
                                            .onAppear {
                                                if let runtimeContext {
                                                    layoutContext?.retainMarkdownImage(image, context: runtimeContext, url: url)
                                                }
                                            }
                                    } else {
                                        imageLabel(part.text)
                                    }
                                }
                            }
                        } else {
                            HStack {
                                imageLabel(part.text)
                                if store.runtimeConfiguration.mayLoadExternalResources,
                                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                                    Button(String(localized: "加载图片")) { HelperExternalResourceConsent.shared.requestEnabling(store: store, url: url) }
                                        .font(.caption).buttonStyle(.borderless)
                                }
                            }
                        }
                    } else {
                        Text(part.text)
                            .scrollDisabled(true)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func imageLabel(_ text: AttributedString) -> some View {
        Label(String(text.characters).isEmpty ? String(localized: "图片") : String(text.characters), systemImage: "photo")
            .foregroundStyle(.secondary)
            .scrollDisabled(true)
    }

    private func alignment(_ value: PresentationIntent.TableColumn.Alignment) -> HorizontalAlignment {
        switch value { case .left: .leading; case .center: .center; case .right: .trailing; @unknown default: .leading }
    }
}

private struct HighlightedCodeText: View {
    let source: String
    let language: String?
    @State private var result: HighlightResult?

    private struct HighlightRequest: Hashable {
        let source: String
        let language: String?
    }

    private struct HighlightResult {
        let request: HighlightRequest
        let text: AttributedString
    }

    // A completed code block keeps its styled value across cell/layout updates.
    // Rebuilding every syntax span in body repeats work while scrolling nearby
    // streaming content, even though this block's source has not changed.
    private static func styledText(_ spans: [CodeSyntaxSpan]) -> AttributedString {
        var text = AttributedString()
        for span in spans {
            var fragment = AttributedString(span.text)
            if let scope = span.scope { fragment.foregroundColor = color(for: scope) }
            text.append(fragment)
        }
        return text
    }

    private static func color(for scope: String) -> Color? {
        switch scope.split(separator: " ").first {
        case "hljs-comment", "hljs-quote": .secondary
        case "hljs-string", "hljs-regexp", "hljs-addition": adaptiveColor(0x246B35, 0x8ACC93)
        case "hljs-number", "hljs-literal", "hljs-symbol": adaptiveColor(0x195CAA, 0x8BBDF0)
        case "hljs-keyword", "hljs-built_in", "hljs-selector-tag", "hljs-section": adaptiveColor(0x7940A0, 0xDCA2ED)
        case "hljs-title", "hljs-attr", "hljs-name", "hljs-type", "hljs-meta": adaptiveColor(0x895308, 0xEAC176)
        default: nil
        }
    }

    private static func adaptiveColor(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        })
    }

    var body: some View {
        let request = HighlightRequest(source: source, language: language)
        let text = result.flatMap { $0.request == request ? $0.text : nil } ?? AttributedString(source)
        Text(text)
            .task(id: request) {
                guard result?.request != request else { return }
                let spans = await CodeSyntaxHighlighter.shared.highlight(request.source, language: request.language)
                guard !Task.isCancelled else { return }
                result = HighlightResult(request: request, text: Self.styledText(spans))
            }
    }
}

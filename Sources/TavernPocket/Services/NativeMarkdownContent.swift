import SwiftUI

/// Foundation owns Markdown parsing. This projection preserves block semantics
/// that a single SwiftUI Text cannot lay out, without another regex grammar.
struct NativeMarkdownContent {
    struct Block: Identifiable {
        let id: Int
        var text: AttributedString
        var kind: Kind = .paragraph
        var quoteDepth = 0
        var listDepth = 0
        var marker: String?
        var isListContinuation = false
        var table: Table?
        var inlineParts: [InlinePart] = []
    }

    enum Kind { case paragraph, heading(Int), code(String?), separator }
    struct InlinePart: Identifiable {
        let id: Int
        let text: AttributedString
        let imageURL: URL?
    }
    struct Table {
        let columns: [PresentationIntent.TableColumn]
        var rows: [Row] = []
        struct Row: Identifiable {
            let id: Int
            let isHeader: Bool
            var cells: [Int: AttributedString] = [:]
        }
    }

    let blocks: [Block]

    @MainActor init(source: String, fallback: AttributedString, appearance: ChatAppearance, accent: Color) {
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)),
              parsed.runs.contains(where: { run in
                  run.imageURL != nil || run.presentationIntent?.components.contains { component in
                      if case .paragraph = component.kind { return false }
                      return true
                  } == true
              }) else {
            blocks = [Block(id: 0, text: fallback)]
            return
        }

        let styled = ChatTextStyler.style(parsed, appearance: appearance, accent: accent)
        var result: [Block] = []
        var emittedItems: Set<Int> = []
        func makeBlock(id: Int, text: AttributedString, components: [PresentationIntent.IntentType]) -> Block {
            var block = Block(id: id, text: text)
            for component in components {
                switch component.kind {
                case let .header(level): block.kind = .heading(level)
                case let .codeBlock(languageHint): block.kind = .code(languageHint)
                case .thematicBreak: block.kind = .separator
                case .blockQuote: block.quoteDepth += 1
                case .orderedList, .unorderedList: block.listDepth += 1
                default: break
                }
            }
            if let itemIndex = components.firstIndex(where: {
                if case .listItem = $0.kind { return true }; return false
            }), case let .listItem(ordinal) = components[itemIndex].kind {
                let item = components[itemIndex]
                let list = components.dropFirst(itemIndex + 1).first { $0.kind == .orderedList || $0.kind == .unorderedList }
                block.marker = list?.kind == .orderedList ? "\(ordinal)." : "•"
                block.isListContinuation = !emittedItems.insert(item.identity).inserted
            }
            return block
        }
        // Adjacent inline runs share a block identity, even when emphasis or
        // links split their attributes. Table cells have their own identities.
        for (intent, range) in styled.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            var text = AttributedString(styled[range])
            text.presentationIntent = nil
            if let tableComponent = components.first(where: {
                if case .table = $0.kind { return true }; return false
            }), case let .table(columns) = tableComponent.kind {
                if result.last?.id != tableComponent.identity {
                    var block = makeBlock(id: tableComponent.identity, text: AttributedString(), components: components)
                    block.table = Table(columns: columns)
                    result.append(block)
                }
                guard let index = result.indices.last,
                      let rowComponent = components.first(where: {
                          switch $0.kind { case .tableHeaderRow, .tableRow: return true; default: return false }
                      }), let cellComponent = components.first(where: {
                          if case .tableCell = $0.kind { return true }; return false
                      }), case let .tableCell(column) = cellComponent.kind else { continue }
                if result[index].table?.rows.last?.id != rowComponent.identity {
                    let isHeader: Bool
                    if case .tableHeaderRow = rowComponent.kind { isHeader = true } else { isHeader = false }
                    result[index].table?.rows.append(Table.Row(id: rowComponent.identity, isHeader: isHeader))
                }
                if let rowIndex = result[index].table?.rows.indices.last {
                    result[index].table?.rows[rowIndex].cells[column, default: AttributedString()] += text
                }
                continue
            }

            let identity = components.first?.identity ?? -(result.count + 1)
            if result.last?.id == identity {
                result[result.count - 1].text += text
                continue
            }
            result.append(makeBlock(id: identity, text: text, components: components))
        }
        for index in result.indices where result[index].table == nil {
            let blockText = result[index].text
            if blockText.runs.contains(where: { $0.imageURL != nil }) {
                var parts: [InlinePart] = []
                for (imageURL, range) in blockText.runs[\.imageURL] {
                    let fragment = AttributedString(blockText[range])
                    parts.append(InlinePart(id: parts.count, text: fragment, imageURL: imageURL))
                }
                result[index].inlineParts = parts
            }
        }
        blocks = result.isEmpty ? [Block(id: 0, text: fallback)] : result
    }
}

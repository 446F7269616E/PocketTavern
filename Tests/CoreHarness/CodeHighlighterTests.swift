import Foundation
import XCTest
#if canImport(TavernPocketCore)
@testable import TavernPocketCore
#else
@testable import TavernPocket
#endif

final class CodeHighlighterTests: XCTestCase {
    @MainActor func testSyntaxPreservesExactCodeAndNeverExecutesIt() async throws {
        #if SWIFT_PACKAGE
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/TavernPocket/Resources/highlight-11.11.1.min.js")
        let source = try String(contentsOf: resources, encoding: .utf8)
        let parser = CodeSyntaxHighlighter(librarySource: source)
        #else
        let parser = CodeSyntaxHighlighter()
        #endif
        let samples: [(String?, String)] = [
            ("swift title=Example", "let message = \"中文👩🏽‍💻\"\r\n// Comment\r\n"),
            ("javascript", "throw new Error('never run');\nconst html = '<script>bad()</script>';"),
            ("html", "<button onclick='bad()'>Text</button>"),
            (nil, "def hello(name):\n    return f'Hello, {name}'\n"),
        ]
        for (language, code) in samples {
            let spans = await parser.highlight(code, language: language)
            XCTAssertEqual(spans.map(\.text).joined(), code)
            XCTAssertTrue(spans.contains { $0.scope != nil }, language ?? "Automatic detection")
            let cached = await parser.highlight(code, language: language)
            XCTAssertEqual(cached, spans)
        }
    }
    @MainActor func testUnknownLanguageAndOversizeCodeRemainLiteral() async {
        let parser = CodeSyntaxHighlighter(librarySource: "")
        for code in ["<script>example()</script>", String(repeating: "x", count: 100_000)] {
            let spans = await parser.highlight(code, language: "unknown-fixture")
            XCTAssertEqual(spans.map(\.text).joined(), code)
            XCTAssertTrue(spans.allSatisfy { $0.scope == nil })
        }
    }
}

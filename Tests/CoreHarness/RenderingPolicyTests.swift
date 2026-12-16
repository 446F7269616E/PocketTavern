import XCTest
#if canImport(TavernPocketCore)
@testable import TavernPocketCore
#else
@testable import TavernPocket
#endif

final class RenderingPolicyTests: XCTestCase {
    func testLegacyDepthAndMessageGrantsDoNotOverrideUnifiedPolicy() throws {
        let raw = Data(#"{"enabled":true,"runScripts":true,"runMessageScripts":false,"renderDepth":12,"allowExternalResources":false}"#.utf8)
        let settings = try JSONDecoder().decode(TavernHelperConfiguration.self, from: raw)
        XCTAssertTrue(settings.runScripts)
        XCTAssertTrue(settings.renderingPolicy(isModelMessage: true).scriptsEnabled)
        XCTAssertFalse(settings.allowExternalResources)
        XCTAssertEqual(settings.transcriptMessageLimit, 50)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(TavernHelperConfiguration.self, from: data), settings)
        let encoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNil(encoded?["renderDepth"])
        XCTAssertNil(encoded?["runMessageScripts"])
    }

    func testModelMessagesUseFullPolicyWithoutAnExtraGrant() {
        let settings = TavernHelperConfiguration()
        let generated = settings.renderingPolicy(isModelMessage: true)
        XCTAssertTrue(generated.renderCodeBlocks)
        XCTAssertTrue(generated.scriptsEnabled)
        let ordinary = settings.renderingPolicy(isModelMessage: false)
        XCTAssertTrue(ordinary.renderCodeBlocks)
        XCTAssertFalse(ordinary.scriptsEnabled)
    }

    func testModelPolicyRespectsGlobalRuntimeSwitches() {
        var settings = TavernHelperConfiguration()
        settings.runScripts = false
        XCTAssertFalse(settings.renderingPolicy(isModelMessage: true).scriptsEnabled)
        settings.runScripts = true
        settings.renderHTML = false
        XCTAssertFalse(settings.renderingPolicy(isModelMessage: true).scriptsEnabled)
        settings.renderHTML = true
        settings.enabled = false
        XCTAssertFalse(settings.renderingPolicy(isModelMessage: true).scriptsEnabled)
    }

    func testAllCodeFencesAndIndentedHTMLAreInertByDefault() {
        for source in ["```html\n<button onclick='alert(1)'>Hi</button>\n```", "```\n<script>danger()</script>\n```", "    <div>code</div>", "> ```html\n> <div>code</div>\n> ```", "`<b>code</b>`", "```html\n<div>unfinished"] {
            XCTAssertFalse(MessageHTMLContent.containsHTML(source), source)
            XCTAssertEqual(MessageHTMLContent(source).format, .markdown)
        }
    }
    func testHTMLCodeRenderingPreservesExplicitJavaScriptSamples() {
        let source = "```html\n<div>Card</div>\n```"
        XCTAssertTrue(MessageHTMLContent.containsHTML(source, renderCodeBlocks: true))
        XCTAssertEqual(MessageHTMLContent(source, renderCodeBlocks: true).source, "<div>Card</div>")
        XCTAssertFalse(MessageHTMLContent.containsHTML("```javascript\nconst t = '<div>code</div>';\n```", renderCodeBlocks: true))
    }
    func testRawDocumentFragmentAndMixedMarkdownRemainHTML() {
        for source in ["<!doctype html><html><head><style>p{color:red}</style></head><body>Card</body></html>", "<details><summary>Title</summary>Card</details>", "# Heading\n\n<div>Card</div>\n\n**Markdown**"] {
            XCTAssertTrue(MessageHTMLContent.containsHTML(source), source)
        }
        XCTAssertEqual(MessageHTMLContent("Text\n<div>Card</div>\n**end**").format, .markdown)
    }
    func testSupportPrecedesAuthorScriptsWithoutRewritingTheirStrings() {
        let source = "<!doctype html><html><head><script>const sample='<head>';</script></head><body>Card</body></html>"
        let document = MessageHTMLContent(source).document(supportHead: "<meta name='fixture'>")
        XCTAssertTrue(document.contains("<head><meta name='fixture'><script>"))
        XCTAssertTrue(document.contains("const sample='<head>';"))
    }
    func testEscapedAndInlineTagsNeverEnableHTML() {
        XCTAssertFalse(MessageHTMLContent.containsHTML("\\<div> escaped"))
        XCTAssertFalse(MessageHTMLContent.containsHTML("Example ``<script>x()</script>`` only"))
    }

    func testMarkdownContainersAndOuterFencesKeepHTMLSamplesLiteral() {
        for source in [
            "- Steps\n  1. Example\n\n     ```html\n     <div>Code</div>\n     ```",
            "> > ~~~\n> > <div>Code</div>\n> > ~~~",
            "````md\n# Example\n```html\n<div>Code</div>\n```\n````",
            "````\n```\n<div>Still code</div>\n```\n````",
            "```\nconst sample = '<div>Code</div>';\n```",
            "```html\n<div>Unfinished</div>",
        ] {
            let result = MessageHTMLContent(source, renderCodeBlocks: true)
            XCTAssertFalse(result.containsHTML, source)
            XCTAssertEqual(result.format, .markdown)
            XCTAssertEqual(result.source, source)
        }
    }

    func testMarkdownCanPreviewTopLevelHTMLWithoutPromotingSamples() {
        let fence = "```html\n<div>Card</div>\n```"
        let mixed = "# Heading\n\n" + fence
        let preview = MessageHTMLContent(mixed, renderCodeBlocks: true)
        XCTAssertTrue(preview.containsHTML)
        XCTAssertEqual(preview.format, .markdown)
        XCTAssertEqual(preview.source, mixed)
        XCTAssertTrue(MessageHTMLContent(mixed, renderCodeBlocks: true, renderMarkdown: false).containsHTML)
        XCTAssertFalse(MessageHTMLContent(mixed, renderCodeBlocks: false).containsHTML)
        let preface = "Here is the preview:\n\n"
        XCTAssertTrue(MessageHTMLContent(preface + "```\n<!doctype html><html><body>Card</body></html>\n```",
                                         renderCodeBlocks: true).containsHTML)
        for sample in ["```\n<div>Sample</div>\n```", "```text\n<div>Sample</div>\n```",
                       "    <div>Sample</div>", "```html\n<div>Incomplete</div>"] {
            XCTAssertFalse(MessageHTMLContent(preface + sample, renderCodeBlocks: true).containsHTML)
        }
        for source in [fence, "~~~\n<div>Card</div>\n~~~", "    <div>Card</div>",
                       "<!-- before -->\n\n" + fence + "\n\n<!-- after -->"] {
            let result = MessageHTMLContent(source, renderCodeBlocks: true)
            XCTAssertTrue(result.containsHTML)
            XCTAssertEqual(result.format, .fragment)
            XCTAssertEqual(result.source, "<div>Card</div>")
        }
        let rawHTMLAfterSample = "    <html>inert</html>\n\n<details>Raw HTML</details>"
        XCTAssertEqual(MessageHTMLContent(rawHTMLAfterSample, renderCodeBlocks: true).format, .markdown)
    }
}

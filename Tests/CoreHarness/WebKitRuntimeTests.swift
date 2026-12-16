#if os(macOS)
import AppKit
import WebKit
import XCTest
@testable import TavernPocketCore

/// Executes the bundled runtime in the system WebKit. This verifies DOM/CSS/JS
/// contracts; it is deliberately not presented as iOS scroll/keyboard acceptance.
final class WebKitRuntimeTests: XCTestCase {
    @MainActor func testHTMLScriptsRequireGrantButStaticCSSStillWorks() async throws {
        for granted in [false, true] {
            let fixture = try WebKitFixture(source: "<main id='card' style='height:80px;color:rgb(120,20,30)'>Card<button id='button' onclick='this.textContent=\"clicked\"'>Click</button></main><script>window.authorRuns=(window.authorRuns||0)+1</script>", runScripts: granted)
            defer { fixture.close() }
            try await fixture.load()
            try await fixture.waitUntil("!!window.__tpStart")
            let result = try await fixture.value("({runs:window.authorRuns||0,color:getComputedStyle(document.getElementById('card')).color})") as! [String: Any]
            XCTAssertEqual(result["runs"] as? Int, granted ? 1 : 0)
            XCTAssertEqual(result["color"] as? String, "rgb(120, 20, 30)")
            _ = try await fixture.value("document.getElementById('button').click()")
            let button = try await fixture.value("document.getElementById('button').textContent") as? String
            XCTAssertEqual(button, granted ? "clicked" : "Click")
        }
    }

    @MainActor func testMixedMarkdownTableAndCodeFencesUseOneRenderPolicy() async throws {
        let source = "# Heading\n\n| A | B |\n|---|---|\n| One | Two |\n\n> ```html\n> <button>Code</button>\n> ```\n\n```\ndef hello(name):\n    return f'Hello, {name}'\n```\n\n<div id='raw'>Raw HTML</div>"
        let fixture = try WebKitFixture(source: source, runScripts: false)
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!document.querySelector('iframe')?.contentDocument?.querySelector('pre code.hljs:not([class*=language-]) span')")
        let result = try await fixture.value("(() => {const d=document.querySelector('iframe').contentDocument;return {tables:d.querySelectorAll('table').length,code:d.querySelector('blockquote pre code')?.textContent,buttons:d.querySelectorAll('button').length,heading:d.querySelector('h1')?.textContent,raw:d.querySelector('#raw')?.textContent}})()") as! [String: Any]
        XCTAssertEqual(result["tables"] as? Int, 1)
        XCTAssertTrue((result["code"] as? String)?.contains("<button>Code</button>") == true)
        XCTAssertEqual(result["buttons"] as? Int, 0)
        XCTAssertEqual(result["heading"] as? String, "Heading")
        XCTAssertEqual(result["raw"] as? String, "Raw HTML")
    }

    @MainActor func testDisablingMarkdownPreservesNestedHTMLCodeAsSource() async throws {
        let source = """
        >     <b id="indented">Indented sample</b>

        > ```html
        > <b id="fenced">Fenced sample</b>
        > ````

        - **Markdown markers** <i id="nested-raw">Nested HTML</i>

        > <div id="quoted-raw">
        > Quoted HTML
        > </div>

        - List preface
          <div id="listed-raw">
          Listed HTML
          </div>

        <div id="raw">Raw HTML</div>
        """
        let fixture = try WebKitFixture(source: source, runScripts: false, renderMarkdown: false)
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!document.querySelector('iframe')?.contentDocument?.querySelector('#raw')")
        let result = try await fixture.value("""
        (() => {
          const d = document.querySelector('iframe').contentDocument;
          const text = selector => d.querySelector(selector)?.textContent.trim();
          return {text:d.body.textContent,samples:d.querySelectorAll('#indented,#fenced').length,
            nested:text('#nested-raw'),quoted:text('#quoted-raw'),listed:text('#listed-raw')};
        })()
        """) as! [String: Any]
        XCTAssertEqual(result["samples"] as? Int, 0)
        XCTAssertEqual(result["nested"] as? String, "Nested HTML")
        XCTAssertEqual(result["quoted"] as? String, "Quoted HTML")
        XCTAssertEqual(result["listed"] as? String, "Listed HTML")
        let text = result["text"] as? String ?? ""
        XCTAssertTrue(text.contains("<b id=\"indented\">Indented sample</b>"))
        XCTAssertTrue(text.contains("<b id=\"fenced\">Fenced sample</b>"))
        XCTAssertTrue(text.contains("**Markdown markers**"))
    }

    @MainActor func testMarkdownKeepsProseAroundAnExplicitHTMLPreview() async throws {
        let source = """
        # Preview

        [Read more][guide]

        ```html
        <!doctype html><html><head><style>#card{color:rgb(12,34,56)}</style></head>
        <body><main id="card">Rendered content</main></body></html>
        ```

        > ```html
        > <main id="example">Code sample</main>
        > ```

        [guide]: https://example.invalid/help
        """
        let fixture = try WebKitFixture(source: source, runScripts: false)
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!document.querySelector('iframe')?.contentDocument?.querySelector('iframe')?.contentDocument?.getElementById('card')")
        let result = try await fixture.value("""
        (() => {
          const mixed = document.querySelector('iframe').contentDocument;
          const preview = mixed.querySelector('iframe');
          const card = preview.contentDocument.getElementById('card');
          return {
            heading: mixed.querySelector('h1').textContent,
            link: mixed.querySelector('a').getAttribute('href'),
            sample: mixed.querySelector('blockquote code').textContent,
            card: card.textContent, color: preview.contentWindow.getComputedStyle(card).color
          };
        })()
        """) as! [String: Any]
        XCTAssertEqual(result["heading"] as? String, "Preview")
        XCTAssertEqual(result["link"] as? String, "https://example.invalid/help")
        XCTAssertTrue((result["sample"] as? String)?.contains("<main id=\"example\">Code sample</main>") == true)
        XCTAssertEqual(result["card"] as? String, "Rendered content")
        XCTAssertEqual(result["color"] as? String, "rgb(12, 34, 56)")
    }

    @MainActor func testMessageUpdateAndThemePreserveDOMAndFloatingWindow() async throws {
        let source = "<main><button id='count' onclick='this.textContent=String(++window.count)'>0</button></main><script>window.count=0;const dialog=document.createElement('div');dialog.id='floating';dialog.style='position:fixed;top:20px;left:12px;z-index:100';dialog.textContent='Floating';document.body.append(dialog);window.starts=(window.starts||0)+1;</script>"
        let fixture = try WebKitFixture(source: source, runScripts: true)
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!document.getElementById('floating') && !!window.__tpUpdate")
        _ = try await fixture.value("window.savedButton=document.getElementById('count');savedButton.click();const next={...window.__tpSharedState,theme:{main_text_color:'rgb(10,20,30)'},isGenerating:true};window.__tpUpdate(next)")
        let result = try await fixture.value("({same:savedButton===document.getElementById('count'),count:window.count,starts:window.starts,floating:!!document.getElementById('floating')})") as! [String: Any]
        XCTAssertEqual(result["same"] as? Bool, true)
        XCTAssertEqual(result["count"] as? Int, 1)
        XCTAssertEqual(result["starts"] as? Int, 1)
        XCTAssertEqual(result["floating"] as? Bool, true)
        XCTAssertEqual(fixture.navigationCount, 1)
    }

    @MainActor func testRemovedOverlayScriptIsDestroyedBeforeComposerAvailabilityGuard() async throws {
        let fixture = try WebKitFixture(source: "", runScripts: true, mode: "scriptOverlay")
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!window.__tpSetScripts")
        _ = try await fixture.value("window.__tpUpdateComposer({available:true,input:{x:0,y:400,width:300,height:40}});window.__tpSetScripts([{id:'old',name:'old',content:'document.body.textContent=\"old\"'}]);")
        try await fixture.waitUntil("!!document.querySelector('iframe[data-tp-script-id=old]')")
        _ = try await fixture.value("window.__tpUpdateComposer({available:false});window.__tpSetScripts([{id:'new',name:'new',content:'document.body.textContent=\"new\"'}]);")
        let count = try await fixture.value("document.querySelectorAll('iframe[data-tp-script-id]').length") as? Int
        XCTAssertEqual(count, 0)
    }

    @MainActor func testDynamicHeightExpandsAndShrinksWithoutReload() async throws {
        let source = "<details id='details'><summary>Title</summary><div style='height:400px'>Expanded</div></details>"
        let fixture = try WebKitFixture(source: source, runScripts: true)
        defer { fixture.close() }
        try await fixture.load()
        try await fixture.waitUntil("!!window.__tpRefreshMessageHeight")
        let before = try await fixture.value("document.body.getBoundingClientRect().height") as! Double
        _ = try await fixture.value("document.getElementById('details').open=true;window.__tpRefreshMessageHeight();true")
        try await fixture.waitUntil("document.body.getBoundingClientRect().height>350")
        let after = try await fixture.value("document.body.getBoundingClientRect().height") as! Double
        XCTAssertGreaterThan(after, before + 300)
        _ = try await fixture.value("document.getElementById('details').open=false;window.__tpRefreshMessageHeight();true")
        try await fixture.waitUntil("document.body.getBoundingClientRect().height<100")
        XCTAssertEqual(fixture.navigationCount, 1)
    }
    @MainActor func testFinalStreamSourceMatchesOneShotMarkdownDOM() async throws {
        let source = "# Heading\n\n- **中文**\n- Emoji 👩🏽‍💻\n\n```swift\nlet message = \"<script>example()</script>\"\n```\n\n<div>HTML</div>"
        var buffer = GenerationTextBuffer()
        for scalar in source.unicodeScalars { buffer.append(String(scalar)) }
        var rendered: [String] = []
        for text in [source, buffer.fullText] {
            let fixture = try WebKitFixture(source: text, runScripts: false)
            defer { fixture.close() }
            try await fixture.load()
            try await fixture.waitUntil("!!document.querySelector('iframe')?.contentDocument?.querySelector('pre code')")
            let html = try await fixture.value("document.querySelector('iframe').contentDocument.body.innerHTML") as! String
            rendered.append(html)
            let highlighted = try await fixture.value("document.querySelector('iframe').contentDocument.querySelectorAll('pre code .hljs-keyword').length") as? Int
            XCTAssertGreaterThan(highlighted ?? 0, 0)
        }
        XCTAssertEqual(rendered[0], rendered[1])
    }

    @MainActor func testOfflineRenderingWindowMatrix() async throws {
        var csv = "kind,total,visible,mode,load_ms,dom_nodes,navigations\n"
        for kind in ["text", "markdown", "rich"] {
            for count in [20, 100, 500, 1000] {
                for mode in ["all", "window50"] {
                    let visible = mode == "all" ? count : min(count, 50)
                    let source = (0..<visible).map { index in
                        switch kind {
                        case "text": return "Message \(index): 中文 text 👩🏽‍💻 and a readable paragraph.\n\n"
                        case "markdown": return "## Message \(index)\n\n- **One**\n- Two\n\n> Quote\n\n```swift\nlet count = 42\n```\n\n"
                        default: return "<article data-fixture-message><details><summary>Card \(index)</summary><div style='height:80px'>Panel</div></details><button onclick='this.textContent=String(Number(this.textContent)+1)'>0</button><style>article{padding:8px}button{border-radius:8px}</style></article>"
                        }
                    }.joined()
                    let fixture = try WebKitFixture(source: source, runScripts: kind == "rich")
                    let started = ContinuousClock.now
                    do {
                        try await fixture.load()
                        try await fixture.waitUntil("!!window.__tpStart && (window.__tpDocumentMode==='native' || !!document.querySelector('iframe')?.contentDocument?.body?.textContent?.trim())")
                        let elapsed = started.duration(to: .now)
                        let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
                        let nodes = try await fixture.value("(() => {const count=d=>d.querySelectorAll('*').length+[...d.querySelectorAll('iframe')].reduce((n,f)=>n+(f.contentDocument?count(f.contentDocument):0),0);return count(document)})()") as! Int
                        csv += "\(kind),\(count),\(visible),\(mode),\(String(format: "%.3f", milliseconds)),\(nodes),\(fixture.navigationCount)\n"
                        XCTAssertEqual(fixture.navigationCount, 1)
                        if kind == "rich" {
                            let cards = try await fixture.value("document.querySelectorAll('[data-fixture-message]').length") as! Int
                            XCTAssertEqual(cards, visible)
                        }
                    } catch {
                        fixture.close()
                        throw error
                    }
                    fixture.close()
                }
            }
        }
        try csv.write(toFile: "/private/tmp/TavernPocketChatRefactor-webkit-matrix.csv", atomically: true, encoding: .utf8)
    }

}

@MainActor private final class WebKitFixture: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    let webView: WKWebView
    private let html: String
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private(set) var navigationCount = 0
    private(set) var logs: [String] = []

    init(source: String, runScripts: Bool, mode: String = "message", renderMarkdown: Bool = true) throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: configuration)
        let content = MessageHTMLContent(source, renderCodeBlocks: true, renderMarkdown: renderMarkdown)
        let policy = MessageHTMLContent.securityPolicy(runScripts: runScripts, allowExternalResources: false)
        html = content.document(supportHead: "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\"><style data-tp-default-style>html,body{margin:0;padding:0;background:transparent}#tp-content{display:flow-root}iframe{width:100%;border:0}pre{white-space:pre-wrap}table{border-collapse:collapse}</style>")
        super.init()
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "tavernHelper")
        webView.navigationDelegate = self
        let state = "{chatID:'fixture',messages:[{uuid:'message-0',variant_uuid:'variant-0',message:'fixture',role:'assistant'}],scopes:{global:{},chat:{}},scripts:[],theme:{},regexes:[],events:[],worldbookNames:[],globalWorldbookNames:[]}"
        let quotedSource = String(decoding: try JSONEncoder().encode(source), as: UTF8.self)
        let codePolicy: JSONValue = .object([
            "enabled": .bool(true), "markdownEnabled": .bool(renderMarkdown),
            "languages": .array(MessageHTMLContent.htmlCodeLanguages.map(JSONValue.string)),
            "tagPattern": .string(MessageHTMLContent.htmlTagPattern), "htmlPrefix": .string(MessageHTMLContent.htmlCodePrefix),
            "highlightLimit": .number(Double(CodeSyntaxHighlighter.highlightLimit)),
            "autoHighlightLimit": .number(Double(CodeSyntaxHighlighter.autoHighlightLimit)),
            "autoHighlightLanguages": .array(CodeSyntaxHighlighter.autoHighlightLanguages.map(JSONValue.string)),
        ])
        let policyJSON = String(decoding: try JSONEncoder().encode(codePolicy), as: UTF8.self)
        let initial = "window.__tpInitialState=\(state);window.__tpContext={messageUUID:'message-0'};window.__tpDocumentID='fixture';window.__tpMeasurementRevision=1;window.__tpSource=\(quotedSource);window.__tpMode='\(mode)';window.__tpDocumentMode='\(content.usesNativeParser ? "native" : "markdown")';window.__tpRunScripts=\(runScripts);window.__tpComposerEnabled=true;window.__tpComposerState={available:false,layoutViewportHeight:600};window.__tpOverlayEnabled=\(mode == "scriptOverlay");window.__tpManagedScripts=[];" + MessageHTMLContent.htmlCodePolicyBootstrap(policyJSON)
        configuration.userContentController.addUserScript(.init(source: initial, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/TavernPocket/Resources")
        for name in ["jquery-3.7.1.min.js", "lodash-4.17.21.min.js", "marked-15.0.12.umd.js", "highlight-11.11.1.min.js", "TavernRegexEngine.js", "TavernHelperBridge.js", "TavernScriptOverlay.js"] {
            let script = try String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8)
            configuration.userContentController.addUserScript(.init(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
    }
    func load() async throws {
        try await withCheckedThrowingContinuation { continuation in
            loadContinuation = continuation
            webView.loadHTMLString(html, baseURL: URL(string: "https://tavern-pocket.invalid/"))
        }
    }
    func value(_ script: String) async throws -> Any? { try await webView.evaluateJavaScript(script) }
    func waitUntil(_ condition: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if (try? await value("Boolean(\(condition))")) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "WebKitFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out: \(condition); logs=\(logs)"])
    }
    func close() {
        webView.evaluateJavaScript("window.dispatchEvent(new Event('pagehide'))", completionHandler: nil)
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "tavernHelper", contentWorld: .page)
        webView.navigationDelegate = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationCount += 1
        loadContinuation?.resume(); loadContinuation = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: error); loadContinuation = nil
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        if let body = message.body as? [String: Any], body["method"] as? String == "log" { logs.append(String(describing: body["args"])) }
        replyHandler(NSNull(), nil)
    }
}
#endif

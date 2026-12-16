import XCTest
import SwiftUI
import WebKit
import UIKit
@testable import TavernPocket

final class CompatibilityTests: XCTestCase {
    func testRemotePluginSourceDistinguishesRepositoriesAndTemporaryLinks() throws {
        let repository = try PluginRemoteSource("https://github.com/example/plugin.git/")
        XCTAssertNotNil(repository.repositoryURL)

        let release = try PluginRemoteSource("https://github.com/example/plugin/releases/download/v1/plugin.zip")
        XCTAssertNil(release.repositoryURL)
        XCTAssertNotNil(release.storedURL)

        let signedLink = try PluginRemoteSource("https://example.invalid/Folder/script.js?signature=example")
        XCTAssertNil(signedLink.repositoryURL)
        XCTAssertNil(signedLink.storedURL)
        XCTAssertEqual(signedLink.url.query, "signature=example")

        let direct = try PluginRemoteSource("https://example.invalid/Folder/script.js#section")
        XCTAssertTrue(direct.matches(storedAddress: "https://example.invalid/Folder/script.js"))
        XCTAssertFalse(direct.matches(storedAddress: "https://example.invalid/folder/script.js"))
        XCTAssertThrowsError(try PluginRemoteSource("http://example.invalid/script.js"))
        XCTAssertThrowsError(try PluginRemoteSource("https://example:password@example.invalid/script.js"))
    }

    func testModelConsentScopeMatchesOnlyTheConfiguredEndpoint() throws {
        var profile = APIProfile()
        profile.endpoint = "https://EXAMPLE.com/gateway/v1/chat/completions"
        let recipient = try ModelServiceRecipient(profile: profile)
        XCTAssertTrue(recipient.matches(URL(string: "https://example.com/gateway/v1/models?cursor=2")))
        XCTAssertFalse(recipient.matches(URL(string: "https://example.com/gateway/v11/models")))
        XCTAssertFalse(recipient.matches(URL(string: "https://example.org/gateway/v1/models")))
        XCTAssertFalse(recipient.matches(URL(string: "http://example.com/gateway/v1/models")))
        XCTAssertFalse(recipient.matches(URL(string: "https://example.com/gateway/v1/../models")))

        profile.endpoint = "https://example.com/gateway/v1"
        XCTAssertEqual(try ModelServiceRecipient(profile: profile), recipient)
        profile.id = UUID()
        XCTAssertNotEqual(try ModelServiceRecipient(profile: profile), recipient)
    }

    @MainActor func testBrowserPluginImportsScriptDataWithoutRepositoryIdentity() throws {
        let files = [
            "manifest.json": Data(#"{"display_name":"Example","js":"index.js"}"#.utf8),
            "index.js": Data("window.addEventListener('load', () => {});".utf8),
            "scripts.json": Data(#"{"tavern_helper":{"scripts":[{"type":"script","id":"data-script","name":"Example Script","content":"getChatMessages(0);","enabled":true}]}}"#.utf8)
        ]
        let adapter = PluginAdapter()
        for url in ["", "https://github.com/example/renamed-plugin"] {
            let plugin = try adapter.adapt(snapshot: .init(repositoryURL: url, revision: "test", versionReference: "test", files: files, notices: []))
            XCTAssertEqual(plugin.compatibility, .nativeData)
            XCTAssertEqual(plugin.scripts.map(\.id), ["data-script"])
            XCTAssertNil(plugin.moduleSource)
            XCTAssertTrue(plugin.canEnable)
            XCTAssertFalse(plugin.enabled)
        }
        let archiveOnly = files.filter { $0.key != "scripts.json" }
        let plugin = try adapter.adapt(snapshot: .init(repositoryURL: "", revision: "test", versionReference: "test", files: archiveOnly, notices: []))
        XCTAssertEqual(plugin.compatibility, .downloadOnly)
        XCTAssertNil(plugin.moduleSource)
        XCTAssertFalse(plugin.canEnable)
    }

    @MainActor func testOldBrowserArchiveKeepsItsStoredCompatibility() throws {
        let data = Data(#""tavernHelper""#.utf8)
        let compatibility = try JSONDecoder().decode(PluginCompatibility.self, from: data)
        XCTAssertEqual(compatibility, .legacyBrowserArchive)
        XCTAssertEqual(try JSONEncoder().encode(compatibility), data)
    }

    @MainActor func testMessageScrollBoundaryFindsWrappedTextAndReusesGatesAcrossCells() throws {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        let wrapper = UIScrollView(frame: root.bounds)
        wrapper.contentSize = CGSize(width: 700, height: 900)
        let text = UITextView(frame: wrapper.bounds)
        text.isEditable = false
        text.isSelectable = true
        wrapper.addSubview(text)
        root.addSubview(wrapper)
        let boundary = ChatTranscriptTextScrollBoundary()
        boundary.update(in: root, size: root.bounds.size)
        func gates(_ scroll: UIScrollView) -> [ChatTranscriptInnerScrollAxisGate] {
            scroll.gestureRecognizers?.compactMap { $0 as? ChatTranscriptInnerScrollAxisGate } ?? []
        }
        let wrapperGate = try XCTUnwrap(gates(wrapper).first)
        let textGate = try XCTUnwrap(gates(text).first)
        let contentSize = wrapper.contentSize
        boundary.invalidate()
        boundary.update(in: root, size: root.bounds.size)
        XCTAssertEqual(gates(wrapper).count, 1)
        XCTAssertEqual(gates(text).count, 1)
        XCTAssertTrue(gates(wrapper).first === wrapperGate)
        XCTAssertTrue(gates(text).first === textGate)
        XCTAssertTrue(text.isSelectable)
        XCTAssertEqual(wrapper.contentSize, contentSize)

        let nextRoot = UIView(frame: root.bounds)
        nextRoot.addSubview(wrapper)
        let nextBoundary = ChatTranscriptTextScrollBoundary()
        nextBoundary.update(in: nextRoot, size: nextRoot.bounds.size)
        boundary.reset() // A delayed old cell cleanup must not revoke the new owner.
        XCTAssertTrue(wrapperGate.isEnabled)
        XCTAssertTrue(wrapperGate.isBound(to: nextRoot))
        XCTAssertTrue(gates(wrapper).first === wrapperGate)
        nextBoundary.reset()
        XCTAssertFalse(wrapperGate.isEnabled)
        XCTAssertFalse(textGate.isEnabled)
        boundary.update(in: nextRoot, size: nextRoot.bounds.size)
        XCTAssertEqual(gates(wrapper).count, 1)
        XCTAssertTrue(gates(wrapper).first === wrapperGate)
        boundary.reset()
    }

    @MainActor func testNativeTextScrollBoundaryExcludesWebKitAndEditableText() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        let webView = WKWebView(frame: root.bounds)
        let editor = UITextView(frame: root.bounds)
        editor.isEditable = true
        root.addSubview(webView)
        root.addSubview(editor)
        let boundary = ChatTranscriptTextScrollBoundary()
        boundary.update(in: root, size: root.bounds.size)
        XCTAssertEqual(webView.scrollView.gestureRecognizers?.filter { $0 is ChatTranscriptInnerScrollAxisGate }.count, 0)
        XCTAssertFalse(editor.gestureRecognizers?.contains { $0 is ChatTranscriptInnerScrollAxisGate } ?? false)
        XCTAssertTrue(editor.isScrollEnabled)
        boundary.reset()
    }

    func testMessageOffsetLockPreservesHorizontalMotionAndEndsAfterUserMomentum() {
        var policy = ChatTranscriptInnerScrollOffsetPolicy()
        policy.beginContact(at: CGPoint(x: 0, y: 42))
        XCTAssertEqual(policy.adjustedOffset(CGPoint(x: 70, y: 90), previous: CGPoint(x: 0, y: 42),
            isUserInteracting: true), CGPoint(x: 70, y: 42))
        // The horizontal axis gate can already have failed; local contact and
        // subsequent native deceleration must still retain the vertical anchor.
        XCTAssertEqual(policy.adjustedOffset(CGPoint(x: 140, y: 110), previous: CGPoint(x: 70, y: 42),
            isUserInteracting: true), CGPoint(x: 140, y: 42))
        XCTAssertEqual(policy.adjustedOffset(CGPoint(x: 180, y: 300), previous: CGPoint(x: 140, y: 42),
            isUserInteracting: false), CGPoint(x: 180, y: 300))
        policy.beginContact(at: CGPoint(x: 180, y: -12))
        XCTAssertEqual(policy.adjustedOffset(CGPoint(x: 220, y: 80), previous: CGPoint(x: 180, y: -12),
            isUserInteracting: true), CGPoint(x: 220, y: -12))
        policy.reset()
        XCTAssertEqual(policy.adjustedOffset(CGPoint(x: 250, y: 500), previous: .zero,
            isUserInteracting: false), CGPoint(x: 250, y: 500))
    }

    func testWindowContentClassificationRecognizesFrontendsWithoutNativeButtons() {
        let fixtures: [(String, String, String, ScriptWindowContentKind)] = [
            ("Popup", "", "Popup.show('Panel')", .window),
            ("Dialog", "", "document.createElement('dialog').showModal()", .window),
            ("Inline", "", "root.innerHTML = '<main>Panel</main>'", .frontend),
            ("Frame", "", "const frame = document.createElement('iframe'); frame.src = endpoint", .frontend),
            ("App", "", "createApp(App).mount('#root')", .frontend),
            ("HTML", "", "$('#panel').load('https://example.invalid/index.html')", .frontend),
            ("状态面板", "", "import 'https://example.invalid/entries/main.js'", .frontend),
            ("Entry", "floating window", "await import('https://example.invalid/entries/main.js')", .frontend),
            ("Entry", "", "import 'https://example.invalid/frontend/index.js'", .frontend)
        ]
        for (name, info, content, expected) in fixtures {
            XCTAssertEqual(ScriptWindowContentKind.classify(content: content, name: name, info: info), expected, name)
        }
    }

    func testWindowContentClassificationKeepsBackgroundQueriesAndOrdinaryImportsInert() {
        let fixtures = [
            "const node = document.querySelector('#variables'); console.log(node?.textContent)",
            "const previous = document.body.innerHTML; saveVariables(previous)",
            "if (node.innerHTML === '') saveVariables({empty:true})",
            "import 'https://example.invalid/library/index.js'",
            "import {parse} from 'https://example.invalid/modules/data.js'; parse(input)",
            "loader.load('https://example.invalid/data.json')"
        ]
        for content in fixtures {
            XCTAssertEqual(ScriptWindowContentKind.classify(content: content, name: "Data worker", info: ""), .background, content)
        }
        XCTAssertEqual(ScriptWindowContentKind.classify(content: "", name: "状态面板", info: ""), .background)
    }

    @MainActor func testAutomaticWindowCandidateUsesCurrentCardAndInvalidatesCachedSourceFeatures() {
        func script(_ id: String, name: String, content: String) -> JSONValue {
            .object(["type": .string("script"), "id": .string(id), "name": .string(name),
                     "enabled": .bool(true), "content": .string(content)])
        }
        func raw(_ scripts: [JSONValue]) -> JSONValue {
            .object(["extensions": .object(["tavern_helper": .object(["scripts": .array(scripts)])])])
        }
        let backend = script("worker", name: "Data worker", content: "document.querySelector('#variables')")
        let frontend = script("frontend", name: "状态面板", content: "import 'https://example.invalid/entries/main.js'")
        let window = script("window", name: "Window", content: "callGenericPopup('Panel')")
        let card = ImportedCharacter(name: "Current card", raw: raw([backend]), source: .json)
        let other = ImportedCharacter(name: "Other card", raw: raw([window]), source: .json)
        let chat = Conversation(characterID: card.id)
        let preset = ImportedPreset(name: "Preset", apiFamily: "openai", raw: raw([window]))
        let store = AppStore()
        store.state.characters = [card, other]
        store.state.selectedCharacterID = card.id
        store.state.conversations = [chat]
        store.state.selectedConversationID = chat.id
        store.state.presets = [preset]
        store.state.selectedPresetID = preset.id
        store.state.importedSettings = SillyTavernSettings(raw: .object([
            "extension_settings": .object(["tavern_helper": .object([
                "script": .object(["scripts": .array([window])])
            ])])
        ]))
        XCTAssertFalse(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))

        store.state.characters[0].raw = raw([backend, frontend])
        XCTAssertTrue(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
        let scripts = store.activeCharacterScripts(conversationID: chat.id, characterID: card.id)
        let request = ScriptWindowSession.request(store: store, context: .init(conversationID: chat.id), scripts: scripts, title: "Window")
        let frontendID = "character:\(card.id.uuidString):frontend"
        XCTAssertEqual(request.initialScriptID, frontendID)

        // No author code ran or window report/button override was needed.
        // Renaming an opaque remote entry removes its only UI evidence.
        let renamed = script("frontend", name: "Data worker", content: "import 'https://example.invalid/entries/main.js'")
        store.state.characters[0].raw = raw([backend, renamed])
        XCTAssertFalse(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
        store.state.characters[0].raw = raw([backend, frontend])
        store.state.scriptEnabledOverrides[frontendID] = false
        XCTAssertFalse(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
        store.state.scriptEnabledOverrides.removeValue(forKey: frontendID)
        XCTAssertTrue(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
        store.state.hiddenScriptIDs.insert(frontendID)
        XCTAssertFalse(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
        store.state.characters[0].raw = raw([])
        XCTAssertFalse(store.hasCharacterFloatingWindowScripts(conversationID: chat.id))
    }

    @MainActor func testImportsSettingsAndTavernHelperScriptTree() throws {
        let source = """
        {
          "username": "Mika",
          "main_api": "openai",
          "extension_settings": {
            "tavern_helper": {
              "script": {
                "scripts": [
                  { "type": "folder", "name": "Tools", "scripts": [
                    { "type": "script", "id": "welcome", "name": "Welcome", "enabled": true, "content": "console.log('hi')" }
                  ] }
                ]
              }
            }
          }
        }
        """

        let artifact = try SillyTavernImporter().importArtifact(data: Data(source.utf8), fileName: "settings.json")
        guard case let .settings(settings) = artifact else {
            return XCTFail("Expected settings artifact")
        }
        XCTAssertEqual(settings.userName, "Mika")
        let scripts = TavernScript.flattened(from: settings.tavernHelperGlobalScriptTrees, scope: .global)
        XCTAssertEqual(scripts.map(\.name), ["Welcome"])
        XCTAssertEqual(scripts.first?.id, "welcome")
    }

    @MainActor func testReadsCCV3PNGCardWithPriorityOverChara() throws {
        let chara = Data("{\"name\":\"Older\",\"description\":\"legacy\"}".utf8).base64EncodedString()
        let ccv3 = Data("{\"spec\":\"chara_card_v3\",\"data\":{\"name\":\"Newest\",\"description\":\"v3\"}}".utf8).base64EncodedString()
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        png.append(pngChunk(type: "tEXt", text: "chara\0\(chara)"))
        png.append(pngChunk(type: "tEXt", text: "ccv3\0\(ccv3)"))
        png.append(pngChunk(type: "IEND", text: ""))

        let artifact = try SillyTavernImporter().importArtifact(data: png, fileName: "card.png")
        guard case let .character(card) = artifact else {
            return XCTFail("Expected character artifact")
        }
        XCTAssertEqual(card.source, .pngCCV3)
        XCTAssertEqual(card.name, "Newest")
    }

    @MainActor func testScriptRuntimePersistsVariablesAndQueuesSlashSend() {
        let script = TavernScript(
            id: "script",
            name: "Compatibility",
            content: "TavernHelper.insertOrAssignVariables({ mood: 'calm' }); TavernHelper.triggerSlash('/send hello');",
            enabled: true,
            info: "",
            scope: .global,
            raw: .object([:])
        )

        let result = TavernHelperRuntime().execute(script: script, variables: ["count": .number(1)])
        XCTAssertTrue(result.succeeded, result.summary)
        XCTAssertEqual(result.variables["mood"], .string("calm"))
        XCTAssertEqual(result.variables["count"], .number(1))
        XCTAssertEqual(result.queuedUserMessages, ["hello"])
    }

    @MainActor func testRawPresetFieldsSurviveJSONRoundTrip() throws {
        let source = """
        { "temperature": 0.7, "extensions": { "tavern_helper": { "variables": { "keep": true } } }, "future_field": { "nested": [1, 2, 3] } }
        """
        let artifact = try SillyTavernImporter().importArtifact(data: Data(source.utf8), fileName: "portable.json")
        guard case let .preset(preset) = artifact else { return XCTFail("Expected preset artifact") }
        let data = try preset.raw.prettyPrintedData()
        let restored = try JSONValue.decode(data: data)
        XCTAssertEqual(restored["future_field"]?["nested"]?.arrayValue?.count, 3)
        XCTAssertEqual(restored.value(at: ["extensions", "tavern_helper", "variables", "keep"])?.boolValue, true)
    }

    @MainActor func testShortHistoryKeepsDepthOrderAndRoleBoundaries() async throws {
        func injection(_ id: String, role: String, depth: Int, order: Int) -> JSONValue {
            .object(["identifier": .string(id), "role": .string(role), "content": .string(id),
                     "injection_position": .number(1), "injection_depth": .number(Double(depth)),
                     "injection_order": .number(Double(order))])
        }
        let preset = ImportedPreset(name: "Layers", apiFamily: "openai", raw: .object(["prompts": .array([
            .object(["identifier": .string("chatHistory"), "marker": .bool(true)]),
            injection("last", role: "system", depth: 2, order: 200),
            injection("middle", role: "system", depth: 2, order: 100),
            injection("user", role: "user", depth: 2, order: 100),
            injection("first", role: "system", depth: 2, order: 10),
            injection("assistant", role: "assistant", depth: 2, order: 100),
            injection("deep", role: "system", depth: 4, order: 200)
        ])]))
        let prompt = try await PromptBuilder().messages(
            conversation: Conversation(messages: [.init(role: .user, content: "turn")]),
            character: nil, worldBooks: [], preset: preset, userName: "Player",
            scriptPrompts: [.init(id: "extra", position: .inChat, depth: 2, role: .system,
                                  content: "extra", shouldScan: false)]
        )
        XCTAssertEqual(prompt, [
            .init(role: .system, content: "deep"),
            .init(role: .system, content: "first"),
            .init(role: .assistant, content: "assistant"),
            .init(role: .user, content: "user"),
            .init(role: .system, content: "middle\nextra"),
            .init(role: .system, content: "last"),
            .init(role: .user, content: "turn")
        ])
    }

    @MainActor func testPresetOrderFallbackIsSharedBySenderEditorAndHelper() throws {
        let source = """
        {"prompts":[{"identifier":"unused"},{"identifier":"kept"}],
         "prompt_order":[{"character_id":100001,"order":null},
                         {"character_id":"100000","order":[{"identifier":"kept"},{"identifier":"chatHistory"}]}]}
        """
        let raw = try JSONValue.decode(data: Data(source.utf8))
        let preset = ImportedPreset(name: "Order", apiFamily: "openai", raw: raw)
        let expected = ["kept", "chatHistory"]
        XCTAssertEqual(preset.promptItems.map(\.id), expected)
        var draft = PresetEditingDraft(preset: preset, name: preset.name)
        XCTAssertEqual(draft.used.map(\.id), expected)
        let helperRows = try XCTUnwrap(HelperPresetAdapter.value(preset)["prompts"]?.arrayValue)
        XCTAssertEqual(helperRows.compactMap { $0["id"]?.stringValue }, expected)
        draft.used.reverse()
        var edited = preset
        edited.raw = try draft.serialized().raw
        XCTAssertEqual(edited.raw["prompt_order"]?.arrayValue?.first, raw["prompt_order"]?.arrayValue?.first)
        XCTAssertEqual(edited.promptItems.map(\.id), ["chatHistory", "kept"])
    }

    @MainActor func testLegacyPromptFieldsCanBeImportedWithoutSamplingSettings() throws {
        let source = #"{"main_prompt":"head","jailbreak_prompt":"tail"}"#
        let artifact = try SillyTavernImporter().importArtifact(data: Data(source.utf8), fileName: "legacy.json")
        guard case let .preset(preset) = artifact else { return XCTFail("Expected legacy preset") }
        XCTAssertEqual(preset.promptItems.map(\.content), ["head", "tail"])
    }

    @MainActor func testImportedStarterCopySkipsAvatarMigrationAndRecordsCompletion() throws {
        var card = try XCTUnwrap(FirstLaunchCharacters.makeState().characters.first)
        card.isStarterExample = false
        card.avatarData = nil
        var state = AppState()
        state.characters = [card]
        XCTAssertTrue(FirstLaunchCharacters.installLegacyAvatars(in: &state))
        XCTAssertNil(state.characters.first?.avatarData)
        XCTAssertTrue(state.hasInstalledStarterAvatars)
        XCTAssertFalse(FirstLaunchCharacters.installLegacyAvatars(in: &state))
    }

    @MainActor func testImportedCardMarkupUsesSamePolicyAsWebKitAndScripts() throws {
        let source = #"{"name":"Rendering Fixture","first_mes":"```html\n<div><button onclick='this.textContent=1'>Card</button></div>\n```"}"#
        let artifact = try SillyTavernImporter().importArtifact(data: Data(source.utf8), fileName: "rendering-card.json")
        guard case let .character(card) = artifact else { return XCTFail("Expected card") }
        let store = AppStore()
        store.state.characters = [card]
        let opening = try XCTUnwrap(card.greetings.first.flatMap { store.makeGreetingMessage($0, character: card) })
        let policy = store.messageRenderingPolicy(for: opening, characterID: card.id)
        XCTAssertTrue(policy.renderCodeBlocks)
        XCTAssertTrue(policy.scriptsEnabled)
        XCTAssertTrue(store.presentation(for: opening, characterID: card.id).containsHTML)
        XCTAssertEqual(MessageHTMLContent(opening.content, renderCodeBlocks: policy.renderCodeBlocks).format, .fragment)
        var reply = ChatMessage(role: .assistant, content: "```html\n<script>example()</script><div>Generated</div>\n```")
        reply.helperExtra = ["tavern_pocket_message_scripts": .object([
            "variant": .string(reply.activeVariantID.uuidString), "enabled": .bool(false)
        ])]
        XCTAssertTrue(store.presentation(for: reply, characterID: card.id).containsHTML)
        XCTAssertTrue(store.messageRenderingPolicy(for: reply, characterID: card.id).scriptsEnabled)
    }

    @MainActor func testManualExpansionSurvivesGenerationAndOnlyResetsOnExit() {
        let conversationID = UUID()
        let ids = (0..<3).map { _ in UUID() }
        let session = ChatMessageExpansionSession()
        let window = ChatMessageExpansionWindow(assistantMessageIDs: ids)
        session.synchronize(conversationID: conversationID, window: window)
        XCTAssertEqual(session.expandedMessageIDs, Set(ids.suffix(2)))
        session.expand(ids[0])
        XCTAssertEqual(session.expandedMessageIDs, Set(ids))
        session.end()
        XCTAssertTrue(session.expandedMessageIDs.isEmpty)
        session.begin()
        XCTAssertEqual(session.expandedMessageIDs, Set(ids.suffix(2)))
        session.expand(ids[0])
        let next = UUID()
        session.synchronize(conversationID: conversationID,
                            window: .init(assistantMessageIDs: ids, generationID: next))
        XCTAssertEqual(session.expandedMessageIDs, Set([ids[0], ids[2], next]))
        XCTAssertFalse(session.expandedMessageIDs.contains(ids[1]))
        session.synchronize(conversationID: conversationID, window: .init(assistantMessageIDs: ids + [next]))
        XCTAssertEqual(session.expandedMessageIDs, Set([ids[0], ids[2], next]))
        session.synchronize(conversationID: conversationID,
                            window: .init(assistantMessageIDs: ids + [next], generationID: UUID(), replacingMessageID: next))
        XCTAssertTrue(session.expandedMessageIDs.contains(next))
        XCTAssertFalse(session.allowsDocument(for: next))
        session.synchronize(conversationID: conversationID, window: .init(assistantMessageIDs: ids + [next]))
        XCTAssertTrue(session.allowsDocument(for: next))
        session.begin()
        XCTAssertTrue(session.expandedMessageIDs.contains(ids[0]))
        session.end()
        session.begin()
        XCTAssertEqual(session.expandedMessageIDs, Set([ids[2], next]))
    }

    @MainActor func testNonModelDocumentsStayEligibleWithoutReplacingLatestReplies() {
        let chatID = UUID()
        let replies = (0..<4).map { _ in UUID() }
        let nonModels = (0..<7).map { _ in UUID() }
        let session = ChatMessageExpansionSession()
        let window = ChatMessageExpansionWindow(assistantMessageIDs: replies, nonAssistantMessageIDs: nonModels)
        session.synchronize(conversationID: chatID, window: window)
        XCTAssertEqual(session.automaticMessageIDs, Set(replies.suffix(2)))
        XCTAssertEqual(session.expandedMessageIDs, Set(replies.suffix(2)).union(nonModels))
        XCTAssertTrue(nonModels.allSatisfy { session.allowsDocument(for: $0) })
        session.expand(replies[0])
        session.expand(replies[1])
        XCTAssertEqual(session.expandedMessageIDs, Set(replies + nonModels))
        let next = UUID()
        session.synchronize(conversationID: chatID,
                            window: .init(assistantMessageIDs: replies, nonAssistantMessageIDs: nonModels, generationID: next))
        XCTAssertTrue(nonModels.allSatisfy { session.allowsDocument(for: $0) })
        XCTAssertEqual(session.automaticMessageIDs, Set([replies[3], next]))
        XCTAssertTrue(session.expandedMessageIDs.isSuperset(of: [replies[0], replies[1], replies[3], next]))
        session.end()
        XCTAssertTrue(session.expandedMessageIDs.isEmpty)
        XCTAssertFalse(session.allowsDocument(for: nonModels[0]))
        session.activate(conversationID: chatID, window: window)
        XCTAssertEqual(session.expandedMessageIDs, Set(replies.suffix(2)).union(nonModels))
    }

    @MainActor func testExpandedMarkdownImagesSurviveNewMessagesUntilPageExit() throws {
        let session = ChatMessageExpansionSession()
        let layout = ChatTranscriptLayoutContext()
        let conversationID = UUID()
        let ids = (0..<3).map { _ in UUID() }
        session.synchronize(conversationID: conversationID, window: .init(assistantMessageIDs: ids))
        layout.messageDocuments.bind(session)
        session.expand(ids[0])
        let context = HelperRuntimeContext(conversationID: conversationID, messageID: ids[0], messageVariantID: UUID())
        let url = try XCTUnwrap(URL(string: "https://example.invalid/image.png"))
        layout.retainMarkdownImage(Image(systemName: "photo"), context: context, url: url)
        XCTAssertNotNil(layout.markdownImage(context: context, url: url))
        session.synchronize(conversationID: conversationID, window: .init(assistantMessageIDs: ids, generationID: UUID()))
        XCTAssertNotNil(layout.markdownImage(context: context, url: url))
        session.end()
        XCTAssertNil(layout.markdownImage(context: context, url: url))
    }

    @MainActor func testEntryWaitsForBothCurrentRepliesAndFinishesOnlyOnce() {
        let first = ChatMessage(role: .assistant, content: "First")
        var second = ChatMessage(role: .assistant, content: "Second")
        let oldSecond = ChatTranscriptEntryMessage(second)
        let entry = ChatTranscriptEntryState(messages: [ChatTranscriptEntryMessage(first), oldSecond])
        entry.markReady(ChatTranscriptEntryMessage(first))
        XCTAssertFalse(entry.isReady)
        second.content = "Updated second"
        // Archive edits cannot change the content mounted by the preparation
        // view until its waiting identities are reconciled in the same state.
        XCTAssertEqual(entry.preparingMessages[1].message.content, "Second")
        entry.reconcile([ChatTranscriptEntryMessage(first), ChatTranscriptEntryMessage(second)])
        XCTAssertEqual(entry.preparingMessages[1].message.content, "Updated second")
        entry.markReady(oldSecond)
        XCTAssertFalse(entry.isReady)
        entry.markReady(ChatTranscriptEntryMessage(second))
        XCTAssertTrue(entry.isReady)
        entry.reconcile([ChatTranscriptEntryMessage(ChatMessage(role: .assistant, content: "Later reply"))])
        XCTAssertTrue(entry.isReady)
        entry.end()
        entry.begin(messages: [ChatTranscriptEntryMessage(second)])
        XCTAssertFalse(entry.isReady)
        entry.finish()
        XCTAssertTrue(entry.isReady)
    }

    @MainActor func testPreparedHeightCannotRemainBlockedByRemovedScrollHost() {
        let layout = ChatTranscriptLayoutContext()
        layout.isUserScrolling = { true }
        let key = ChatTranscriptLayoutContext.HTMLHeightKey(
            conversationID: UUID(), messageID: UUID(), variantID: nil, source: "<div>Card</div>",
            themeJSON: "{}", dynamicType: "large", colorScheme: "light", colorContrast: "standard",
            scriptsEnabled: true, renderCodeBlocks: true, externalResourcesEnabled: false,
            containerWidth: 390, windowHeight: 844)
        var applied: CGFloat?
        layout.updateHeight(480, confirmed: true, key: key, ownerID: UUID()) { applied = $0 }
        layout.flushHeightUpdates()
        XCTAssertNil(applied)
        layout.detachScrollOwner()
        XCTAssertEqual(applied, 480)
    }

    @MainActor func testExpandedDocumentIsSharedWhileAttachedAndReleasedOnlyWhenFolded() throws {
        let store = AppStore()
        let messages = [ChatMessage(role: .assistant, content: "<div><button>Older</button></div>"),
                        ChatMessage(role: .assistant, content: "<div><button>Latest</button></div>")]
        let chat = Conversation(messages: messages)
        store.state.conversations = [chat]
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: chat.id, window: .init(assistantMessageIDs: messages.map(\.id)))
        let cache = ChatMessageDocumentCache()
        cache.bind(session)
        let key = ChatMessageDocumentCache.Key(conversationID: chat.id, messageID: messages[0].id,
                                               variantID: messages[0].activeVariantID,
                                               source: store.presentation(for: messages[0], characterID: nil, depth: 1).text,
                                               originalContent: messages[0].content,
                                               renderCodeBlocks: true, scriptsEnabled: true)
        var created: ChatMessageDocumentCache.Document? = .init(webView: WKWebView(), coordinator: .init(
            store: store, runtimeContext: .init(conversationID: chat.id, messageID: messages[0].id), height: .constant(100)))
        let originalIdentity = ObjectIdentifier(try XCTUnwrap(created))
        created?.attachmentID = UUID()
        cache.insert(try XCTUnwrap(created), for: key, store: store)
        created = nil
        let first = try XCTUnwrap(cache.acquire(key, store: store))
        XCTAssertEqual(ObjectIdentifier(first), originalIdentity)
        XCTAssertTrue(cache.acquire(key, store: store) === first)
        // Preparing and visible cells can request the same still-attached page.
        XCTAssertNotNil(first.attachmentID)
        XCTAssertTrue(cache.contains(first))
        session.synchronize(conversationID: chat.id,
                            window: .init(assistantMessageIDs: messages.map(\.id), generationID: UUID()))
        XCTAssertNil(cache.acquire(key, store: store))
        XCTAssertFalse(cache.contains(first))
        XCTAssertNil(first.attachmentID)
        cache.reset()
    }

    func testLegacyStreamingPreferencesKeepToggleAndMigrateToRealtime() throws {
        for speed in ["slow", "fast", "immediate", "unknown-legacy-value"] {
            let data = Data("""
                {"streamingEnabled":false,"streamingOutputSpeed":"\(speed)",
                 "streamRegexEnabled":true,"automaticExpandedMessageCount":3}
                """.utf8)
            var settings = try JSONDecoder().decode(TavernHelperConfiguration.self, from: data)
            XCTAssertFalse(settings.streamingEnabled)
            XCTAssertEqual(settings.streamingOutputSpeed, .followResponse)
            XCTAssertFalse(settings.streamRegexEnabled)
            XCTAssertEqual(settings.automaticExpandedMessageCount, 3)
            settings.streamingEnabled = true
            settings.streamingOutputSpeed = .slow
            settings.streamRegexEnabled = true
            XCTAssertEqual(settings.streamingOutputSpeed, .followResponse)
            XCTAssertFalse(settings.streamingOutputSpeed.animatesReceivedText)
            XCTAssertFalse(settings.streamRegexEnabled)
            let encoded = try JSONValue.decode(data: JSONEncoder().encode(settings))
            XCTAssertEqual(encoded["streamingEnabled"], .bool(true))
            XCTAssertNil(encoded["streamingOutputSpeed"])
            XCTAssertNil(encoded["streamRegexEnabled"])
        }
    }

    @MainActor func testDocumentResolutionRejectsStaleSourcesBeforeCreatingWebViews() {
        let store = AppStore()
        let message = ChatMessage(role: .assistant, content: "<div>First</div>")
        let chat = Conversation(messages: [message])
        store.state.conversations = [chat]
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: chat.id, window: .init(assistantMessageIDs: [message.id]))
        let cache = ChatMessageDocumentCache()
        cache.bind(session)
        let firstKey = ChatMessageDocumentCache.Key(conversationID: chat.id, messageID: message.id,
            variantID: message.activeVariantID, source: message.content, originalContent: message.content,
            renderCodeBlocks: true, scriptsEnabled: true)
        guard case .create = cache.resolve(firstKey, store: store) else {
            return XCTFail("An eligible, unloaded message must allow exactly its current source")
        }
        store.state.conversations[0].messages[0].content = "<div>Edited</div>"
        guard case .obsolete = cache.resolve(firstKey, store: store) else {
            return XCTFail("An old cell must not create an unretained page for stale content")
        }
        let edited = store.state.conversations[0].messages[0]
        let currentKey = ChatMessageDocumentCache.Key(conversationID: chat.id, messageID: edited.id,
            variantID: edited.activeVariantID, source: edited.content, originalContent: edited.content,
            renderCodeBlocks: true, scriptsEnabled: true)
        guard case .create = cache.resolve(currentKey, store: store) else {
            return XCTFail("The edited message must remain loadable")
        }
        session.end()
        guard case .obsolete = cache.resolve(currentKey, store: store) else {
            return XCTFail("A hidden page must not create a replacement document")
        }
        cache.reset()
    }

    @MainActor func testFilteredArchiveEditsKeepLoadedDocumentButRejectStaleRows() throws {
        let store = AppStore()
        let rule: JSONValue = .object([
            "id": .string("metadata-filter"), "scriptName": .string("Metadata filter"),
            "findRegex": .string("\\[meta:[^\\]]*\\]"), "replaceString": .string(""),
            "placement": .array([.number(2)]), "markdownOnly": .bool(true), "disabled": .bool(false)
        ])
        store.state.importedSettings = SillyTavernSettings(raw: .object([
            "extension_settings": .object(["regex": .array([rule])])
        ]))
        store.state.presets = []
        store.state.selectedPresetID = nil
        let reply = ChatMessage(role: .assistant, content: "<div>Stable page</div>[meta:first]")
        let chat = Conversation(messages: [reply])
        store.state.conversations = [chat]
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: chat.id, window: .init(assistantMessageIDs: [reply.id]))
        let cache = ChatMessageDocumentCache()
        cache.bind(session)
        func key(for message: ChatMessage, depth: Int) -> ChatMessageDocumentCache.Key {
            let policy = cache.renderingPolicy(for: message, characterID: nil, depth: depth,
                                               conversationID: chat.id, store: store)
            return .init(conversationID: chat.id, messageID: message.id, variantID: message.activeVariantID,
                         source: cache.presentation(for: message, characterID: nil, depth: depth,
                                                    conversationID: chat.id, store: store).text,
                         originalContent: message.content, renderCodeBlocks: policy.renderCodeBlocks,
                         scriptsEnabled: policy.scriptsEnabled)
        }
        let original = key(for: reply, depth: 0)
        XCTAssertEqual(original.source, "<div>Stable page</div>")
        let document = ChatMessageDocumentCache.Document(webView: WKWebView(), coordinator: .init(
            store: store, runtimeContext: .init(conversationID: chat.id, messageID: reply.id), height: .constant(100)))
        cache.insert(document, for: original, store: store)
        document.attachmentID = UUID()
        let attachment = document.attachmentID

        store.state.conversations[0].messages[0].content = "<div>Stable page</div>[meta:second]"
        let user = ChatMessage(role: .user, content: "Next turn")
        store.state.conversations[0].messages.append(user)
        // This synchronous eligibility update also exercises pruning before an
        // old SwiftUI cell has had an opportunity to submit its new key.
        session.synchronize(conversationID: chat.id,
                            window: .init(assistantMessageIDs: [reply.id], nonAssistantMessageIDs: [user.id]))
        let updated = key(for: store.state.conversations[0].messages[0], depth: 1)
        XCTAssertEqual(updated.source, original.source)
        XCTAssertTrue(cache.contains(document))
        XCTAssertEqual(document.attachmentID, attachment)
        XCTAssertEqual(document.coordinator.retainedDocumentKey, updated)
        guard case .obsolete = cache.resolve(original, store: store) else {
            return XCTFail("An old raw snapshot must never reclaim the retained page")
        }
        XCTAssertTrue(cache.acquire(updated, store: store) === document)

        store.state.conversations[0].messages[0].content = "<div>Changed page</div>"
        let changed = key(for: store.state.conversations[0].messages[0], depth: 1)
        guard case .create = cache.resolve(changed, store: store) else {
            return XCTFail("A real HTML change must create a fresh document")
        }
        let replacement = ChatMessageDocumentCache.Document(webView: WKWebView(), coordinator: .init(
            store: store, runtimeContext: .init(conversationID: chat.id, messageID: reply.id), height: .constant(100)))
        cache.insert(replacement, for: changed, store: store)
        XCTAssertFalse(cache.contains(document))
        XCTAssertNil(document.attachmentID)
        XCTAssertTrue(cache.acquire(changed, store: store) === replacement)
        cache.reset()
    }

    @MainActor func testReturningPageRevalidatesWarmDisplayAgainstCurrentDepth() {
        let store = AppStore()
        let rule: JSONValue = .object([
            "id": .string("warm-tail"), "scriptName": .string("Warm tail"),
            "findRegex": .string("TOKEN"), "replaceString": .string("<div>Tail only</div>"),
            "placement": .array([.number(2)]), "markdownOnly": .bool(true),
            "minDepth": .number(0), "maxDepth": .number(0), "disabled": .bool(false)
        ])
        store.state.importedSettings = SillyTavernSettings(raw: .object([
            "extension_settings": .object(["regex": .array([rule])])
        ]))
        store.state.presets = []
        store.state.selectedPresetID = nil
        let reply = ChatMessage(role: .assistant, content: "TOKEN")
        let chat = Conversation(messages: [reply])
        store.state.conversations = [chat]
        let session = ChatMessageExpansionSession()
        let cache = ChatMessageDocumentCache()
        session.synchronize(conversationID: chat.id, window: .init(assistantMessageIDs: [reply.id]))
        cache.bind(session)
        XCTAssertEqual(cache.presentation(for: reply, characterID: nil, depth: 0,
                                         conversationID: chat.id, store: store).text, "<div>Tail only</div>")
        cache.retainSessionArtifacts()
        session.end()
        cache.reset()
        let user = ChatMessage(role: .user, content: "New turn while away")
        store.state.conversations[0].messages.append(user)
        session.activate(conversationID: chat.id,
                         window: .init(assistantMessageIDs: [reply.id], nonAssistantMessageIDs: [user.id]))
        cache.bind(session)
        XCTAssertEqual(cache.presentation(for: reply, characterID: nil, depth: 1,
                                         conversationID: chat.id, store: store).text, "TOKEN")
        cache.reset()
    }

    @MainActor func testWarmHeightSeedsLayoutWithoutRestoringDocumentReadiness() {
        let store = AppStore()
        let reply = ChatMessage(role: .assistant, content: "<div>Card</div>")
        let chat = Conversation(messages: [reply])
        store.state.conversations = [chat]
        let key = ChatTranscriptLayoutContext.HTMLHeightKey(
            conversationID: chat.id, messageID: reply.id, variantID: reply.activeVariantID, source: reply.content,
            themeJSON: "{}", dynamicType: "large", colorScheme: "light", colorContrast: "standard",
            scriptsEnabled: true, renderCodeBlocks: true, externalResourcesEnabled: false,
            containerWidth: 390, windowHeight: 844)
        let first = ChatTranscriptLayoutContext()
        first.prepareSessionCache(conversationID: chat.id, store: store)
        first.updateHeight(640, confirmed: true, key: key, ownerID: UUID(), needsApply: false) { _ in }
        first.retainSessionArtifacts()
        first.reset()
        let returning = ChatTranscriptLayoutContext()
        returning.prepareSessionCache(conversationID: chat.id, store: store)
        XCTAssertEqual(returning.cachedHeight(for: key), 640)
        let entry = ChatTranscriptEntryState(messages: [ChatTranscriptEntryMessage(reply)])
        XCTAssertFalse(entry.isReady)
        entry.markReady(ChatTranscriptEntryMessage(reply))
        XCTAssertTrue(entry.isReady)
        returning.reset()
        store.conversationSessionCache.releaseForMemoryPressure()
        let afterPressure = ChatTranscriptLayoutContext()
        afterPressure.prepareSessionCache(conversationID: chat.id, store: store)
        XCTAssertNil(afterPressure.cachedHeight(for: key))
        afterPressure.reset()
    }

    @MainActor func testCollapsePreservesCompleteArchiveRegexAndHelperReads() throws {
        let store = AppStore()
        let messages = [ChatMessage(role: .assistant, content: "<div>Old complete content</div>", helperData: ["keep": .bool(true)]),
                        ChatMessage(role: .user, content: "User turn"),
                        ChatMessage(role: .assistant, content: "# Second reply"),
                        ChatMessage(role: .assistant, content: "Third reply")]
        let conversation = Conversation(messages: messages)
        store.state.conversations = [conversation]
        let archived = try JSONEncoder().encode(conversation)
        let bridge = TavernHelperBridge(store: store, context: .init(conversationID: conversation.id))
        let snapshot = bridge.snapshot()
        let regexText = store.regexDisplayText(for: messages[0], characterID: nil, depth: 3)
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: conversation.id,
                            window: .init(assistantMessageIDs: messages.filter { $0.role == .assistant }.map(\.id),
                                          nonAssistantMessageIDs: messages.filter { $0.role != .assistant }.map(\.id)))
        XCTAssertFalse(session.expandedMessageIDs.contains(messages[0].id))
        XCTAssertTrue(session.expandedMessageIDs.contains(messages[1].id))
        XCTAssertTrue(session.allowsDocument(for: messages[1].id))
        session.expand(messages[0].id)
        session.end()
        let current = try XCTUnwrap(store.state.conversations.first)
        XCTAssertEqual(try JSONValue.decode(data: JSONEncoder().encode(current)), try JSONValue.decode(data: archived))
        XCTAssertEqual(bridge.snapshot(), snapshot)
        XCTAssertEqual(store.regexDisplayText(for: messages[0], characterID: nil, depth: 3), regexText)
        XCTAssertNil(current.messages[0].helperHidden)
    }

    @MainActor func testExpandedVisualProjectionSurvivesAmbientUpdatesAndResetsOnExit() {
        let store = AppStore()
        let rule: JSONValue = .object([
            "id": .string("tail-display"), "scriptName": .string("Tail display"),
            "findRegex": .string("TOKEN"), "replaceString": .string("<div>Tail page</div>"),
            "placement": .array([.number(2)]), "markdownOnly": .bool(true),
            "minDepth": .number(0), "maxDepth": .number(0), "disabled": .bool(false)
        ])
        store.state.importedSettings = SillyTavernSettings(raw: .object([
            "extension_settings": .object(["regex": .array([rule])])
        ]))
        store.state.presets = []
        store.state.selectedPresetID = nil
        var reply = ChatMessage(role: .assistant, content: "TOKEN")
        let chat = Conversation(messages: [reply])
        store.state.conversations = [chat]
        let session = ChatMessageExpansionSession()
        session.synchronize(conversationID: chat.id, window: .init(assistantMessageIDs: [reply.id]))
        let cache = ChatMessageDocumentCache()
        cache.bind(session)
        let first = cache.presentation(for: reply, characterID: nil, depth: 0, conversationID: chat.id, store: store)
        XCTAssertEqual(first.text, "<div>Tail page</div>")

        let user = ChatMessage(role: .user, content: "Next turn")
        store.state.conversations[0].messages.append(user)
        store.state.conversations[0].variables["changed"] = .bool(true)
        let currentWindow = ChatMessageExpansionWindow(assistantMessageIDs: [reply.id], nonAssistantMessageIDs: [user.id])
        session.synchronize(conversationID: chat.id, window: currentWindow)
        XCTAssertEqual(cache.presentation(for: reply, characterID: nil, depth: 1,
                                         conversationID: chat.id, store: store).text, first.text)
        // Data interfaces continue to see the appended message and variable;
        // only this already-open page keeps its initial display projection.
        let snapshot = TavernHelperBridge(store: store, context: .init(conversationID: chat.id)).snapshot()
        XCTAssertEqual(snapshot["messages"]?.arrayValue?.count, 2)
        XCTAssertEqual(snapshot["scopes"]?["chat"]?["changed"], .bool(true))

        session.end()
        session.activate(conversationID: chat.id, window: currentWindow)
        XCTAssertEqual(cache.presentation(for: reply, characterID: nil, depth: 1,
                                         conversationID: chat.id, store: store).text, "TOKEN")
        reply.content = "EDITED"
        store.state.conversations[0].messages[0] = reply
        XCTAssertEqual(cache.presentation(for: reply, characterID: nil, depth: 1,
                                         conversationID: chat.id, store: store).text, "EDITED")
        cache.reset()
    }

    @MainActor func testMarkdownStillUsesNativeBlockSemantics() throws {
        let store = AppStore()
        let message = ChatMessage(role: .assistant, content: "# Heading\n\n- One\n- Two\n\n> Quote\n\n```javascript\nconst html = '<div>Example</div>';\n```\n\n| A | B |\n| --- | --- |\n| One | Two |")
        let presentation = store.presentation(for: message, characterID: nil)
        XCTAssertFalse(presentation.containsHTML)
        let markdown = try XCTUnwrap(presentation.nativeMarkdown)
        XCTAssertTrue(markdown.blocks.contains { if case .heading = $0.kind { return true }; return false })
        XCTAssertTrue(markdown.blocks.contains { if case .code = $0.kind { return true }; return false })
        XCTAssertTrue(markdown.blocks.contains { $0.table != nil })
        XCTAssertTrue(markdown.blocks.contains { $0.quoteDepth > 0 })
    }

    @MainActor func testNestedMarkdownProjectsCodeAndFollowingProseAsSeparateBlocks() throws {
        let source = "> > Example\n> >\n> > ````markdown\n> > # Sample\n> > ```html\n> > <div>Literal</div>\n> > ```\n> > ````\n\n**After**"
        let presentation = AppStore().presentation(for: ChatMessage(role: .assistant, content: source), characterID: nil)
        XCTAssertFalse(presentation.containsHTML)
        let blocks = try XCTUnwrap(presentation.nativeMarkdown).blocks
        let code = try XCTUnwrap(blocks.first { if case .code = $0.kind { return true }; return false })
        XCTAssertEqual(code.quoteDepth, 2)
        let literal = String(code.text.characters)
        XCTAssertTrue(literal.contains("# Sample\n```html\n<div>Literal</div>\n```"))
        XCTAssertEqual(blocks.last.map { String($0.text.characters) }, "After")
    }

    @MainActor func testScriptPromptsCanActivateWorldInfoWithoutSendingTheScanText() async throws {
        let book = ImportedWorldBook(name: "Test lore", raw: .object(["entries": .array([
            .object(["key": .array([.string("scan-key")]), "content": .string("matched lore"), "position": .number(0)]),
            .object(["constant": .bool(true), "triggers": .array([.string("swipe")]),
                     "content": .string("swipe lore"), "position": .number(0)]),
        ])]))
        let chat = Conversation(messages: [ChatMessage(role: .user, content: "current turn")])
        let injected: [ScriptPromptInjection] = [
            .init(id: "scan", position: .none, depth: 0, role: .system, content: "scan-key", shouldScan: true),
            .init(id: "send", position: .inChat, depth: 0, role: .assistant, content: "depth zero", shouldScan: false),
        ]
        let prompt = try await PromptBuilder().messages(
            conversation: chat, character: nil, worldBooks: [book], preset: nil,
            userName: "Player", scriptPrompts: injected
        )
        XCTAssertTrue(prompt.contains(.init(role: .system, content: "matched lore")))
        XCTAssertFalse(prompt.contains { $0.content.contains("scan-key") || $0.content.contains("swipe lore") })
        XCTAssertEqual(Array(prompt.suffix(2)), [
            .init(role: .user, content: "current turn"),
            .init(role: .assistant, content: "depth zero"),
        ])
    }

    @MainActor func testInlineHTMLDoesNotConsumeMarkdownBlocks() {
        let cache = MessagePresentationCache()
        func presentation(_ source: String, renderMarkdown: Bool = true) -> MessagePresentation {
            let message = ChatMessage(role: .assistant, content: source)
            return cache.value(message: message, conversationID: nil, characterID: nil, presetID: nil,
                               macros: [:], depth: nil, appearance: ChatAppearance(), accent: .blue,
                               allowsNativeHTML: true, renderMarkdown: renderMarkdown, renderCodeBlocks: true) {
                source
            } transformReasoning: { nil }
        }

        for source in [
            "# Heading\n\n> Quote\n\n<span>Inline</span>",
            "<span>Opening</span>\n\nHeading\n=======\n\n<span>Closing</span>",
        ] {
            let mixed = presentation(source)
            XCTAssertTrue(mixed.containsHTML)
            let html = MessageHTMLContent(mixed.text, renderCodeBlocks: true)
            XCTAssertEqual(html.format, .markdown)
            XCTAssertEqual(html.source, source)
        }

        let inline = presentation("Plain <span>styled</span> text")
        XCTAssertFalse(inline.containsHTML)
        XCTAssertEqual(String(inline.markdown.characters), "Plain styled text")

        let disabled = presentation("# Heading\n\n<span>Inline</span>", renderMarkdown: false)
        XCTAssertFalse(disabled.containsHTML)
        XCTAssertEqual(String(disabled.markdown.characters), "# Heading\n\nInline")
    }

    private func pngChunk(type: String, text: String) -> Data {
        let payload = Data(text.utf8)
        let count = UInt32(payload.count)
        var chunk = Data([
            UInt8((count >> 24) & 0xFF), UInt8((count >> 16) & 0xFF),
            UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF),
        ])
        chunk.append(Data(type.utf8))
        chunk.append(payload)
        chunk.append(Data([0, 0, 0, 0])) // CRC is not read by the metadata parser.
        return chunk
    }
}

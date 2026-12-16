import Foundation

nonisolated enum AppEdition {
    static var allowsAuthorCode: Bool {
        #if POCKET_TAVERN_APP_STORE
        false
        #else
        true
        #endif
    }

    static var allowsExternalResources: Bool {
        #if POCKET_TAVERN_APP_STORE
        false
        #else
        true
        #endif
    }
}

/// Only used to migrate the former two-stage network preference.
nonisolated private enum LegacyExternalResourcePermission: String, Codable, Sendable {
    case undetermined, allowed, denied
}

/// App-owned runtime preferences. The upstream name is retained for archive compatibility.
nonisolated struct TavernHelperConfiguration: Codable, Equatable, Sendable {
    var enabled = true
    var renderHTML = true
    var renderMarkdown = true
    // Persist separately from the obsolete automatic-run preference. Individual
    // script switches and on-demand host lifetimes still apply.
    var runScripts = true
    var transcriptMessageLimit = 50
    var automaticExpandedMessageCount = ChatMessageExpansionPolicy.defaultCount {
        didSet { automaticExpandedMessageCount = ChatMessageExpansionPolicy.normalizedCount(automaticExpandedMessageCount) }
    }
    var cachedConversationCount = ChatSessionCachePolicy.defaultCount {
        didSet { cachedConversationCount = ChatSessionCachePolicy.normalizedCount(cachedConversationCount) }
    }
    var allowExternalResources = false
    // Prompt suppression only; networking is authorized solely by the Bool above.
    var hasExternalResourceDecision = false
    var mayLoadExternalResources: Bool { AppEdition.allowsExternalResources && allowExternalResources }
    var streamingEnabled = true
    var backgroundGenerationEnabled = true
    // Source-compatible accessors for legacy drafts/settings callers. The
    // single streaming switch now always displays received text immediately.
    var streamingOutputSpeed: StreamingOutputSpeed {
        get { .followResponse }
        set { }
    }
    var streamRegexEnabled: Bool {
        get { false }
        set { }
    }

    var htmlEnabled: Bool { enabled && renderHTML }
    var markdownEnabled: Bool { enabled && renderMarkdown }

    func renderingPolicy(isModelMessage: Bool, hasHTMLDisplayTransform: Bool = false) -> MessageRenderingPolicy {
        let usesInteractiveDisplay = isModelMessage || hasHTMLDisplayTransform
        return MessageRenderingPolicy(
            renderCodeBlocks: htmlEnabled,
            scriptsEnabled: AppEdition.allowsAuthorCode && htmlEnabled && runScripts && usesInteractiveDisplay,
            renderMarkdown: markdownEnabled)
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, renderHTML, renderMarkdown, javaScriptEnabled, allowExternalResources, externalResourcePermission, streamingEnabled, transcriptMessageLimit, automaticExpandedMessageCount
        case externalResourcesEnabled, externalResourceDecisionMade, cachedConversationCount, backgroundGenerationEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        renderHTML = try values.decodeIfPresent(Bool.self, forKey: .renderHTML) ?? true
        renderMarkdown = try values.decodeIfPresent(Bool.self, forKey: .renderMarkdown) ?? true
        // Legacy runScripts controlled automatic startup and was retired. Its
        // saved false must not be mistaken for the new execution permission.
        runScripts = try values.decodeIfPresent(Bool.self, forKey: .javaScriptEnabled) ?? true
        transcriptMessageLimit = max(0, try values.decodeIfPresent(Int.self, forKey: .transcriptMessageLimit) ?? 50)
        automaticExpandedMessageCount = ChatMessageExpansionPolicy.normalizedCount(
            (try? values.decode(Int.self, forKey: .automaticExpandedMessageCount)) ?? ChatMessageExpansionPolicy.defaultCount)
        cachedConversationCount = ChatSessionCachePolicy.normalizedCount(
            (try? values.decode(Int.self, forKey: .cachedConversationCount)) ?? ChatSessionCachePolicy.defaultCount)
        if values.contains(.externalResourcesEnabled) {
            allowExternalResources = (try? values.decode(Bool.self, forKey: .externalResourcesEnabled)) ?? false
            hasExternalResourceDecision = (try? values.decode(Bool.self, forKey: .externalResourceDecisionMade))
                ?? allowExternalResources
        } else {
            // An old loading switch alone was never consent. Only a recorded
            // grant with its loading switch still on migrates to authorized.
            let oldLoading = (try? values.decode(Bool.self, forKey: .allowExternalResources)) ?? true
            let oldPermission = (try? values.decode(LegacyExternalResourcePermission.self, forKey: .externalResourcePermission)) ?? .undetermined
            allowExternalResources = oldLoading && oldPermission == .allowed
            hasExternalResourceDecision = !oldLoading || oldPermission != .undetermined
        }
        streamingEnabled = try values.decodeIfPresent(Bool.self, forKey: .streamingEnabled) ?? true
        backgroundGenerationEnabled = try values.decodeIfPresent(Bool.self, forKey: .backgroundGenerationEnabled) ?? true
        // Removed speed/stream-regex fields are intentionally ignored, even
        // when an old archive used a slow or unknown value. Final source and
        // display regex processing still happens during normal finalization.
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(renderHTML, forKey: .renderHTML)
        try values.encode(renderMarkdown, forKey: .renderMarkdown)
        try values.encode(runScripts, forKey: .javaScriptEnabled)
        try values.encode(transcriptMessageLimit, forKey: .transcriptMessageLimit)
        try values.encode(automaticExpandedMessageCount, forKey: .automaticExpandedMessageCount)
        try values.encode(cachedConversationCount, forKey: .cachedConversationCount)
        try values.encode(allowExternalResources, forKey: .externalResourcesEnabled)
        try values.encode(hasExternalResourceDecision, forKey: .externalResourceDecisionMade)
        try values.encode(streamingEnabled, forKey: .streamingEnabled)
        try values.encode(backgroundGenerationEnabled, forKey: .backgroundGenerationEnabled)
    }
}

/// Shared bounds for persisted preferences, settings choices and runtime windows.
nonisolated enum ChatMessageExpansionPolicy {
    static let defaultCount = 2
    static let supportedCounts = 2...5

    static func normalizedCount(_ value: Int) -> Int {
        min(supportedCounts.upperBound, max(supportedCounts.lowerBound, value))
    }
}

nonisolated enum ChatSessionCachePolicy {
    static let defaultCount = 2
    static let supportedCounts = 1...3

    static func normalizedCount(_ value: Int) -> Int {
        min(supportedCounts.upperBound, max(supportedCounts.lowerBound, value))
    }
}

/// Native window discovery and the injected bridge share this exact action
/// vocabulary. A window request cannot turn into an arbitrary script button.
nonisolated enum ScriptFloatingWindowAction {
    static let namePattern = #"^[\p{P}\p{S}\p{M}\s\u200D]*(?:(?:打开|显示|唤起|展开)?\s*(?:悬浮窗|浮窗|窗口|(?:设置|配置)(?:面板|窗口)?|控制面板|状态(?:栏|面板|窗口)|角色(?:状态|面板))|(?:(?:open|show)\s+)?(?:(?:floating\s+)?window|settings(?:\s+(?:panel|window))?|configuration(?:\s+(?:panel|window))?|(?:character\s+)?status(?:\s+(?:panel|window))?|control\s+panel))[\p{P}\p{S}\p{M}\s\u200D]*$"#

    static func isOpenButton(_ button: JSONValue) -> Bool {
        guard button["visible"]?.boolValue == true, let name = button["name"]?.stringValue else { return false }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: namePattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// The native classifier, WebKit policy, bridge and lifetime cache consume the
/// same runtime decision. The transcript session additionally gates document
/// lifetime and native calls by the current expanded message identities.
nonisolated struct MessageRenderingPolicy: Equatable, Sendable {
    let renderCodeBlocks: Bool
    let scriptsEnabled: Bool
    var renderMarkdown = true
}

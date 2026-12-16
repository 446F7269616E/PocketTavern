import Foundation

nonisolated enum ChatQuickTool: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic, pinned, first, latest, draftNotebook, persona, readAloud, floatingWindow, variables, generationLogs
    var id: String { rawValue }

    nonisolated enum Category: CaseIterable, Identifiable {
        case navigation, chat, runtime
        var id: Self { self }

        var title: String {
            switch self {
            case .navigation: String(localized: "消息导航")
            case .chat: String(localized: "聊天工具")
            case .runtime: String(localized: "运行工具")
            }
        }
    }

    var category: Category? {
        switch self {
        case .automatic: nil
        case .pinned, .first, .latest: .navigation
        case .draftNotebook, .persona, .readAloud: .chat
        case .floatingWindow, .variables, .generationLogs: .runtime
        }
    }

    func isAvailable(generationLoggingEnabled: Bool) -> Bool {
        switch self {
        case .floatingWindow: AppEdition.allowsAuthorCode
        case .generationLogs: generationLoggingEnabled
        default: true
        }
    }

    var title: String {
        switch self {
        case .automatic: AppEdition.allowsAuthorCode ? String(localized: "自动（悬浮窗或收藏）") : String(localized: "自动")
        case .floatingWindow: String(localized: "悬浮窗")
        case .latest: String(localized: "最新消息")
        case .pinned: String(localized: "收藏消息")
        case .draftNotebook: String(localized: "草稿本")
        case .first: String(localized: "第一条消息")
        case .persona: String(localized: "更换人设卡")
        case .variables: String(localized: "运行变量")
        case .readAloud: String(localized: "朗读")
        case .generationLogs: String(localized: "生成日志")
        }
    }
    var systemImage: String {
        switch self {
        case .automatic: "sparkles"
        case .floatingWindow: "macwindow.on.rectangle"
        case .latest: "arrow.down.to.line"
        case .pinned: "star"
        case .draftNotebook: "note.text"
        case .first: "arrow.up.to.line"
        case .persona: "person.crop.circle"
        case .variables: "tablecells"
        case .readAloud: "speaker.wave.2"
        case .generationLogs: "list.bullet.rectangle"
        }
    }
}

nonisolated struct ChatToolsConfiguration: Codable, Equatable, Sendable {
    var leading: ChatQuickTool = .latest
    var trailing: ChatQuickTool = .automatic
    init() {}
    private enum CodingKeys: String, CodingKey { case leading, trailing }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        leading = ChatQuickTool(rawValue: try values.decodeIfPresent(String.self, forKey: .leading) ?? "") ?? .latest
        trailing = ChatQuickTool(rawValue: try values.decodeIfPresent(String.self, forKey: .trailing) ?? "") ?? .automatic
    }
}

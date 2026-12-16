import Foundation

enum ChatSetupStep: CaseIterable, Identifiable {
    case connection, character, preset, persona

    var id: Self { self }

    var title: String {
        switch self {
        case .connection: String(localized: "添加 API 连接")
        case .character: String(localized: "导入角色卡")
        case .preset: String(localized: "导入预设")
        case .persona: String(localized: "导入人设卡")
        }
    }

    var detail: String {
        switch self {
        case .connection: String(localized: "选择模型服务，保存聊天使用的连接。")
        case .character: String(localized: "从 PNG 或 JSON 文件添加聊天角色。")
        case .preset: String(localized: "从 JSON 文件添加提示词和生成参数。")
        case .persona: String(localized: "从文件添加你在聊天中使用的身份。")
        }
    }

    var importKind: ImportKind? {
        switch self {
        case .connection: nil
        case .character: .characters
        case .preset: .presets
        case .persona: .personas
        }
    }

    func isPresent(in state: AppState) -> Bool {
        switch self {
        case .connection: !state.profiles.isEmpty
        case .character: state.characters.contains { !FirstLaunchCharacters.isExample($0) }
        case .preset: !state.presets.isEmpty
        case .persona: !state.personas.isEmpty
        }
    }
}

struct ChatSetupProgress {
    let remaining: [ChatSetupStep]

    init(state: AppState) {
        remaining = ChatSetupStep.allCases.filter { !$0.isPresent(in: state) }
    }

    var total: Int { ChatSetupStep.allCases.count }
    var completed: Int { total - remaining.count }
    var summary: String { String(localized: "已完成 \(completed) / \(total) 项") }
}

import Foundation

enum FirstLaunchCharacters {
    static let guideAvatar = avatar(named: "StarterGuideAvatar")
    private static let codingAvatar = avatar(named: "StarterCodingAvatar")
    private static let localizedTemplates: [ImportedCharacter] = ["zh-Hans", "en"].flatMap { language -> [ImportedCharacter] in
        guard let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return [] }
        return [codingAssistant(bundle: bundle), tutorialCard(bundle: bundle),
                tutorialCard(bundle: bundle, legacyHelp: true)]
    }

    static func isExample(_ card: ImportedCharacter) -> Bool {
        card.isStarterExample ?? (matchingTemplate(for: card) != nil)
    }

    private static func matchingTemplate(for card: ImportedCharacter) -> ImportedCharacter? {
        guard card.source == .json else { return nil }
        return localizedTemplates.first { $0.name == card.name && $0.raw == card.raw }
    }

    static func makeState() -> AppState {
        let assistant = codingAssistant()
        let assistantChat = openingChat(for: assistant)
        let tutorial = tutorialCard()
        let tutorialChat = openingChat(for: tutorial)
        var state = AppState()
        state.hasInstalledStarterAvatars = true
        state.characters = [tutorial, assistant]
        state.conversations = [tutorialChat, assistantChat]
        state.selectedCharacterID = tutorial.id
        state.selectedConversationID = tutorialChat.id
        return state
    }

    static func installLegacyAvatars(in state: inout AppState) -> Bool {
        guard !state.hasInstalledStarterAvatars else { return false }
        for index in state.characters.indices {
            let card = state.characters[index]
            guard card.isStarterExample != false, card.avatarData == nil,
                  let avatar = matchingTemplate(for: card)?.avatarData else { continue }
            state.characters[index].avatarData = avatar
        }
        state.hasInstalledStarterAvatars = true
        return true
    }

    private static func avatar(named name: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func openingChat(for card: ImportedCharacter) -> Conversation {
        Conversation(characterID: card.id, title: card.name, usesDefaultTitle: false,
                     messages: [ChatMessage(role: .assistant, content: card.firstMessage)],
                     selectedGreetingID: card.greetings.first?.id)
    }

    private static func codingAssistant(bundle: Bundle = .main) -> ImportedCharacter {
        var content = CharacterCardAuthoringContent(card: CharacterCardAuthoringContent.blank())
        content.name = String(localized: "编码助手", bundle: bundle)
        content.set(["description"], to: .string(String(localized: "帮助用户读懂代码、排查报错，并提供简短的代码示例。", bundle: bundle)))
        content.set(["first_mes"], to: .string(String(localized: "你在写什么程序？可以贴一段代码或报错信息，我们一起看看。", bundle: bundle)))
        content.card.avatarData = codingAvatar
        content.card.isStarterExample = true
        return content.card
    }

    private static func tutorialCard(bundle: Bundle = .main, legacyHelp: Bool = false) -> ImportedCharacter {
        var content = CharacterCardAuthoringContent(card: CharacterCardAuthoringContent.blank())
        content.name = String(localized: "使用教程", bundle: bundle)
        let resources = String(localized: "tutorial.resources", defaultValue: """
            SillyTavern 的角色卡、预设和世界书都可以直接导入，已有的资源可以继续使用。

            点「开场白」右侧的箭头，查看导入和连接步骤。
            """, bundle: bundle)
        let setup = String(localized: "tutorial.setup", defaultValue: """
            **角色卡**　在聊天列表点「导入角色卡」，打开 PNG 或 JSON 角色卡。再点「新建聊天」，选中刚导入的角色。

            **预设**　在「预设」点右上角的加号，导入预设 JSON 文件，再点选要使用的预设。

            **API 连接**　打开「设置 → API 连接 → 添加 API 连接」。选择服务商，确认接口地址，按需填写密钥。授权后点「连接」，选好模型并保存。

            **人设卡（可选）**　想为自己设定聊天身份时，可在「设置 → 人设卡」点加号导入。
            """, bundle: bundle)
        let help: String
        if legacyHelp {
            help = String(localized: "tutorial.help", defaultValue: "想了解其他功能？打开「设置 → 关于」，在「文档」中点「帮助与支持」，查看聊天、世界书和其他功能的用法。", bundle: bundle)
        } else {
            help = String(localized: "tutorial.help.about", defaultValue: "想了解其他功能？打开「设置 → 关于 → 帮助与支持」，查看聊天、世界书和其他功能的用法。", bundle: bundle)
        }
        content.set(["first_mes"], to: .string(resources))
        content.set(["alternate_greetings"], to: .array([.string(setup), .string(help)]))

        content.card.avatarData = guideAvatar
        content.card.isStarterExample = true
        return content.card
    }
}

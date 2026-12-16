import Foundation

enum ImportKind: String, CaseIterable, Identifiable {
    case automatic, characters, presets, plugins, personas, worldBooks, themes

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: String(localized: "自动识别")
        case .characters: String(localized: "角色卡")
        case .presets: String(localized: "预设")
        case .plugins: String(localized: "插件")
        case .personas: String(localized: "人设卡")
        case .worldBooks: String(localized: "世界书")
        case .themes: String(localized: "主题")
        }
    }
    var symbol: String {
        switch self {
        case .automatic: "square.and.arrow.down"
        case .characters: "person.crop.rectangle.stack"
        case .presets: "slider.horizontal.3"
        case .plugins: "puzzlepiece.extension"
        case .personas: "person.text.rectangle"
        case .worldBooks: "book.closed"
        case .themes: "paintpalette"
        }
    }
}

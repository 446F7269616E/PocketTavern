import SwiftUI

enum AppTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case blue, teal, green, purple, pink, orange, graphite

    var id: String { rawValue }
    var title: String {
        switch self {
        case .blue: String(localized: "蓝色")
        case .teal: String(localized: "青色")
        case .green: String(localized: "绿色")
        case .purple: String(localized: "紫色")
        case .pink: String(localized: "粉色")
        case .orange: String(localized: "橙色")
        case .graphite: String(localized: "石墨")
        }
    }
    var accent: Color {
        switch self {
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .graphite: Color(uiColor: .systemGray)
        }
    }
    func userBubble(dark: Bool) -> Color {
        dark ? accent.mix(with: Color(white: 0.22), by: 0.62) : accent.mix(with: .white, by: 0.88)
    }
    static func assistantBubble(dark: Bool) -> Color {
        dark ? Color(white: 0.22) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    static func inputBackground(dark: Bool) -> Color {
        dark ? Color(white: 0.20) : Color(uiColor: .secondarySystemGroupedBackground)
    }
}

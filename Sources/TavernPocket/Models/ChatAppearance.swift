import SwiftUI

/// Portable CSS color values shared by native text and the browser bridge.
nonisolated struct ChatColor: Codable, Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(1, max(0, red)); self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue)); self.alpha = min(1, max(0, alpha))
    }

    init?(css: String) {
        let value = css.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let named = ["black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000",
                     "blue": "#0000ff", "yellow": "#ffff00", "orange": "#ffa500", "purple": "#800080",
                     "pink": "#ffc0cb", "gray": "#808080", "grey": "#808080", "teal": "#008080",
                     "cyan": "#00ffff", "magenta": "#ff00ff", "transparent": "#00000000"]
        let source = named[value] ?? value
        if source.hasPrefix("#") {
            var hex = String(source.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let bits = UInt64(hex, radix: 16) else { return nil }
            let hasAlpha = hex.count == 8
            let colorBits = hasAlpha ? bits >> 8 : bits
            self.init(red: Double((colorBits >> 16) & 255) / 255, green: Double((colorBits >> 8) & 255) / 255,
                      blue: Double(colorBits & 255) / 255, alpha: hasAlpha ? Double(bits & 255) / 255 : 1)
            return
        }
        guard (source.hasPrefix("rgb(") || source.hasPrefix("rgba(")), source.hasSuffix(")"),
              let start = source.firstIndex(of: "(") else { return nil }
        let parts = source[source.index(after: start)..<source.index(before: source.endIndex)]
            .replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "/", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 3 || parts.count == 4 else { return nil }
        func component(_ text: String, color: Bool) -> Double? {
            let percent = text.hasSuffix("%")
            guard let number = Double(percent ? String(text.dropLast()) : text), number.isFinite else { return nil }
            return number / (percent ? 100 : color ? 255 : 1)
        }
        guard let red = component(parts[0], color: true), let green = component(parts[1], color: true),
              let blue = component(parts[2], color: true),
              let alpha = parts.count == 4 ? component(parts[3], color: false) : 1 else { return nil }
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }

    private enum CodingKeys: String, CodingKey { case red, green, blue, alpha }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(red: try values.decode(Double.self, forKey: .red),
                  green: try values.decode(Double.self, forKey: .green),
                  blue: try values.decode(Double.self, forKey: .blue),
                  alpha: try values.decodeIfPresent(Double.self, forKey: .alpha) ?? 1)
    }

    var css: String { "rgba(\(Int(red * 255)),\(Int(green * 255)),\(Int(blue * 255)),\(alpha))" }
}

extension ChatColor {
    @MainActor var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    @MainActor init(color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }
}

/// Optional values are native overrides; absent fields continue inheriting the
/// imported theme. Colors and geometry never alter model prompt contents.
nonisolated struct ChatAppearance: Codable, Equatable, Sendable {
    var inheritImported: Bool? = nil
    var bodyColor: ChatColor?
    var italicColor: ChatColor?
    var boldColor: ChatColor?
    var underlineColor: ChatColor?
    var quoteColor: ChatColor?
    var userBubbleColor: ChatColor?
    var assistantBubbleColor: ChatColor?
    var backgroundColor: ChatColor?
    var inputBackgroundColor: ChatColor?
    var fontSize: Double?
    var lineSpacing: Double?
    var customCSS: String?

    var resolvedFontSize: Double { min(36, max(12, fontSize ?? 17)) }
    var resolvedLineSpacing: Double { min(16, max(0, lineSpacing ?? 3)) }

    mutating func merge(_ other: Self) {
        bodyColor = other.bodyColor ?? bodyColor; italicColor = other.italicColor ?? italicColor
        boldColor = other.boldColor ?? boldColor; underlineColor = other.underlineColor ?? underlineColor
        quoteColor = other.quoteColor ?? quoteColor; userBubbleColor = other.userBubbleColor ?? userBubbleColor
        assistantBubbleColor = other.assistantBubbleColor ?? assistantBubbleColor
        backgroundColor = other.backgroundColor ?? backgroundColor
        inputBackgroundColor = other.inputBackgroundColor ?? inputBackgroundColor
        fontSize = other.fontSize ?? fontSize; lineSpacing = other.lineSpacing ?? lineSpacing
        customCSS = other.customCSS ?? customCSS
    }

    mutating func apply(source: JSONValue) {
        let source = source["power_user"] ?? source["theme"].flatMap { $0.objectValue != nil ? $0 : nil } ?? source
        let colors: [(String, WritableKeyPath<Self, ChatColor?>)] = [
            ("main_text_color", \.bodyColor), ("italics_text_color", \.italicColor),
            ("bold_text_color", \.boldColor), ("underline_text_color", \.underlineColor),
            ("quote_text_color", \.quoteColor), ("user_mes_blur_tint_color", \.userBubbleColor),
            ("bot_mes_blur_tint_color", \.assistantBubbleColor), ("chat_tint_color", \.backgroundColor),
            ("input_background_color", \.inputBackgroundColor)
        ]
        for (name, path) in colors {
            if let css = source[name]?.stringValue, let value = ChatColor(css: css) { self[keyPath: path] = value }
        }
        if let value = source["font_scale"]?.doubleValue, value.isFinite { fontSize = min(36, max(12, value * 17)) }
        if let value = source["font_size"]?.doubleValue, value.isFinite { fontSize = min(36, max(12, value)) }
        if let value = source["line_spacing"]?.doubleValue, value.isFinite { lineSpacing = min(16, max(0, value)) }
        if let css = source["custom_css"]?.stringValue {
            customCSS = String(css.prefix(131_072))
            // Only explicit root theme variables have a native equivalent.
            // Arbitrary selector rules stay in WebKit's real CSS cascade.
            if let regex = try? NSRegularExpression(pattern: #":root\s*\{([^}]*)\}"#) {
                let bounded = customCSS ?? ""
                for match in regex.matches(in: bounded, range: NSRange(bounded.startIndex..., in: bounded)) {
                    guard let range = Range(match.range(at: 1), in: bounded) else { continue }
                    for declaration in bounded[range].split(separator: ";") {
                        let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        guard pair.count == 2, let color = ChatColor(css: pair[1]) else { continue }
                        switch pair[0] {
                        case "--SmartThemeBodyColor": bodyColor = color
                        case "--SmartThemeEmColor": italicColor = color
                        case "--SmartThemeQuoteColor": quoteColor = color
                        case "--SmartThemeUnderlineColor": underlineColor = color
                        default: break
                        }
                    }
                }
            }
        }
    }
}

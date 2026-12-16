import SwiftUI

nonisolated struct ChatAppearanceCacheKey: Equatable {
    let settingsDate: Date?
    let presetID: UUID?
    let presetDate: Date?
    let theme: JSONValue?
    let overrides: ChatAppearance?
}

/// Reuse only serialized presentation values. The store owns this cache; it
/// never retains a document, browser, runtime snapshot or author state.
@MainActor final class ChatAppearanceSerializationCache {
    private struct Input: Equatable {
        let appearance: ChatAppearance
        // Resolve the fallback before comparing inputs. System accent colors
        // can resolve differently when the current appearance traits change.
        let quoteColor: ChatColor
    }

    private var input: Input?
    private var serializedValue: JSONValue = .object([:])
    private var serializedJSON: String?

    func value(appearance: ChatAppearance, quoteColor: ChatColor) -> JSONValue {
        update(appearance: appearance, quoteColor: quoteColor)
        return serializedValue
    }

    func compactJSON(appearance: ChatAppearance, quoteColor: ChatColor) -> String {
        update(appearance: appearance, quoteColor: quoteColor)
        if let serializedJSON { return serializedJSON }
        let encoded = serializedValue.helperCompactJSON
        serializedJSON = encoded
        return encoded
    }

    func reset() {
        input = nil
        serializedValue = .object([:])
        serializedJSON = nil
    }

    private func update(appearance value: ChatAppearance, quoteColor: ChatColor) {
        let next = Input(appearance: value, quoteColor: quoteColor)
        guard input != next else { return }
        let colors: [(String, ChatColor?)] = [
            ("main_text_color", value.bodyColor), ("italics_text_color", value.italicColor),
            ("bold_text_color", value.boldColor), ("underline_text_color", value.underlineColor),
            ("quote_text_color", quoteColor),
            ("user_mes_blur_tint_color", value.userBubbleColor), ("bot_mes_blur_tint_color", value.assistantBubbleColor),
            ("chat_tint_color", value.backgroundColor), ("input_background_color", value.inputBackgroundColor)
        ]
        var raw = Dictionary(uniqueKeysWithValues: colors.map { ($0.0, $0.1.map { JSONValue.string($0.css) } ?? .null) })
        raw["font_scale"] = .number(value.resolvedFontSize / 17)
        raw["font_size"] = .number(value.resolvedFontSize)
        raw["line_spacing"] = .number(value.resolvedLineSpacing)
        raw["custom_css"] = .string(value.customCSS ?? "")
        input = next
        serializedValue = .object(raw)
        serializedJSON = nil
    }
}

extension AppStore {
    var chatAppearance: ChatAppearance {
        let preset = selectedPreset
        let key = ChatAppearanceCacheKey(settingsDate: state.importedSettings?.importedAt, presetID: preset?.id,
                                         presetDate: preset?.importedAt, theme: state.importedTheme, overrides: state.chatAppearance)
        if let cached = resolvedAppearanceCache, cached.key == key { return cached.value }
        var result = ChatAppearance()
        if state.chatAppearance?.inheritImported != false {
            if let raw = state.importedSettings?.raw { result.apply(source: raw) }
            if let raw = preset?.raw {
                for value in [raw["theme"], raw["power_user"], raw["extensions"]?["theme"], raw["extensions"]?["tavern_helper"]?["theme"]].compactMap({ $0 }) {
                    result.apply(source: value)
                }
            }
            if let raw = state.importedTheme { result.apply(source: raw) }
        }
        if let overrides = state.chatAppearance { result.merge(overrides) }
        resolvedAppearanceCache = (key, result)
        return result
    }

    func setChatAppearance(_ value: ChatAppearance) {
        guard !isRecovering else { return }
        state.chatAppearance = value
        invalidateMessagePresentation()
        persist()
    }

    func setChatBackground(_ value: ChatBackgroundSettings?) {
        guard !isRecovering else { return }
        let oldID = state.chatBackground?.imageID
        state.chatBackground = value
        persist()
        if let oldID, oldID != value?.imageID {
            Task { try? await ChatBackgroundStore.shared.remove(oldID) }
        }
    }

    var chatAppearanceValue: JSONValue {
        let value = chatAppearance
        return chatAppearanceSerializationCache.value(appearance: value,
            quoteColor: value.quoteColor ?? ChatColor(color: theme.accent))
    }

    var chatAppearanceCompactJSON: String {
        let value = chatAppearance
        return chatAppearanceSerializationCache.compactJSON(appearance: value,
            quoteColor: value.quoteColor ?? ChatColor(color: theme.accent))
    }

    /// Only known presentation fields may be written by scripts. Credentials,
    /// model configuration and arbitrary native properties are never exposed.
    func applyChatAppearance(_ patch: JSONValue) throws {
        guard let fields = patch.objectValue else { throw HelperBridgeError.unavailable(String(localized: "主题设置必须为对象。")) }
        guard !fields.isEmpty else { return }
        let colors: [String: WritableKeyPath<ChatAppearance, ChatColor?>] = [
            "main_text_color": \.bodyColor, "italics_text_color": \.italicColor, "bold_text_color": \.boldColor,
            "underline_text_color": \.underlineColor, "quote_text_color": \.quoteColor,
            "user_mes_blur_tint_color": \.userBubbleColor, "bot_mes_blur_tint_color": \.assistantBubbleColor,
            "chat_tint_color": \.backgroundColor, "input_background_color": \.inputBackgroundColor
        ]
        var value = state.chatAppearance ?? ChatAppearance()
        for (name, raw) in fields {
            if let path = colors[name] {
                if raw == .null { value[keyPath: path] = nil }
                else if let source = raw.stringValue, let color = ChatColor(css: source) { value[keyPath: path] = color }
                else { throw HelperBridgeError.unavailable(String(localized: "无法解析主题颜色：\(name)。支持十六进制、rgb/rgba 和常用颜色名。")) }
            } else {
                switch name {
                case "font_scale", "font_size", "line_spacing":
                    if name == "font_scale", fields["font_size"] != nil { continue }
                    guard let number = raw.doubleValue, number.isFinite else { throw HelperBridgeError.unavailable(String(localized: "主题尺寸必须为有效数字。")) }
                    if name == "line_spacing" { value.lineSpacing = min(16, max(0, number)) }
                    else { value.fontSize = min(36, max(12, number * (name == "font_scale" ? 17 : 1))) }
                case "custom_css":
                    guard let css = raw.stringValue, css.utf8.count <= 524_288 else { throw HelperBridgeError.unavailable(String(localized: "自定义 CSS 必须为不超过 512 KB 的文字。")) }
                    value.customCSS = css
                    var fromCSS = ChatAppearance()
                    fromCSS.apply(source: .object(["custom_css": .string(css)]))
                    value.merge(fromCSS)
                default: throw HelperBridgeError.unavailable(String(localized: "尚未适配的主题字段：\(name)"))
                }
            }
        }
        guard state.chatAppearance != value else { return }
        let previous = state.chatAppearance
        state.chatAppearance = value
        do { try persistContentEdits() }
        catch {
            state.chatAppearance = previous
            let message = String(localized: "保存脚本修改失败：\(error.localizedDescription)")
            statusMessage = message
            throw HelperBridgeError.unavailable(message)
        }
        invalidateMessagePresentation()
    }
}

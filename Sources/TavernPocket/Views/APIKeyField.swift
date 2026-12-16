import SwiftUI

/// API tokens are app data, not login passwords. Keep password-entry traits
/// out of this field so editing and saving don't opt into Password AutoFill.
struct APIKeyField: View {
    let title: String
    @Binding var text: String
    var masked = false
    var showsClearButton = false

    var body: some View {
        HStack(spacing: 8) {
            if masked && !text.isEmpty {
                Text(verbatim: "••••••••••••")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(title)
                    .accessibilityValue(String(localized: "密钥已隐藏"))
            } else {
                TextField(title, text: $text)
                    .textContentType(nil)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            if showsClearButton && !text.isEmpty {
                Button(String(localized: "清除密钥"), systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)
            }
        }
        .privacySensitive()
    }
}

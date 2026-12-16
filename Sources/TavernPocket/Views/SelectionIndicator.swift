import SwiftUI

/// A noninteractive selection mark; the surrounding button owns its touch target.
struct SelectionIndicator: View {
    @Environment(AppStore.self) private var store
    let isSelected: Bool
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 17

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(store.theme.accent)
            .opacity(isSelected ? 1 : 0)
            .frame(width: max(20, symbolSize), height: max(20, symbolSize))
            .accessibilityHidden(true)
            .transaction { transaction in transaction.animation = nil }
    }
}

/// Selection stays beside the item title, leaving trailing actions visually
/// independent. Unselected rows keep the same text alignment.
struct SelectionRowLabel<Content: View>: View {
    let isSelected: Bool
    private let content: Content

    init(isSelected: Bool, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            SelectionIndicator(isSelected: isSelected)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The primary area chooses an item; the named secondary button edits it.
/// Accessibility text sizes use a second line so neither target gets squeezed.
struct EditableSelectionRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let isSelected: Bool
    let select: () -> Void
    let edit: () -> Void
    let deleteTitle: String
    let delete: () -> Void
    private let content: Content

    init(
        title: String,
        isSelected: Bool,
        select: @escaping () -> Void,
        edit: @escaping () -> Void,
        deleteTitle: String = String(localized: "删除"),
        delete: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isSelected = isSelected
        self.select = select
        self.edit = edit
        self.deleteTitle = deleteTitle
        self.delete = delete
        self.content = content()
    }

    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
    }

    var body: some View {
        layout {
            Button(action: select) {
                SelectionRowLabel(isSelected: isSelected) { content }
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isSelected ? String(localized: "当前使用") : String(localized: "未选用"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(String(localized: "设为当前使用的条目"))

            Button(action: edit) {
                Text(String(localized: "编辑"))
                    .font(.body)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "编辑 \(title)"))
            .accessibilityHint(String(localized: "打开编辑页面，不切换当前选择"))
        }
        .swipeActions { deleteAction }
        .contextMenu {
            Button(String(localized: "编辑"), systemImage: "pencil", action: edit)
            deleteAction
        }
    }

    private var deleteAction: some View {
        Button(deleteTitle, systemImage: "trash", role: .destructive, action: delete)
    }
}

/// Native menus reserve their own image column, so unselected choices need no
/// placeholder SF Symbol or custom row geometry.
struct SelectionMenuLabel: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        if isSelected { Label(title, systemImage: "checkmark") }
        else { Text(title) }
    }
}

private struct SelectionRowHighlight: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension View {
    func selectionRowHighlight(isSelected: Bool) -> some View {
        modifier(SelectionRowHighlight(isSelected: isSelected))
    }
}

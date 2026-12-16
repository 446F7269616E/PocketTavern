import SwiftUI

struct RegexManagementView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID?
    @State private var selectedContent: ItemContent?

    var body: some View {
        let currentGroups = store.regexRuleGroups(characterID: characterID)
        NavigationStack {
            List {
                if currentGroups.isEmpty {
                    LibraryEmptyStateView(title: String(localized: "当前角色卡和预设没有正则"), systemImage: "text.magnifyingglass")
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(currentGroups) { group in
                        Section {
                            ForEach(group.rules) { rule in
                                HStack(spacing: 12) {
                                    Button {
                                        selectedContent = store.itemContent(.regex(ruleID: rule.id, characterID: characterID), title: rule.name)
                                    } label: {
                                        Text(rule.name).foregroundStyle(Color.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityHint(String(localized: "查看正则内容"))
                                    Toggle(rule.name, isOn: Binding(
                                        get: { rule.enabled },
                                        set: { store.setRegexEnabled(rule.id, enabled: $0) }
                                    )).labelsHidden()
                                        .accessibilityHint(String(localized: "切换此正则的运行状态"))
                                }
                                .frame(minHeight: 44)
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.name)
                                if let status = group.status {
                                    Text(status).font(.caption).foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(String(localized: "正则管理"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } } }
        }
        .sheet(item: $selectedContent) { ItemContentSheet(item: $0) }
    }
}

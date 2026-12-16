import SwiftUI

struct ChatToolsSettingsView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        Form {
            Section {
                toolPicker(String(localized: "左侧"), path: \.leading, fallback: .latest)
                toolPicker(String(localized: "右侧"), path: \.trailing, fallback: .automatic)
            } header: {
                Text(String(localized: "顶部快捷工具"))
            }
        }
        .navigationTitle(String(localized: "聊天快捷工具"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toolPicker(_ title: String, path: WritableKeyPath<ChatToolsConfiguration, ChatQuickTool>,
                            fallback: ChatQuickTool) -> some View {
        let selection = Binding(get: {
            let tool = store.chatTools[keyPath: path]
            return tool.isAvailable(generationLoggingEnabled: store.isGenerationLoggingEnabled) ? tool : fallback
        }, set: { tool in
            guard tool.isAvailable(generationLoggingEnabled: store.isGenerationLoggingEnabled) else { return }
            var settings = store.chatTools
            settings[keyPath: path] = tool
            store.setChatTools(settings)
        })
        return NavigationLink {
            ChatToolSelectionList(selection: selection)
                .navigationTitle(title)
        } label: {
            LabeledContent(title, value: selection.wrappedValue.title)
        }
    }
}

private struct ChatToolSelectionList: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: ChatQuickTool

    var body: some View {
        List {
            Section { option(.automatic) }
            ChatToolSections { option($0) }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ tool: ChatQuickTool) -> some View {
        Button {
            if selection != tool { selection = tool }
            dismiss()
        } label: {
            SelectionRowLabel(isSelected: selection == tool) {
                Label(tool.title, systemImage: tool.systemImage)
            }
        }
        .buttonStyle(.plain)
        .selectionRowHighlight(isSelected: selection == tool)
    }
}

struct ChatToolSections<Row: View>: View {
    @Environment(AppStore.self) private var store
    @ViewBuilder let row: (ChatQuickTool) -> Row

    var body: some View {
        let available = ChatQuickTool.allCases.filter { $0.isAvailable(generationLoggingEnabled: store.isGenerationLoggingEnabled) }
        ForEach(ChatQuickTool.Category.allCases) { category in
            let tools = available.filter { $0.category == category }
            if !tools.isEmpty {
                Section(category.title) {
                    ForEach(tools) { tool in row(tool) }
                }
            }
        }
    }
}

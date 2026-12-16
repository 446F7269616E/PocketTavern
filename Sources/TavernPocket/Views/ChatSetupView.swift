import SwiftUI

struct ChatSetupView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var isAddingConnection = false
    @State private var isPickingFiles = false
    @State private var importKind: ImportKind = .characters

    var body: some View {
        let progress = ChatSetupProgress(state: store.state)
        NavigationStack {
            Form {
                Section {
                    ForEach(ChatSetupStep.allCases) { step in
                        stepButton(step, completed: !progress.remaining.contains(step))
                    }
                } header: {
                    ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                        Text(progress.summary)
                    }
                    .textCase(nil)
                    .padding(.bottom, 6)
                }
            }
            .navigationTitle(String(localized: "聊天入门"))
            .toolbar {
                if progress.remaining.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "完成")) { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "暂时跳过")) { dismiss() }
                    }
                }
            }
            .modifier(ResourceFileImporter(isPresented: $isPickingFiles, kind: importKind))
            .sheet(isPresented: $isAddingConnection) { APIProfileEditor() }
            .modifier(AppStatusAlert(isActive: !isAddingConnection && !isPickingFiles))
        }
        .presentationDragIndicator(.visible)
    }

    private func stepButton(_ step: ChatSetupStep, completed: Bool) -> some View {
        Button {
            if let kind = step.importKind {
                importKind = kind
                isPickingFiles = true
            } else {
                isAddingConnection = true
            }
        } label: {
            Label {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.title).foregroundStyle(.primary)
                        Text(step.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: completed ? "checkmark.circle.fill" : "plus.circle")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            } icon: {
                Image(systemName: step.importKind?.symbol ?? "network")
                    .foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isRecovering)
        .accessibilityValue(completed ? String(localized: "已完成") : String(localized: "未添加"))
    }
}

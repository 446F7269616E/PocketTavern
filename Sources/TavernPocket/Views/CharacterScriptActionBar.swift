import SwiftUI

/// Script controls share the composer's content margins and adapt independently
/// from the input state, so typing never rebuilds the script action catalogue.
struct ChatScriptActionBar: View {
    @Environment(AppStore.self) private var store
    private static let inlineLimit = 2
    let conversationID: UUID

    private var execution: ScriptActionExecutionController {
        .shared(store: store, context: .init(conversationID: conversationID))
    }

    var body: some View {
        let entries = store.composerScriptActions(conversationID: conversationID)
        let execution = self.execution
        let overflow = entries.dropFirst(Self.inlineLimit)
        VStack(spacing: 8) {
            if !entries.isEmpty {
                HStack(spacing: 8) {
                    ForEach(entries.prefix(Self.inlineLimit)) { action in
                        actionButton(action, execution: execution, compact: entries.count > 1)
                    }
                    if !overflow.isEmpty {
                        Menu {
                            ForEach(overflow) { action in
                                Button {
                                    _ = execution.perform(scriptID: action.scriptID, name: action.name)
                                } label: {
                                    Text(verbatim: action.name)
                                    Text(verbatim: action.scriptName)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 22)
                        }
                        .menuOrder(.fixed)
                        .menuIndicator(.hidden)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(execution.isRunning)
                        .accessibilityLabel(String(localized: "更多"))
                        .accessibilityValue(Text(verbatim: String(overflow.count)))
                    }
                }
                .chatCapsuleControls()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "脚本按钮"))
            }
            ScriptActionFeedbackView(execution: execution)
        }
    }

    private func actionButton(_ action: ComposerScriptAction, execution: ScriptActionExecutionController, compact: Bool) -> some View {
        Button { _ = execution.perform(scriptID: action.scriptID, name: action.name) } label: {
            HStack(spacing: 6) {
                if execution.isRunning(scriptID: action.scriptID, name: action.name) {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                }
                Text(verbatim: action.name)
                    .lineLimit(compact ? 1 : nil)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .disabled(execution.isRunning)
        .accessibilityLabel(String(localized: "\(action.scriptName)，\(action.name)"))
    }
}

/// Reuse beneath a native script menu as well as the chat action strip. Each
/// mounted surface receives only results that finish during its own lifetime.
struct ScriptActionFeedbackView: View {
    let execution: ScriptActionExecutionController
    @State private var surfaceID = UUID()
    @State private var boundExecution: ScriptActionExecutionController?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let name = execution.runningName {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(String(localized: "正在执行…")).fontWeight(.medium)
                }
                Text(name).foregroundStyle(.secondary)
            } else if let feedback = execution.feedback(for: surfaceID) {
                Label(feedback.title, systemImage: symbol(for: feedback))
                    .fontWeight(.medium)
                    .foregroundStyle(feedback.outcome == .failed ? Color.red : feedback.outcome == .warning ? Color.orange : Color.secondary)
                Text(feedback.name).foregroundStyle(.secondary)
                if let summary = feedback.variableSummary { Text(summary).foregroundStyle(.secondary) }
                ForEach(Array(feedback.details.enumerated()), id: \.offset) { _, detail in
                    Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onAppear { bindExecution() }
        .onChange(of: ObjectIdentifier(execution)) { bindExecution() }
        .onDisappear { boundExecution?.detach(surfaceID); boundExecution = nil }
    }

    private func bindExecution() {
        guard boundExecution !== execution else { return }
        boundExecution?.detach(surfaceID)
        boundExecution = execution
        execution.attach(surfaceID)
    }

    private func symbol(for feedback: ScriptActionFeedback) -> String {
        switch feedback.outcome {
        case .completed: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .failed: "exclamationmark.circle"
        case .noHandler: "questionmark.circle"
        }
    }
}

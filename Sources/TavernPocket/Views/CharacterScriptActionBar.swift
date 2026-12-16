import SwiftUI

/// Script controls share the composer's content margins and adapt independently
/// from the input state, so typing never rebuilds the script action catalogue.
struct CharacterScriptActionBar: View {
    @Environment(AppStore.self) private var store
    let conversationID: UUID
    let characterID: UUID

    private var execution: ScriptActionExecutionController {
        .shared(store: store, context: .init(conversationID: conversationID))
    }

    private struct Action: Identifiable {
        let id: String
        let scriptID: String
        let scriptName: String
        let name: String
    }

    private var actions: [Action] {
        guard store.runtimeConfiguration.enabled, store.runtimeConfiguration.runScripts else { return [] }
        let controls = HelperScriptControls.shared(store: store)
        return store.activeCharacterScripts(conversationID: conversationID, characterID: characterID).flatMap { script in
            guard script.raw["button"]?["enabled"]?.boolValue != false
                || controls.hasButtonOverride(scriptID: script.id, conversationID: conversationID) else { return [Action]() }
            return controls.buttons(for: script, conversationID: conversationID).enumerated().compactMap { index, button in
                guard button["visible"]?.boolValue == true, let name = button["name"]?.stringValue,
                      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return Action(id: "\(script.id):\(index)", scriptID: script.id, scriptName: script.name, name: name)
            }
        }
    }

    var body: some View {
        let entries = actions
        let execution = self.execution
        VStack(spacing: 8) {
            if !entries.isEmpty {
                FullWidthCapsuleLayout(spacing: 8) {
                    ForEach(entries) { action in
                        Button { _ = execution.perform(scriptID: action.scriptID, name: action.name) } label: {
                            HStack(spacing: 6) {
                                if execution.isRunning(scriptID: action.scriptID, name: action.name) {
                                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                                }
                                Text(action.name)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .buttonStyle(CompactScriptButtonStyle(tint: store.theme.accent))
                        .disabled(execution.isRunning)
                        .accessibilityLabel(String(localized: "\(action.scriptName)，\(action.name)"))
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "角色脚本操作"))
            }
            ScriptActionFeedbackView(execution: execution)
        }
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

/// The visible capsule stays compact while the label's hit area remains 44 pt.
private struct CompactScriptButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(tint.opacity(configuration.isPressed ? 0.2 : 0.1), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Each row fills its proposed width, including a partially filled last row.
/// Labels and Dynamic Type determine capacity; every button in a row is equal.
private struct FullWidthCapsuleLayout: Layout {
    let spacing: CGFloat

    private struct Row {
        let range: Range<Int>
        let width: CGFloat
        let height: CGFloat
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        guard !subviews.isEmpty else { return [] }
        let idealWidth = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 96
        let minimumWidth = max(96, min(width, idealWidth))
        let capacity = max(1, min(subviews.count, Int((width + spacing) / (minimumWidth + spacing))))
        var remainingRows = Int(ceil(Double(subviews.count) / Double(capacity)))
        var start = 0
        var result: [Row] = []
        while start < subviews.count {
            let count = Int(ceil(Double(subviews.count - start) / Double(remainingRows)))
            let itemWidth = max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
            let range = start..<(start + count)
            let height = range.map { subviews[$0].sizeThatFits(.init(width: itemWidth, height: nil)).height }.max() ?? 44
            result.append(Row(range: range, width: itemWidth, height: height))
            start += count
            remainingRows -= 1
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let proposed = proposal.width ?? idealWidth
        let width = proposed.isFinite ? max(0, proposed) : idealWidth
        let rows = rows(width: width, subviews: subviews)
        return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            for (column, index) in row.range.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (row.width + spacing), y: y),
                                      proposal: .init(width: row.width, height: row.height))
            }
            y += row.height + spacing
        }
    }
}

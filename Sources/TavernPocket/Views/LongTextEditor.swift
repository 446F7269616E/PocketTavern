import SwiftUI
import UIKit

@MainActor @Observable final class LongTextDraft: NSObject, UITextViewDelegate {
    private let initial: String
    private let validate: ((NSString) -> Bool)?
    private(set) var canSave: Bool

    @ObservationIgnored fileprivate lazy var textView: UITextView = {
        let view = UITextView(usingTextLayoutManager: true)
        view.text = initial
        view.selectedRange = NSRange(location: 0, length: 0)
        view.delegate = self
        return view
    }()

    init(_ initial: String, validate: ((NSString) -> Bool)? = nil) {
        self.initial = initial
        self.validate = validate
        canSave = validate?(initial as NSString) ?? true
    }

    static func nonblank(_ initial: String, changedFrom original: String?, characterLimit: Int? = nil) -> LongTextDraft {
        let baseline = original.map { $0 as NSString }
        let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted
        return LongTextDraft(initial) { current in
            guard current.rangeOfCharacter(from: nonWhitespace).location != NSNotFound else { return false }
            if let baseline, current.length == baseline.length, current.isEqual(baseline) { return false }
            if let characterLimit, current.length > characterLimit {
                return (current as String).count <= characterLimit
            }
            return true
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard let validate else { return }
        let valid = validate(textView.textStorage.mutableString)
        if valid != canSave { canSave = valid }
    }

    func committedText() -> String {
        if textView.markedTextRange != nil { textView.unmarkText() }
        return textView.text ?? ""
    }
}

struct LongTextEditor: UIViewRepresentable {
    let draft: LongTextDraft
    var style: UIFont.TextStyle = .body
    var monospaced = false
    var literalInput = false

    func makeUIView(context: Context) -> UITextView {
        let view = draft.textView
        let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: view.traitCollection)
        if monospaced, let descriptor = font.fontDescriptor.withDesign(.monospaced) {
            view.font = UIFont(descriptor: descriptor, size: 0)
        } else {
            view.font = font
        }
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.isScrollEnabled = true
        if literalInput {
            view.autocapitalizationType = .none
            view.autocorrectionType = .no
            view.smartQuotesType = .no
            view.smartDashesType = .no
            view.spellCheckingType = .no
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.isEditable != context.environment.isEnabled {
            view.isEditable = context.environment.isEnabled
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
}

struct LongTextFormField: View {
    let title: Text
    @Binding var text: String
    var monospaced = false
    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    title
                    if !text.isEmpty {
                        Text(verbatim: String(text.prefix(160)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Image(systemName: "pencil").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .sheet(isPresented: $isEditing) {
            LongTextFieldSheet(title: title, initial: text, monospaced: monospaced) { text = $0 }
        }
    }
}

private struct LongTextFieldSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: Text
    let monospaced: Bool
    let apply: (String) -> Void
    @State private var draft: LongTextDraft

    init(title: Text, initial: String, monospaced: Bool, apply: @escaping (String) -> Void) {
        self.title = title
        self.monospaced = monospaced
        self.apply = apply
        _draft = State(initialValue: LongTextDraft(initial))
    }

    var body: some View {
        NavigationStack {
            LongTextEditor(draft: draft, monospaced: monospaced, literalInput: monospaced)
                .accessibilityLabel(title)
                .padding(.horizontal, 12)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "取消")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "完成")) {
                            apply(draft.committedText())
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.large])
        .presentationContentInteraction(.scrolls)
    }
}

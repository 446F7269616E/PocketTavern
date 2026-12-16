import SwiftUI
import PhotosUI

struct ThemeSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingImport = false
    @State private var resetConfirmation = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var photoLoadID: UUID?
    @State private var photoError: String?
    @State private var backgroundBlur = 8.0

    var body: some View {
        Form {
            Section(String(localized: "外观")) {
                Picker(String(localized: "主题色"), selection: Binding(get: { store.theme }, set: { store.selectTheme($0) })) {
                    ForEach(AppTheme.allCases) { theme in
                        Label(theme.title, systemImage: "circle.fill").foregroundStyle(theme.accent).tag(theme)
                    }
                }
                .pickerStyle(.navigationLink)
                Button(String(localized: "导入主题"), systemImage: "square.and.arrow.down") { showingImport = true }
            }
            Section(String(localized: "文字颜色")) {
                colorRow(String(localized: "正文"), path: \.bodyColor, fallback: .primary)
                colorRow(String(localized: "引号文字"), path: \.quoteColor, fallback: store.theme.accent)
                colorRow(String(localized: "斜体"), path: \.italicColor, fallback: .primary)
                colorRow(String(localized: "粗体"), path: \.boldColor, fallback: .primary)
                colorRow(String(localized: "下划线"), path: \.underlineColor, fallback: .primary)
            }
            Section(String(localized: "聊天背景")) {
                let photoActionTitle = store.state.chatBackground == nil ? String(localized: "从相册选择背景图片") : String(localized: "更换背景图片")
                colorRow(String(localized: "聊天背景"), path: \.backgroundColor, fallback: Color(.systemGroupedBackground))
                PhotosPicker(selection: $selectedPhoto, matching: .images, preferredItemEncoding: .compatible) {
                    Label(photoActionTitle, systemImage: "photo")
                }
                if isLoadingPhoto { ProgressView(String(localized: "正在处理所选图片…")) }
                if store.state.chatBackground != nil {
                    ChatBackgroundView()
                        .frame(height: 145)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent(String(localized: "图片模糊度"), value: "\(Int(backgroundBlur))")
                        Slider(value: $backgroundBlur, in: 0...30, step: 1, onEditingChanged: { editing in
                            guard !editing, var value = store.state.chatBackground else { return }
                            value.blur = backgroundBlur
                            store.setChatBackground(value)
                        })
                        .accessibilityLabel(String(localized: "背景图片模糊度"))
                    }
                    Button(String(localized: "将背景图片移到回收站"), systemImage: "trash", role: .destructive) {
                        selectedPhoto = nil
                        store.recycleChatBackground()
                    }
                }
                colorRow(String(localized: "你的消息"), path: \.userBubbleColor, fallback: store.theme.userBubble(dark: colorScheme == .dark))
                colorRow(String(localized: "角色消息"), path: \.assistantBubbleColor, fallback: AppTheme.assistantBubble(dark: colorScheme == .dark))
                colorRow(String(localized: "输入框"), path: \.inputBackgroundColor, fallback: AppTheme.inputBackground(dark: colorScheme == .dark))
            }
            Section(String(localized: "文字大小")) {
                Stepper(value: Binding(get: { store.chatAppearance.resolvedFontSize }, set: { value in update { $0.fontSize = value } }), in: 12...36) {
                    LabeledContent(String(localized: "字号"), value: "\(Int(store.chatAppearance.resolvedFontSize))")
                }
                Stepper(value: Binding(get: { store.chatAppearance.resolvedLineSpacing }, set: { value in update { $0.lineSpacing = value } }), in: 0...16) {
                    LabeledContent(String(localized: "额外行距"), value: "\(Int(store.chatAppearance.resolvedLineSpacing))")
                }
            }
            Section(String(localized: "预览")) {
                let value = store.chatAppearance
                let markdown = (try? AttributedString(markdown: String(localized: "普通文字，**粗体**与*斜体*。\n“这是引号中的文字。”"))) ?? AttributedString(String(localized: "“这是引号中的文字。”"))
                Text(ChatTextStyler.style(markdown, appearance: value, accent: store.theme.accent))
                    .font(.system(size: value.resolvedFontSize))
                    .lineSpacing(value.resolvedLineSpacing)
                    .padding(.vertical, 8)
            }
            Section {
                Button(String(localized: "恢复默认主题"), role: .destructive) { resetConfirmation = true }
            }
        }
        .navigationTitle(String(localized: "主题设置"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingImport) { ImportView(initialKind: .themes) }
        .onAppear { backgroundBlur = store.state.chatBackground?.resolvedBlur ?? 8 }
        .task(id: selectedPhoto) { await importSelectedPhoto() }
        .alert(String(localized: "背景图片"), isPresented: Binding(get: { photoError != nil }, set: { if !$0 { photoError = nil } })) {
            Button(String(localized: "好"), role: .cancel) { photoError = nil }
        } message: { Text(photoError ?? "") }
        .confirmationDialog(String(localized: "恢复默认主题？"), isPresented: $resetConfirmation, titleVisibility: .visible) {
            Button(String(localized: "恢复默认主题"), role: .destructive) {
                selectedPhoto = nil
                store.selectTheme(.blue)
                store.setChatAppearance(ChatAppearance(inheritImported: false))
                store.setChatBackground(nil)
            }
        }
    }

    private func importSelectedPhoto() async {
        guard let selectedPhoto else { return }
        let operationID = UUID()
        photoLoadID = operationID
        let recoveryID = store.recoveryRevision
        isLoadingPhoto = true
        defer {
            if photoLoadID == operationID { isLoadingPhoto = false; photoLoadID = nil }
        }
        var importedID: UUID?
        do {
            guard let data = try await selectedPhoto.loadTransferable(type: Data.self) else { throw ChatBackgroundError.invalidImage }
            try Task.checkCancellation()
            let id = try await ChatBackgroundStore.shared.importImage(data)
            importedID = id
            guard !Task.isCancelled, photoLoadID == operationID, !store.isRecovering, store.recoveryRevision == recoveryID else {
                try? await ChatBackgroundStore.shared.remove(id)
                return
            }
            store.setChatBackground(ChatBackgroundSettings(imageID: id, blur: backgroundBlur))
        } catch {
            if let importedID { try? await ChatBackgroundStore.shared.remove(importedID) }
            if !Task.isCancelled, !(error is CancellationError) { photoError = error.localizedDescription }
        }
    }

    private func colorRow(_ title: String, path: WritableKeyPath<ChatAppearance, ChatColor?>, fallback: Color) -> some View {
        ColorPicker(title, selection: Binding(
            get: { store.chatAppearance[keyPath: path]?.color ?? fallback },
            set: { color in update { $0[keyPath: path] = ChatColor(color: color) } }
        ), supportsOpacity: true)
        .swipeActions {
            Button(String(localized: "恢复"), systemImage: "arrow.counterclockwise") { update { $0[keyPath: path] = nil } }
        }
    }

    private func update(_ change: (inout ChatAppearance) -> Void) {
        var value = store.state.chatAppearance ?? ChatAppearance()
        change(&value)
        store.setChatAppearance(value)
    }
}

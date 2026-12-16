import SwiftUI

struct ChatSpeechPlaybackView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let conversationID: UUID
    @State private var session = SpeechPlaybackSession()
    @State private var selectedMessageID: UUID?
    @State private var plainText = ""
    @State private var isExtracting = false
    @State private var extractionID = UUID()
    @State private var inputError: String?
    @State private var startTask: Task<Void, Never>?

    private var conversation: Conversation? { store.state.conversations.first { $0.id == conversationID } }
    private var messages: [ChatMessage] { conversation?.messages.filter { $0.role == .assistant && !$0.content.isEmpty } ?? [] }
    private var selectedMessage: ChatMessage? { messages.first { $0.id == selectedMessageID } ?? messages.last }
    private var source: SpeechReadingSource? {
        selectedMessage.map { .init(messageID: $0.id, variantID: $0.activeVariantID, text: $0.content) }
    }
    private var isBusy: Bool { session.isPreparing || session.isSpeaking || session.isPaused }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let message = selectedMessage {
                        Picker(String(localized: "回复"), selection: Binding(get: { selectedMessageID ?? message.id }, set: { selectedMessageID = $0 })) {
                            ForEach(Array(messages.enumerated()), id: \.element.id) { index, item in
                                Text(String(localized: "回复 \(index + 1) · \(item.createdAt.formatted(date: .omitted, time: .shortened))")).tag(item.id)
                            }
                        }
                    } else {
                        Text(String(localized: "暂无已保存的角色回复")).foregroundStyle(.secondary)
                    }
                    if isExtracting { ProgressView(String(localized: "正在准备正文…")) }
                    else if !plainText.isEmpty {
                        Text(String(plainText.prefix(1_200)))
                            .font(.subheadline).textSelection(.enabled)
                        if plainText.count > 1_200 { Text(String(localized: "预览前 1200 字，将朗读完整正文。")).font(.caption).foregroundStyle(.secondary) }
                    } else if selectedMessage != nil {
                        Text(String(localized: "该回复没有可朗读的正文。")).foregroundStyle(.secondary)
                    }
                } header: { Text(String(localized: "朗读内容")) } footer: { Text(String(localized: "默认选择最新已保存的角色回复，只准备正文，不附带思考过程或其他聊天历史。")) }
                Section {
                    LabeledContent(String(localized: "朗读方式"), value: store.speechPlaybackConfiguration.mode.title)
                    if store.speechPlaybackConfiguration.mode == .customAPI {
                        Text(String(localized: "播放时会将所选正文发送到 \(URL(string: store.speechPlaybackConfiguration.endpoint)?.host ?? String(localized: "已配置接口"))。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 20) {
                        if session.isPreparing {
                            ProgressView(String(localized: "准备语音…"))
                        } else if session.isPaused {
                            Button(String(localized: "继续"), systemImage: "play.fill") { session.resume() }
                        } else if session.isSpeaking {
                            Button(String(localized: "暂停"), systemImage: "pause.fill") { session.pause() }
                        } else {
                            Button(String(localized: "开始朗读"), systemImage: "speaker.wave.2.fill") { beginPlayback() }
                                .disabled(plainText.isEmpty || isExtracting || store.isRecovering)
                        }
                        if isBusy {
                            Spacer()
                            Button(String(localized: "停止"), systemImage: "stop.fill", role: .destructive) { stopPlayback() }
                        }
                    }
                    .buttonStyle(.borderless)
                    if let status = session.statusText { Text(status).font(.caption).foregroundStyle(.secondary) }
                    if let error = inputError ?? session.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                } footer: { Text(String(localized: "播放的是合成声音。系统模式在本机处理；切换聊天、离开本页或应用进入后台会停止播放。")) }
            }
            .navigationTitle(String(localized: "朗读"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { NavigationLink(String(localized: "设置")) { SpeechPlaybackSettingsView().onAppear { stopPlayback() } } }
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "完成")) { dismiss() } }
            }
        }
        .task(id: source) {
            stopPlayback(); inputError = nil; plainText = ""
            let id = UUID(); extractionID = id
            guard let source else { isExtracting = false; return }
            isExtracting = true
            let text = await Task.detached(priority: .userInitiated) { SpeechTextContent.plainText(from: source.text) }.value
            guard !Task.isCancelled, extractionID == id else { return }
            plainText = text; isExtracting = false
        }
        .onChange(of: store.state.selectedConversationID) { _, id in
            if id != conversationID { stopPlayback(); dismiss() }
        }
        .onChange(of: store.speechPlaybackConfiguration) { stopPlayback() }
        .onChange(of: store.isRecovering) { if store.isRecovering { stopPlayback(); dismiss() } }
        .onChange(of: scenePhase) { if scenePhase != .active { stopPlayback() } }
        .onDisappear { stopPlayback() }
    }

    private func beginPlayback() {
        guard store.state.selectedConversationID == conversationID, !store.isRecovering else { return }
        let configuration = store.speechPlaybackConfiguration, text = plainText
        do {
            let key = configuration.mode == .customAPI ? try store.speechPlaybackAPIKey() : ""
            inputError = nil
            startTask?.cancel()
            startTask = Task {
                guard !Task.isCancelled else { return }
                await session.start(text: text, configuration: configuration, apiKey: key)
            }
        } catch { inputError = error.localizedDescription }
    }

    private func stopPlayback() {
        startTask?.cancel(); startTask = nil
        session.stop()
    }
}

nonisolated private struct SpeechReadingSource: Hashable {
    let messageID: UUID
    let variantID: UUID
    let text: String
}

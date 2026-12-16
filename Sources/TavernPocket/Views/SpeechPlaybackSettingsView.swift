import SwiftUI
import AVFoundation

struct SpeechPlaybackSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var configuration = SpeechPlaybackConfiguration()
    @State private var apiKey = ""
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var saved = false
    @State private var previewText = ""
    @State private var preview = SpeechPlaybackSession()
    @State private var previewTask: Task<Void, Never>?
    @State private var previewID = UUID()
    @State private var isStartingPreview = false
    @State private var showsPreviewResult = false

    private var isPreviewing: Bool { isStartingPreview || preview.isPreparing || preview.isSpeaking || preview.isPaused }
    private var previewCharacterCount: Int { SpeechPlaybackConfiguration.inputCharacterCount(previewText) }
    private var exceedsInputLimit: Bool { previewCharacterCount > SpeechPlaybackConfiguration.maximumInputCharacterCount }
    private var hasRequiredConfiguration: Bool {
        configuration.mode == .system || (try? configuration.validatedEndpoint()) != nil
    }
    private var canSave: Bool { !store.isRecovering && !isPreviewing && hasRequiredConfiguration }
    private var canPreview: Bool {
        !store.isRecovering && !isPreviewing && hasRequiredConfiguration && !exceedsInputLimit
            && !previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "朗读方式"), selection: $configuration.mode) {
                    ForEach(SpeechPlaybackMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
            }
            if configuration.mode == .system { systemSection }
            else {
                serviceSection
                synthesisSection
                ExternalServiceConsentSection(url: try? configuration.validatedEndpoint(), purpose: .speech)
            }
            previewSection
            if let error = errorMessage ?? (showsPreviewResult ? preview.errorMessage : nil) {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle(String(localized: "文字转语音"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saved ? String(localized: "已保存") : String(localized: "保存")) { save() }
                    .disabled(saved || !canSave)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            configuration = store.speechPlaybackConfiguration
            voices = SpeechPlaybackSession.systemVoices
            do { apiKey = try store.speechPlaybackAPIKey() }
            catch { errorMessage = error.localizedDescription }
        }
        .onChange(of: configuration) { saved = false; stopPreview() }
        .onChange(of: apiKey) { saved = false; stopPreview() }
        .onChange(of: previewText) { stopPreview() }
        .onChange(of: store.isRecovering) {
            if store.isRecovering { stopPreview() }
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { stopPreview() }
        }
        .onDisappear { stopPreview() }
    }

    private var systemSection: some View {
        Section(String(localized: "系统语音")) {
            Picker(String(localized: "音色"), selection: $configuration.systemVoiceIdentifier) {
                Text(String(localized: "跟随系统语言")).tag("")
                ForEach(voices, id: \.identifier) { voice in
                    Text("\(voice.name) · \(voice.language)").tag(voice.identifier)
                }
                if !configuration.systemVoiceIdentifier.isEmpty,
                   !voices.contains(where: { $0.identifier == configuration.systemVoiceIdentifier }) {
                    Text(String(localized: "已保存的音色不可用")).tag(configuration.systemVoiceIdentifier)
                }
            }
            Slider(value: $configuration.systemRate, in: 0.25...0.65, step: 0.05) {
                Text(String(localized: "语速"))
            } minimumValueLabel: {
                Text(String(localized: "慢"))
            } maximumValueLabel: {
                Text(String(localized: "快"))
            }
            .accessibilityLabel(String(localized: "系统朗读语速"))
        }
    }

    private var serviceSection: some View {
        Section(String(localized: "合成接口")) {
            field(String(localized: "合成地址"), text: $configuration.endpoint,
                  prompt: String(localized: "HTTPS 根地址或 audio/speech 端点"))
                .keyboardType(.URL)
            APIKeyField(title: String(localized: "API Key（可选）"), text: $apiKey)
            Button(String(localized: "清除密钥"), role: .destructive) { apiKey = "" }
                .disabled(apiKey.isEmpty)
        }
    }

    private var synthesisSection: some View {
        Section(String(localized: "合成参数")) {
            field(String(localized: "模型 ID"), text: $configuration.model,
                  prompt: String(localized: "必填，服务提供的模型 ID"))
            field(String(localized: "音色"), text: $configuration.voice,
                  prompt: String(localized: "必填，服务提供的音色名称"))
            LabeledContent(String(localized: "音频格式"), value: "MP3")
            Stepper(value: $configuration.speed, in: 0.25...4, step: 0.05) {
                LabeledContent(String(localized: "语速"), value: configuration.speed.formatted(.number.precision(.fractionLength(2))) + "×")
            }
            .accessibilityHint(String(localized: "0.25 至 4.00 倍速"))
        }
    }

    private var previewSection: some View {
        Section(String(localized: "试听")) {
            TextField(String(localized: "输入要试听的文字"), text: $previewText, axis: .vertical)
                .lineLimit(3...6)
            Text(String(localized: "\(previewCharacterCount) / \(SpeechPlaybackConfiguration.maximumInputCharacterCount) 字符"))
                .font(.caption)
                .foregroundStyle(exceedsInputLimit ? Color.red : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            if exceedsInputLimit {
                Text(SpeechPlaybackConfigurationError.inputTooLong.localizedDescription)
                    .font(.footnote).foregroundStyle(.red)
            }
            if isPreviewing {
                if isStartingPreview || preview.isPreparing {
                    ProgressView(configuration.mode == .customAPI ? String(localized: "正在合成…") : String(localized: "正在准备…"))
                } else if preview.isPaused {
                    Text(String(localized: "已暂停")).foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "正在播放…")).foregroundStyle(.secondary)
                }
                HStack {
                    if preview.isSpeaking {
                        Button(String(localized: "暂停"), systemImage: "pause.fill") { preview.pause() }
                    } else if preview.isPaused {
                        Button(String(localized: "继续"), systemImage: "play.fill") { preview.resume() }
                    }
                    Spacer()
                    Button(String(localized: "停止"), systemImage: "stop.fill") { stopPreview() }
                }
            } else {
                Button(configuration.mode == .customAPI ? String(localized: "合成并试听") : String(localized: "试听"),
                       systemImage: "play.fill") { startPreview() }
                    .disabled(!canPreview)
                if showsPreviewResult, let status = preview.statusText { Text(status).foregroundStyle(.secondary) }
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline)
            TextField(title, text: text, prompt: Text(prompt))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }

    private func startPreview() {
        guard canPreview else { return }
        errorMessage = nil
        let id = UUID(), text = previewText, configuration = configuration, key = apiKey
        previewID = id
        isStartingPreview = true
        showsPreviewResult = true
        previewTask = Task {
            guard !Task.isCancelled, previewID == id else { return }
            await preview.start(text: text, configuration: configuration, apiKey: key, treatsTextAsPlainText: true)
            guard !Task.isCancelled, previewID == id else { return }
            isStartingPreview = false
            previewTask = nil
        }
    }

    private func stopPreview() {
        previewID = UUID()
        previewTask?.cancel()
        previewTask = nil
        isStartingPreview = false
        showsPreviewResult = false
        preview.stop()
    }

    private func save() {
        guard canSave else { return }
        do {
            try store.saveSpeechPlaybackConfiguration(configuration, apiKey: apiKey)
            errorMessage = nil
            saved = true
        } catch {
            saved = false
            errorMessage = error.localizedDescription
        }
    }
}

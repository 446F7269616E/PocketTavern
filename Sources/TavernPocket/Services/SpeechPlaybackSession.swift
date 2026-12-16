import Foundation
import Observation
@preconcurrency import AVFoundation

nonisolated enum SpeechPlaybackError: LocalizedError {
    case emptyText, textTooLong, noSystemVoice, playbackFailed
    var errorDescription: String? {
        switch self {
        case .emptyText: String(localized: "这条回复没有可朗读的正文。")
        case .textTooLong: String(localized: "正文包含过长的单个字符，无法安全分段朗读。")
        case .noSystemVoice: String(localized: "设备没有可用的系统音色，请先在系统设置中下载音色。")
        case .playbackFailed: String(localized: "无法播放合成语音，请检查接口返回的音频格式。")
        }
    }
}

/// Page-owned playback. Text/audio/key remain in memory and every stop cancels
/// the request plus its pending continuation before releasing the audio player.
@MainActor @Observable final class SpeechPlaybackSession {
    private(set) var isPreparing = false
    private(set) var isSpeaking = false
    private(set) var isPaused = false
    private(set) var statusText: String?
    private(set) var errorMessage: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var completion: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored private var activeSpeechID: ObjectIdentifier?
    @ObservationIgnored private var activePlayerID: ObjectIdentifier?
    @ObservationIgnored private var ownsAudioSession = false
    @ObservationIgnored private let observations = SpeechPlaybackObservations()
    @ObservationIgnored private lazy var delegate = SpeechPlaybackDelegate(session: self)

    static var systemVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.identifier.hasPrefix("com.apple.") && !$0.voiceTraits.contains(.isPersonalVoice)
        }.sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    init() {
        synthesizer.usesApplicationAudioSession = false
        observations.add(AVAudioSession.interruptionNotification) { [weak self] event in
            guard (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in self?.stop() }
        }
        observations.add(AVAudioSession.routeChangeNotification) { [weak self] event in
            guard (event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    func start(text: String, configuration: SpeechPlaybackConfiguration, apiKey: String,
               treatsTextAsPlainText: Bool = false) async {
        guard !Task.isCancelled else { return }
        stop()
        errorMessage = nil
        do {
            try configuration.validateSystemSettings()
            if configuration.mode == .customAPI { _ = try configuration.validatedEndpoint() }
            let voice = configuration.mode == .system ? try systemVoice(configuration.systemVoiceIdentifier) : nil
            let id = UUID()
            operationID = id
            isPreparing = true
            synthesizer.delegate = delegate
            playbackTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let segments: [String]
                    if treatsTextAsPlainText {
                        try SpeechPlaybackConfiguration.validateInput(text)
                        segments = [text]
                    } else {
                        let preparation = Task.detached(priority: .userInitiated) { try SpeechTextContent.segments(text) }
                        segments = try await withTaskCancellationHandler {
                            try await preparation.value
                        } onCancel: { preparation.cancel() }
                    }
                    try Task.checkCancellation()
                    guard self.operationID == id else { return }
                    guard !segments.isEmpty else { throw SpeechPlaybackError.emptyText }
                    for (index, segment) in segments.enumerated() {
                        try Task.checkCancellation()
                        guard self.operationID == id else { return }
                        self.statusText = String(localized: "第 \(index + 1) / \(segments.count) 段")
                        self.isPreparing = true
                        if let voice {
                            try await self.speak(segment, voice: voice, rate: configuration.systemRate)
                        } else {
                            let data = try await SpeechSynthesisClient.synthesize(text: segment, configuration: configuration, apiKey: apiKey)
                            try Task.checkCancellation()
                            guard self.operationID == id else { return }
                            try await self.play(data)
                        }
                    }
                    guard self.operationID == id else { return }
                    self.finish()
                    self.statusText = String(localized: "朗读完成")
                } catch {
                    guard self.operationID == id else { return }
                    self.finish()
                    if !(error is CancellationError) { self.errorMessage = error.localizedDescription }
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func pause() {
        guard isSpeaking else { return }
        if let player { player.pause() }
        else if !synthesizer.pauseSpeaking(at: .immediate) { return }
        isSpeaking = false; isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        let resumed = player?.play() ?? synthesizer.continueSpeaking()
        guard resumed else { settle(throwing: SpeechPlaybackError.playbackFailed); return }
        isPaused = false; isSpeaking = true
    }

    func stop() {
        operationID = nil
        playbackTask?.cancel(); playbackTask = nil
        settle(throwing: CancellationError())
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
        releaseAudioSession()
        isPreparing = false; isSpeaking = false; isPaused = false
        statusText = nil
    }

    private func finish() {
        operationID = nil; playbackTask = nil
        player?.stop(); player = nil
        releaseAudioSession()
        isPreparing = false; isSpeaking = false; isPaused = false
    }

    private func releaseAudioSession() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func systemVoice(_ identifier: String) throws -> AVSpeechSynthesisVoice {
        let voices = Self.systemVoices
        if !identifier.isEmpty {
            guard let voice = voices.first(where: { $0.identifier == identifier }) else { throw SpeechPlaybackError.noSystemVoice }
            return voice
        }
        let preferred = Locale.preferredLanguages.first ?? "zh-CN"
        let language = preferred.split(separator: "-").first.map(String.init) ?? "zh"
        guard let voice = voices.first(where: { $0.language == preferred })
            ?? voices.first(where: { $0.language.hasPrefix(language + "-") }) ?? voices.first else { throw SpeechPlaybackError.noSystemVoice }
        return voice
    }

    private func speak(_ text: String, voice: AVSpeechSynthesisVoice, rate: Double) async throws {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice; utterance.rate = Float(rate)
        activeSpeechID = ObjectIdentifier(utterance)
        isPreparing = false; isSpeaking = true
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            synthesizer.speak(utterance)
        }
        isSpeaking = false
    }

    private func play(_ data: Data) async throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try audio.setActive(true)
        ownsAudioSession = true
        let player = try AVAudioPlayer(data: data)
        self.player = player; player.delegate = delegate
        activePlayerID = ObjectIdentifier(player)
        guard player.prepareToPlay() else { throw SpeechPlaybackError.playbackFailed }
        isPreparing = false; isSpeaking = true
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            if !player.play() { settle(throwing: SpeechPlaybackError.playbackFailed) }
        }
        isSpeaking = false
    }

    fileprivate func speechEnded(_ id: ObjectIdentifier, cancelled: Bool) {
        guard activeSpeechID == id else { return }
        settle(throwing: cancelled ? CancellationError() : nil)
    }

    fileprivate func audioEnded(_ id: ObjectIdentifier, succeeded: Bool) {
        guard activePlayerID == id else { return }
        settle(throwing: succeeded ? nil : SpeechPlaybackError.playbackFailed)
    }

    private func settle(throwing error: Error?) {
        let pending = completion
        completion = nil; activeSpeechID = nil; activePlayerID = nil
        if let error { pending?.resume(throwing: error) }
        else { pending?.resume() }
    }
}

nonisolated private final class SpeechPlaybackDelegate: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate, @unchecked Sendable {
    private weak var session: SpeechPlaybackSession?
    init(session: SpeechPlaybackSession) { self.session = session }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let reference = SpeechPlaybackObjectReference(object: utterance)
        Task { @MainActor [weak session] in session?.speechEnded(reference.id, cancelled: false) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let reference = SpeechPlaybackObjectReference(object: utterance)
        Task { @MainActor [weak session] in session?.speechEnded(reference.id, cancelled: true) }
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let reference = SpeechPlaybackObjectReference(object: player)
        Task { @MainActor [weak session] in session?.audioEnded(reference.id, succeeded: flag) }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let reference = SpeechPlaybackObjectReference(object: player)
        Task { @MainActor [weak session] in session?.audioEnded(reference.id, succeeded: false) }
    }
}

/// Retain callback identity until the MainActor handles it. Only identity is
/// read; retaining prevents an old callback's address being reused by new audio.
nonisolated private struct SpeechPlaybackObjectReference: @unchecked Sendable {
    let object: AnyObject
    var id: ObjectIdentifier { ObjectIdentifier(object) }
}

nonisolated private final class SpeechPlaybackObservations {
    private var tokens: [NSObjectProtocol] = []
    func add(_ name: Notification.Name, callback: @escaping @Sendable (Notification) -> Void) {
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil, using: callback))
    }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

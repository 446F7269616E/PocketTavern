import Foundation

/// Long thinking gaps use an isolated session instead of the shared session's
/// short defaults. Network/service failures still surface without a duplicate request.
nonisolated private enum ChatGenerationTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15 * 60
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: ServiceRecipientRedirectPolicy(), delegateQueue: nil)
    }()
}

extension APIClient {
    /// A single native request with selectable SSE or JSON response. Cumulative
    /// snapshots also retain partial text if a service ignores stream:false.
    nonisolated func stream(
        profile: APIProfile,
        apiKey: String,
        messages: [APIChatMessage],
        generation: GenerationParameters?,
        streaming: Bool = true,
        receivedText: GenerationReceivedText = GenerationReceivedText(),
        log: ChatGenerationLog? = nil
    ) -> AsyncThrowingStream<APIStreamUpdate, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // Byte framing and JSON parsing have one ordered lifetime outside
            // the caller's actor, including callers on the UI's MainActor.
            let task = Task.detached(priority: .userInitiated) {
                let publisher = APIStreamPublisher(continuation: continuation, receivedText: receivedText)
                do {
                    try Task.checkCancellation()
                    let request = try generationRequest(profile: profile, apiKey: apiKey, messages: messages, generation: generation, streaming: streaming)
                    if let body = request.httpBody {
                        log?.record(.request, content: APIErrorRedaction.removingCredentials(
                            from: String(decoding: body, as: UTF8.self), request: request))
                    }
                    let recipient = try ModelServiceRecipient(profile: profile)
                    try await receiveStream(request: request, recipient: recipient, publisher: publisher, log: log)
                } catch {
                    let failure: Error = Task.isCancelled || (error as? URLError)?.code == .cancelled ? CancellationError() : error
                    await publisher.fail(failure)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// Bound the initial wait independently of the long idle allowance needed
    /// after thinking/answer text begins. Keepalive comments are not model text.
    nonisolated private func receiveStream(request: URLRequest, recipient: ModelServiceRecipient, publisher: APIStreamPublisher,
                                         log: ChatGenerationLog?) async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await receiveResponse(request: request, recipient: recipient, publisher: publisher, log: log)
                return true
            }
            group.addTask {
                try await Task.sleep(for: .seconds(120))
                guard await publisher.hasReceivedContent else { throw APIStreamingError.firstContentTimeout }
                return false
            }
            while let finished = try await group.next() {
                if finished { group.cancelAll(); return }
            }
        }
    }

    nonisolated private func receiveResponse(request: URLRequest, recipient: ModelServiceRecipient, publisher: APIStreamPublisher,
                                         log: ChatGenerationLog?) async throws {
        let delegate = try await ModelServiceConsent.shared.transportDelegate(for: request.url, recipient: recipient)
        try Task.checkCancellation()
        let (bytes, response) = try await ChatGenerationTransport.session.bytes(for: request, delegate: delegate)
        let provider = recipient.provider
        defer { bytes.task.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
            var evidence = log?.isRecording == true ? Data() : nil
            func captureByte(_ byte: UInt8) {
                guard let count = evidence?.count else { return }
                if count.isMultiple(of: 4_096), log?.isRecording != true {
                    evidence = nil
                } else {
                    evidence?.append(byte)
                }
            }
            func recordBody() {
                guard let payload = evidence else { return }
                evidence = nil
                log?.record(.response, name: "HTTP \(http.statusCode)",
                            content: APIErrorRedaction.removingCredentials(from: String(decoding: payload, as: UTF8.self), request: request))
            }
            defer { recordBody() }
            if !(200..<300).contains(http.statusCode) {
                var errorBody = Data()
                for try await byte in bytes {
                    if errorBody.count.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    if errorBody.count >= 64 * 1_024 { break }
                    errorBody.append(byte)
                    captureByte(byte)
                }
                try Task.checkCancellation()
                throw responseError(data: errorBody, status: http.statusCode, request: request)
            }
            var decoder = APIStreamDecoder(provider: provider, request: request, contentType: http.value(forHTTPHeaderField: "Content-Type"))
            var bytesSinceCheck = 0
            for try await byte in bytes {
                // URLSession is cancelled directly by onCancel. Bound the work
                // on already buffered bytes and check every decoded fragment.
                bytesSinceCheck += 1
                if bytesSinceCheck == 1_024 {
                    try Task.checkCancellation()
                    bytesSinceCheck = 0
                }
                captureByte(byte)
                guard let fragment = try decoder.consume(byte) else { continue }
                try Task.checkCancellation()
                bytesSinceCheck = 0
                if fragment.isComplete || fragment.failure != nil {
                    recordBody()
                    try await publisher.finish(with: fragment)
                    return
                }
                await publisher.append(text: fragment.text, reasoning: fragment.reasoning, responseModel: fragment.responseModel)
            }
            try Task.checkCancellation()
            let fragment = try decoder.finish()
            recordBody()
            try await publisher.finish(with: fragment)
        } onCancel: {
            bytes.task.cancel()
        }
    }

    nonisolated func responseSnapshot(data: Data, provider: APIProvider, request: URLRequest) throws -> APIStreamUpdate {
        let fragment = try APIStreamParser(provider: provider, request: request).response(JSONValue.decode(data: data))
        if let failure = fragment.failure { throw failure }
        return APIStreamUpdate(text: fragment.text, reasoning: fragment.reasoning, isComplete: true, responseModel: fragment.responseModel)
    }
}

/// This actor serializes immediate publication of complete received snapshots.
/// The newest-only stream may coalesce consumer work without dropping accepted
/// text: each snapshot and the shared raw buffer include every prior fragment.
private actor APIStreamPublisher {
    private let continuation: AsyncThrowingStream<APIStreamUpdate, Error>.Continuation
    private let receivedText: GenerationReceivedText
    private var receivedLength = 0
    private var latestResponseModel: String?
    var hasReceivedContent: Bool { receivedLength > 0 }
    private var dirty = false
    private var stopped = false

    init(continuation: AsyncThrowingStream<APIStreamUpdate, Error>.Continuation, receivedText: GenerationReceivedText) {
        self.continuation = continuation
        self.receivedText = receivedText
    }

    func append(text fragment: String, reasoning thought: String, responseModel: String?) {
        guard !stopped, !fragment.isEmpty || !thought.isEmpty || responseModel.map({ $0 != latestResponseModel }) == true else { return }
        guard let appended = receivedText.append(text: fragment, reasoning: thought, responseModel: responseModel) else { return }
        if let responseModel { latestResponseModel = responseModel }
        receivedLength = appended.length
        dirty = true
        emit(isComplete: false)
    }

    /// A completed JSON fallback is one final reply, never a synthetic progress
    /// update. Terminal stream fragments use the same atomic handoff so their
    /// last text is retained before the consumer freezes the shared raw buffer.
    func finish(with fragment: APIStreamFragment) throws {
        guard !stopped else { return }
        if !fragment.text.isEmpty || !fragment.reasoning.isEmpty || fragment.responseModel != nil,
           let appended = receivedText.append(text: fragment.text, reasoning: fragment.reasoning, responseModel: fragment.responseModel) {
            receivedLength = appended.length
            dirty = true
        }
        // Keep the pending publication until success or failure settles it.
        // A provider can attach its last delta to a length/filter/tool finish;
        // fail(_:) must publish that accepted tail before closing the stream.
        if let failure = fragment.failure { throw failure }
        guard fragment.isComplete else { throw APIStreamingError.interrupted }
        try complete()
    }

    private func complete() throws {
        guard !stopped else { return }
        guard receivedLength > 0 else { throw APIClientError.emptyResponse }
        stopped = true
        emit(isComplete: true)
        continuation.finish()
    }

    func fail(_ error: Error) {
        guard !stopped else { return }
        stopped = true
        if dirty { emit(isComplete: false) }
        continuation.finish(throwing: error)
    }

    private func emit(isComplete: Bool) {
        dirty = false
        continuation.yield(receivedText.snapshot(isComplete: isComplete))
    }
}

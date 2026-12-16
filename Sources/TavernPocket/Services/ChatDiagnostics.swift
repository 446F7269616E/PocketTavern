import OSLog

/// Structural diagnostics only: never log prompts, source text, URLs or keys.
/// Console/Instruments can correlate native turn transitions with WebKit loads.
nonisolated enum ChatDiagnostics {
    private static let logger = Logger(subsystem: "com.digitalair.tavernpocket", category: "Chat")
    static func record(_ event: String, count: Int = 0) {
        #if DEBUG
        logger.debug("\(event, privacy: .public) count=\(count)")
        #endif
    }
}

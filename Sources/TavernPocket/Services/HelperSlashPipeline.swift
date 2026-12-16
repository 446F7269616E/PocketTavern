import Foundation

nonisolated struct HelperSlashPipeline {
    struct Command {
        let name: String
        let options: [String: String]
        let argument: String
    }
    let commands: [Command]

    private struct Cursor {
        let source: String
        var index: String.Index

        init(_ source: String) { self.source = source; index = source.startIndex }
        var current: Character? { index < source.endIndex ? source[index] : nil }
        mutating func advance() { index = source.index(after: index) }
        mutating func skipSpaces() { while current?.isWhitespace == true { advance() } }
        mutating func word() -> String {
            let start = index
            while let character = current, !character.isWhitespace { advance() }
            return String(source[start..<index])
        }
    }

    init(_ source: String) throws {
        guard source.utf8.count <= 1_048_576 else { throw Self.error(String(localized: "Slash 命令过长。")) }
        var cursor = Cursor(source), beginning = source.startIndex, quoted = false
        var segments: [String] = []
        while let character = cursor.current {
            let position = cursor.index
            cursor.advance()
            switch character {
            case "\\":
                if cursor.current != nil { cursor.advance() }
            case "\"": quoted.toggle()
            case "|" where !quoted:
                segments.append(String(source[beginning..<position]))
                beginning = cursor.index
                guard segments.count < 64 else { throw Self.error(String(localized: "一次最多执行 64 个管道命令。")) }
            default: break
            }
        }
        guard !quoted else { throw Self.error(String(localized: "Slash 命令的引号没有闭合。")) }
        segments.append(String(source[beginning...]))
        commands = try segments.map(Self.command)
    }

    private static func command(_ source: String) throws -> Command {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("/"), !value.hasPrefix("/:"), !value.contains("{:") else {
            throw error(String(localized: "管道中的每一项必须是受支持的 Slash 命令；尚不支持闭包。"))
        }
        var cursor = Cursor(value)
        cursor.advance()
        cursor.skipSpaces()
        let name = cursor.word().lowercased()
        guard !name.isEmpty else { throw error(String(localized: "Slash 命令名称不能为空。")) }
        cursor.skipSpaces()
        var options: [String: String] = [:]
        while let option = namedOption(&cursor) {
            guard options[option.key] == nil else { throw error(String(localized: "Slash 命令参数不能重复：\(option.key)")) }
            options[option.key] = text(option.value, removeQuotes: true)
        }
        return Command(name: name, options: options, argument: String(value[cursor.index...]))
    }

    private static func namedOption(_ cursor: inout Cursor) -> (key: String, value: String)? {
        var candidate = cursor
        let start = candidate.index
        guard let first = candidate.current, first == "_" || first.isASCII && first.isLetter else { return nil }
        candidate.advance()
        while let character = candidate.current,
              character == "_" || character.isASCII && (character.isLetter || character.isNumber) { candidate.advance() }
        guard candidate.current == "=" else { return nil }
        let key = String(candidate.source[start..<candidate.index]).lowercased()
        candidate.advance()
        guard candidate.current != nil, candidate.current?.isWhitespace == false else { return nil }
        let valueStart = candidate.index
        if candidate.current == "\"" {
            candidate.advance()
            while let character = candidate.current {
                candidate.advance()
                if character == "\\", candidate.current != nil { candidate.advance(); continue }
                if character == "\"" { break }
            }
            if candidate.current?.isWhitespace == false {
                candidate.index = valueStart
                _ = candidate.word()
            }
        } else { _ = candidate.word() }
        let value = String(candidate.source[valueStart..<candidate.index])
        candidate.skipSpaces()
        cursor = candidate
        return (key, value)
    }

    static func text(_ source: String, removeQuotes: Bool) -> String {
        let quoted = removeQuotes && source.count >= 2 && source.first == "\"" && source.last == "\""
        let input = quoted ? String(source.dropFirst().dropLast()) : source
        var cursor = Cursor(input), output = ""
        while let character = cursor.current {
            cursor.advance()
            if character == "\\", let escaped = cursor.current, ["|", "\\", "\""].contains(escaped) {
                output.append(escaped)
                cursor.advance()
            } else { output.append(character) }
        }
        return output
    }

    static func messageRange(_ source: String) -> (begin: Int, end: Int)? {
        var cursor = Cursor(source)
        func integer(_ cursor: inout Cursor) -> Int? {
            let start = cursor.index
            if cursor.current == "-" { cursor.advance() }
            let digits = cursor.index
            while let character = cursor.current, character >= "0", character <= "9" { cursor.advance() }
            guard cursor.index != digits else { return nil }
            return Int(cursor.source[start..<cursor.index])
        }
        guard let begin = integer(&cursor) else { return nil }
        if cursor.current == nil { return (begin, begin) }
        guard cursor.current == "-" else { return nil }
        cursor.advance()
        guard let end = integer(&cursor), cursor.current == nil else { return nil }
        return (begin, end)
    }

    static func error(_ message: String) -> HelperBridgeError { .unavailable(message) }
}

extension AppStore {
    /// /send appends one user turn; /trigger starts generation from that history.
    /// /setinput only touches the isolated composer and cannot invalidate HTML.
    func executeHelperSlash(_ source: String, context: HelperRuntimeContext, onAccepted: (() -> Void)? = nil) async throws -> String {
        let pipeline = try HelperSlashPipeline(source)
        var didAccept = false
        let accept = {
            guard !didAccept else { return }
            didAccept = true
            onAccepted?()
        }
        var pipe = ""
        for command in pipeline.commands {
            try Task.checkCancellation()
            guard !isRecovering, let chat = state.conversations.first(where: { $0.id == context.conversationID }) else {
                throw HelperSlashPipeline.error(String(localized: "原会话已关闭或正在恢复数据。"))
            }
            if let messageID = context.messageID {
                guard let message = chat.messages.first(where: { $0.id == messageID }),
                      context.messageVariantID == nil || message.activeVariantID == context.messageVariantID else {
                    throw HelperSlashPipeline.error(String(localized: "原消息或回复版本已变化，不能执行旧页面的命令。"))
                }
            }
            let raw = command.argument.replacingOccurrences(of: "{{pipe}}", with: pipe)
            switch command.name {
            case "setinput":
                try requireHelperComposer(context.conversationID)
                guard command.options.isEmpty else { throw HelperSlashPipeline.error(String(localized: "/setinput 不支持命名参数。")) }
                pipe = HelperSlashPipeline.text(raw, removeQuotes: true)
                chatComposer.setDraft(pipe)
            case "send":
                guard !isGenerating(conversationID: chat.id) else { throw HelperSlashPipeline.error(String(localized: "生成过程中不能再次追加发送。")) }
                guard Set(command.options.keys).isSubset(of: ["at", "return", "raw"]),
                      ["none", "text"].contains(command.options["return"] ?? "none"),
                      command.options["raw"] == nil || ["true", "false"].contains(command.options["raw"]!) else {
                    throw HelperSlashPipeline.error(String(localized: "/send 当前支持 at、return=none/text、raw=true/false。"))
                }
                let text = HelperSlashPipeline.text(raw, removeQuotes: command.options["raw"] == "false")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw HelperSlashPipeline.error(String(localized: "/send 需要消息内容。")) }
                var index = chat.messages.count
                if let at = command.options["at"] {
                    guard let offset = Int(at) else { throw HelperSlashPipeline.error(String(localized: "/send at 需要整数。")) }
                    index = at.hasPrefix("-") ? chat.messages.count + offset : offset
                    guard (0...chat.messages.count).contains(index) else { throw HelperSlashPipeline.error(String(localized: "/send 插入位置越界。")) }
                }
                let content = sourceRegexText(text, placement: 3, conversation: chat, lastMessageID: chat.messages.count)
                mutateConversation(id: chat.id) { $0.messages.insert(ChatMessage(role: .user, content: content), at: index) }
                accept()
                dispatchPluginEvent("MESSAGE_SENT", conversationID: chat.id, messageIndices: [index])
                dispatchPluginEvent("USER_MESSAGE_RENDERED", conversationID: chat.id, messageIndices: [index])
                persist()
                pipe = command.options["return"] == "text" ? content : ""
            case "trigger":
                try requireHelperComposer(context.conversationID)
                guard command.argument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      Set(command.options.keys).isSubset(of: ["await"]),
                      command.options["await"] == nil || ["true", "false"].contains(command.options["await"]!) else {
                    throw HelperSlashPipeline.error(String(localized: "/trigger 当前支持 await=true/false；不支持群组目标。"))
                }
                guard !isGenerating(conversationID: chat.id) else {
                    throw HelperSlashPipeline.error(String(localized: "当前已有生成请求。"))
                }
                if let failure = generationConnectionFailure(conversationID: chat.id) {
                    throw HelperSlashPipeline.error(failure)
                }
                chatComposer.setFocused(false)
                await generateReply(to: "", conversationID: chat.id, appendingUserMessage: false,
                                    waitForCompletion: command.options["await"] == "true", onAccepted: accept)
                pipe = ""
            default:
                let options = command.options.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                let argument = HelperSlashPipeline.text(raw, removeQuotes: false)
                pipe = try runSlash("/" + command.name + " " + [options, argument].filter { !$0.isEmpty }.joined(separator: " "), conversationID: chat.id)
                persist()
            }
        }
        if !pipeline.commands.contains(where: { $0.name == "send" || $0.name == "trigger" }) { accept() }
        return pipe
    }

    private func requireHelperComposer(_ conversationID: UUID) throws {
        guard state.selectedConversationID == conversationID, chatComposer.activeConversationID == conversationID else {
            throw HelperSlashPipeline.error(String(localized: "原生输入框已切换或关闭。"))
        }
    }
}

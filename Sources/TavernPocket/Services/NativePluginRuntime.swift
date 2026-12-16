import Foundation
@preconcurrency import JavaScriptCore

/// Persistent contexts for synchronous, native-compatible extensions. No DOM or network bridge.
@MainActor final class NativePluginRuntime {
    private var sessions: [UUID: ExtensionSession] = [:]

    func reset(_ id: UUID) { sessions.removeValue(forKey: id) }
    func resetAll() { sessions.removeAll() }
    func removeConversation(_ id: UUID) { sessions = sessions.filter { $0.value.conversationID != id } }

    func invoke(plugin: InstalledPlugin, event: String?, command: String?, conversation: Conversation, character: ImportedCharacter?, userName: String) -> (PluginRuntimeResult, [String: JSONValue]) {
        #if POCKET_TAVERN_APP_STORE
        return (PluginRuntimeResult(messages: conversation.messages, variables: conversation.variables), plugin.settings)
        #else
        var result = PluginRuntimeResult(messages: conversation.messages, variables: conversation.variables)
        guard let source = plugin.moduleSource else { return (result, plugin.settings) }
        let session: ExtensionSession
        if let saved = sessions[plugin.id], saved.conversationID == conversation.id { session = saved }
        else {
            guard let created = ExtensionSession(conversationID: conversation.id) else {
                result.error = String(localized: "无法创建插件 JavaScript 环境。")
                return (result, plugin.settings)
            }
            session = created
            sessions[plugin.id] = created
        }
        let input = makeContext(plugin: plugin, conversation: conversation, character: character, userName: userName)
        session.context.setObject(input.prettyPrintedString(), forKeyedSubscript: "__tpInput" as NSString)
        session.context.exception = nil
        session.context.evaluateScript("__tpSync(JSON.parse(__tpInput)); __tpLogs = []; __tpError = null;")
        if !session.initialized {
            session.context.evaluateScript(source, withSourceURL: URL(string: plugin.repositoryURL ?? "tavern-pocket://plugin"))
            if session.context.exception == nil {
                session.context.evaluateScript("__tpActivate();")
                session.initialized = true
            }
        }
        if session.context.exception == nil {
            if let command {
                session.context.setObject(command, forKeyedSubscript: "__tpCommand" as NSString)
                session.context.evaluateScript("__tpHandled = __tpRunCommand(__tpCommand);")
            } else if let event {
                session.context.setObject(event, forKeyedSubscript: "__tpEvent" as NSString)
                session.context.evaluateScript("__tpHandled = __tpDispatch(__tpEvent, __tpState.chat.length - 1);")
            }
        }
        result.error = session.context.exception?.toString() ?? session.context.objectForKeyedSubscript("__tpError")?.toString().flatMap { $0 == "null" ? nil : $0 }
        result.handled = session.context.objectForKeyedSubscript("__tpHandled")?.toBool() ?? false
        if let output = session.context.evaluateScript("JSON.stringify({ chat: __tpState.chat, variables: __tpState.chatMetadata, settings: __tpState.extensionSettings, logs: __tpLogs })")?.toString(),
           let data = output.data(using: .utf8), let raw = try? JSONValue.decode(data: data) {
            result.logs = JSONValue.stringArray(raw["logs"])
            // If a handler fails, its partial writes must not corrupt the caller's conversation.
            if result.error == nil, let messages = raw["chat"]?.arrayValue {
                result.messages = messages.compactMap { message in
                    guard let content = message["mes"]?.stringValue else { return nil }
                    let id = message["_tp_id"]?.stringValue.flatMap(UUID.init(uuidString:)) ?? UUID()
                    let old = conversation.messages.first { $0.id == id }
                    let role: ChatMessage.Role = message["is_system"]?.boolValue == true ? .system : (message["is_user"]?.boolValue == true ? .user : .assistant)
                    var value = ChatMessage(id: id, role: role, content: content, reasoning: old?.reasoning,
                                            generationState: old?.generationState, variants: old?.variants,
                                            selectedVariantIndex: old?.selectedVariantIndex, createdAt: old?.createdAt ?? .now,
                                            helperData: old?.helperData, helperExtra: old?.helperExtra,
                                            helperHidden: old?.helperHidden, pinnedAt: old?.pinnedAt, generationError: old?.generationError)
                    if let extra = message["extra"]?.objectValue { value.replaceHelperExtra(extra) }
                    let previous = old?.helperValue(index: 0, name: "")
                    if message["swipes"] != previous?["swipes"] || message["swipe_id"] != previous?["swipe_id"] || message["variables"] != previous?["swipes_data"] || message["swipe_info"] != previous?["swipes_info"] {
                        let patch = JSONValue.object(["swipes": message["swipes"] ?? .array([.string(content)]),
                                                      "swipe_id": message["swipe_id"] ?? .number(0),
                                                      "swipes_data": message["variables"] ?? .array([.object([:])]),
                                                      "swipes_info": message["swipe_info"] ?? .array([value.helperExtraValue])])
                        do { try value.applyHelperPatch(patch) }
                        catch { result.error = error.localizedDescription; return old ?? value }
                    }
                    return value
                }
                guard result.error == nil else { result.messages = conversation.messages; return (result, plugin.settings) }
                result.variables = raw["variables"]?.objectValue ?? conversation.variables
                return (result, raw["settings"]?.objectValue ?? plugin.settings)
            }
        }
        return (result, plugin.settings)
        #endif
    }

    private func makeContext(plugin: InstalledPlugin, conversation: Conversation, character: ImportedCharacter?, userName: String) -> JSONValue {
        let messages: [JSONValue] = conversation.messages.map { message in
            let helper = message.helperValue(index: 0, name: "")
            return .object(["_tp_id": .string(message.id.uuidString), "mes": .string(message.content),
                     "is_user": .bool(message.role == .user), "is_system": .bool(message.role == .system),
                     "name": .string(message.role == .user ? userName : character?.name ?? "Assistant"),
                     "swipe_id": helper["swipe_id"] ?? .number(0), "swipes": helper["swipes"] ?? .array([]),
                     "variables": helper["swipes_data"] ?? .array([]), "swipe_info": helper["swipes_info"] ?? .array([]),
                     "send_date": .string(message.createdAt.ISO8601Format()), "extra": message.helperExtraValue])
        }
        let characters = character.map { [JSONValue.object(["name": .string($0.name), "data": $0.data])] } ?? []
        return .object(["chat": .array(messages), "chatMetadata": .object(conversation.variables),
                        "extensionSettings": .object(plugin.settings), "characters": .array(characters),
                        "characterId": character == nil ? .null : .number(0), "name1": .string(userName),
                        "name2": .string(character?.name ?? "Assistant")])
    }
}

@MainActor private final class ExtensionSession {
    let conversationID: UUID
    let context: JSContext
    var initialized = false

    init?(conversationID: UUID) {
        guard let context = JSContext() else { return nil }
        self.conversationID = conversationID
        self.context = context
        context.evaluateScript(Self.bridge)
    }

    private static let bridge = #"""
    var __tpState = {chat:[], chatMetadata:{}, extensionSettings:{}, characters:[], characterId:null, name1:'', name2:''};
    var __tpLogs = [], __tpHooks = {}, __tpError = null, __tpHandled = false;
    var __tpListeners = new Map(), __tpCommands = new Map();

    function __tpReplace(target, source) {
      for (const key of Object.keys(target)) if (!Object.prototype.hasOwnProperty.call(source, key)) delete target[key];
      for (const [key, incoming] of Object.entries(source)) {
        const previous = target[key];
        if (Array.isArray(previous) && Array.isArray(incoming)) {
          previous.length = 0;
          for (const value of incoming) previous.push(value);
        } else if (previous && incoming && typeof previous === 'object' && typeof incoming === 'object'
            && !Array.isArray(previous) && !Array.isArray(incoming)) __tpReplace(previous, incoming);
        else target[key] = incoming;
      }
    }
    function __tpSync(snapshot) {
      __tpState.chat.length = 0;
      for (const message of snapshot.chat) __tpState.chat.push(message);
      for (const key of ['chatMetadata', 'extensionSettings']) __tpReplace(__tpState[key], snapshot[key]);
      for (const key of ['characters', 'characterId', 'name1', 'name2']) __tpState[key] = snapshot[key];
    }
    function __tpAssertSync(value) {
      if (value && typeof value.then === 'function') throw new Error(\#(JSONValue.string(String(localized: "原生扩展桥暂不支持 async / Promise 回调。")).helperCompactJSON));
      return value;
    }
    function __tpLog(prefix, values) { __tpLogs.push(prefix + Array.from(values).join(' ')); }
    var console = Object.freeze({
      log:function() { __tpLog('', arguments); },
      warn:function() { __tpLog('WARN: ', arguments); },
      error:function() { __tpLog('ERROR: ', arguments); }
    });
    var toastr = Object.freeze({info:console.log, success:console.log, warning:console.warn, error:console.error});
    var event_types = Object.freeze({APP_INITIALIZED:'APP_INITIALIZED', APP_READY:'app_ready', CHAT_CHANGED:'chat_id_changed',
      MESSAGE_SENT:'message_sent', MESSAGE_RECEIVED:'message_received', MESSAGE_UPDATED:'message_updated', MESSAGE_EDITED:'message_edited',
      MESSAGE_DELETED:'message_deleted', MESSAGE_SWIPED:'message_swiped', CHARACTER_FIRST_MESSAGE_SELECTED:'character_first_message_selected',
      PRESET_CHANGED:'preset_changed', GENERATION_STARTED:'generation_started', GENERATION_STOPPED:'generation_stopped', GENERATION_ENDED:'generation_ended'});

    function __tpSubscribe(type, handler, once) {
      if (typeof type !== 'string' || typeof handler !== 'function') throw new Error(\#(JSONValue.string(String(localized: "不支持的事件或回调。")).helperCompactJSON));
      const entry = {handler, once};
      const entries = __tpListeners.get(type) || [];
      entries.push(entry);
      __tpListeners.set(type, entries);
      if (type === event_types.APP_INITIALIZED || type === event_types.APP_READY) {
        if (once) entries.splice(entries.indexOf(entry), 1);
        __tpAssertSync(handler());
      }
    }
    function __tpDispatch(type, ...args) {
      const key = event_types[type] || type;
      const snapshot = (__tpListeners.get(key) || []).slice();
      for (const entry of snapshot) {
        if (entry.once) {
          const live = __tpListeners.get(key) || [], index = live.indexOf(entry);
          if (index >= 0) live.splice(index, 1);
        }
        __tpAssertSync(Reflect.apply(entry.handler, null, args));
      }
      return snapshot.length > 0;
    }
    var eventSource = Object.freeze({
      on:(type, handler) => __tpSubscribe(type, handler, false),
      once:(type, handler) => __tpSubscribe(type, handler, true),
      removeListener:(type, handler) => { __tpListeners.set(type, (__tpListeners.get(type) || []).filter(entry => entry.handler !== handler)); },
      off:(type, handler) => eventSource.removeListener(type, handler),
      emit:(...args) => __tpDispatch(...args)
    });

    var ARGUMENT_TYPE = Object.freeze({STRING:'string', NUMBER:'number', BOOLEAN:'boolean', LIST:'list', DICTIONARY:'dictionary'});
    var SlashCommand = {fromProps:props => props};
    var SlashCommandArgument = {fromProps:props => props};
    var SlashCommandNamedArgument = SlashCommandArgument, SlashCommandEnumValue = SlashCommandArgument;
    function __tpRegister(command) {
      if (!command || typeof command.name !== 'string' || typeof command.callback !== 'function') throw new Error(\#(JSONValue.string(String(localized: "无效 Slash 命令。")).helperCompactJSON));
      for (const name of [command.name, ...(command.aliases || [])]) __tpCommands.set(String(name).toLowerCase(), command);
      return command;
    }
    var SlashCommandParser = {addCommandObject:__tpRegister};
    function registerSlashCommand(name, callback) { return __tpRegister({name, callback}); }

    function __tpCommandHead(value) {
      const source = String(value).trim();
      if (source[0] !== '/') return null;
      let end = 1;
      while (end < source.length && source[end].trim() !== '') end += 1;
      if (end === 1) return null;
      return {name:source.slice(1, end), argument:source.slice(end).trimStart()};
    }
    function __tpTokens(source) {
      const tokens = [];
      let current = '', quote = null;
      for (const char of source) {
        if (quote !== null) {
          current += char;
          if (char === quote) quote = null;
        } else if (char === '"' || char === "'") { quote = char; current += char; }
        else if (char.trim() === '') { if (current) tokens.push(current); current = ''; }
        else current += char;
      }
      if (current) tokens.push(current);
      return tokens;
    }
    function __tpUnquote(value) {
      const quote = value[0];
      return value.length >= 2 && (quote === '"' || quote === "'") && value[value.length - 1] === quote ? value.slice(1, -1) : value;
    }
    function __tpParseArgs(source) {
      const named = {}, unnamed = [];
      for (const token of __tpTokens(source)) {
        const split = token.indexOf('='), key = token.slice(0, split);
        const namedKey = split > 0 && [...key].every(char => char === '_' || char === '-'
          || char >= 'a' && char <= 'z' || char >= 'A' && char <= 'Z' || char >= '0' && char <= '9');
        if (namedKey) named[key] = __tpUnquote(token.slice(split + 1));
        else unnamed.push(__tpUnquote(token));
      }
      return {named, unnamed:unnamed.join(' ')};
    }
    function __tpRunCommand(source) {
      const parsed = __tpCommandHead(source), command = parsed && __tpCommands.get(parsed.name.toLowerCase());
      if (!command) return false;
      const args = __tpParseArgs(parsed.argument);
      for (const item of command.namedArgumentList || []) {
        if (!(item.name in args.named) && item.defaultValue !== undefined) args.named[item.name] = item.defaultValue;
      }
      const value = __tpAssertSync(command.callback(args.named, args.unnamed));
      if (value !== undefined) __tpLogs.push(String(value));
      return true;
    }
    var __tpBuiltinCommands = {
      echo:argument => { __tpLogs.push(argument); return argument; },
      getvar:argument => __tpState.chatMetadata[argument] == null ? '' : JSON.stringify(__tpState.chatMetadata[argument]),
      setvar:argument => {
        const split = argument.indexOf('=');
        if (split <= 0) throw new Error(\#(JSONValue.string(String(localized: "setvar 需要 名称=值。")).helperCompactJSON));
        const raw = argument.slice(split + 1);
        let value = raw;
        try { value = JSON.parse(raw); } catch (_) { }
        __tpState.chatMetadata[argument.slice(0, split).trim()] = value;
        return argument;
      },
      send:argument => { __tpState.chat.push({mes:argument, is_user:true, name:__tpState.name1}); return argument; }
    };
    function executeSlashCommands(source) {
      if (__tpRunCommand(String(source))) return {pipe:__tpLogs[__tpLogs.length - 1] || ''};
      const parsed = __tpCommandHead(source);
      const handler = parsed && Object.prototype.hasOwnProperty.call(__tpBuiltinCommands, parsed.name) && __tpBuiltinCommands[parsed.name];
      if (!handler) throw new Error(\#(JSONValue.string(String(localized: "尚未适配此 Slash 命令：")).helperCompactJSON) + source);
      return {pipe:handler(parsed.argument)};
    }
    var executeSlashCommandsWithOptions = executeSlashCommands;
    function saveSettingsDebounced() { return true; }
    function saveMetadata() { return true; }
    function substituteParams(value) {
      const values = {char:__tpState.name2, user:__tpState.name1};
      return String(value).replace(/\{\{(char|user)\}\}/gi, (token, key) => values[key.toLowerCase()]);
    }
    function isTrueBoolean(value) { return ['true','1','yes','on'].includes(String(value).toLowerCase()); }
    function isFalseBoolean(value) { return ['false','0','no','off'].includes(String(value).toLowerCase()); }

    var __tpNative = {getContext, eventSource, event_types, saveSettingsDebounced, saveMetadata, executeSlashCommands,
      executeSlashCommandsWithOptions, registerSlashCommand, SlashCommandParser, SlashCommand, SlashCommandArgument,
      SlashCommandNamedArgument, SlashCommandEnumValue, ARGUMENT_TYPE, isTrueBoolean, isFalseBoolean, substituteParams};
    for (const [alias, field] of Object.entries({extension_settings:'extensionSettings', chat_metadata:'chatMetadata',
      chat:'chat', this_chid:'characterId', name1:'name1', name2:'name2'})) {
      Object.defineProperty(__tpNative, alias, {get:() => __tpState[field]});
    }
    var __tpContext = new Proxy({}, {get:(_, key) => {
      if (Object.prototype.hasOwnProperty.call(__tpState, key)) return __tpState[key];
      if (key === 'eventTypes') return event_types;
      if (Object.prototype.hasOwnProperty.call(__tpNative, key)) return __tpNative[key];
      if (key === 'then') return undefined;
      throw new Error(\#(JSONValue.string(String(localized: "原生扩展桥尚未适配 getContext().")).helperCompactJSON) + String(key));
    }});
    function getContext() { return __tpContext; }
    var SillyTavern = Object.freeze({getContext});
    var TavernHelper = Object.freeze({
      getVariables:() => JSON.parse(JSON.stringify(__tpState.chatMetadata)),
      getAllVariables:() => JSON.parse(JSON.stringify(__tpState.chatMetadata)),
      replaceVariables:value => { __tpReplace(__tpState.chatMetadata, value); return true; },
      insertOrAssignVariables:value => { Object.assign(__tpState.chatMetadata, value); return true; },
      triggerSlash:command => executeSlashCommands(command).pipe
    });
    function __tpSetHooks(hooks) { __tpHooks = hooks; }
    function __tpActivate() {
      for (const name of ['activate', 'enable']) {
        const symbol = __tpHooks[name];
        if (!symbol) continue;
        if (typeof __tpEntry[symbol] !== 'function') throw new Error(\#(JSONValue.string(String(localized: "缺少生命周期函数：")).helperCompactJSON) + symbol);
        __tpAssertSync(__tpEntry[symbol]());
      }
    }
    """#
}

/// One reusable JavaScriptCore engine with a bounded compiled-pattern cache.
/// Both this host and message WebKit execute the identical bundled engine.
@MainActor enum PluginRegexRuntime {
    private static var context: JSContext? = makeContext()

    static func clear() { context = makeContext() }

    private static func makeContext() -> JSContext? {
        guard let context = JSContext(),
              let url = Bundle.main.url(forResource: "TavernRegexEngine.js", withExtension: nil),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        context.evaluateScript(AppLocalization.javaScriptBootstrap)
        if let catalogue = AppLocalization.javaScriptCatalogue { context.evaluateScript(catalogue) }
        context.evaluateScript(source)
        return context.exception == nil ? context : nil
    }

    static func transform(_ text: String, rules: [PluginRegexRule], placement: Int, isPrompt: Bool,
                          isMarkdown: Bool = false, depth: Int? = nil, isEdit: Bool = false,
                          macros: [String: String] = [:], log: ChatGenerationLog? = nil,
                          phase: String = "", messageID: UUID? = nil) -> String {
        guard !text.isEmpty, !rules.isEmpty, let context else { return text }
        let options = JSONValue.object([
            "placement": .number(Double(placement)), "isPrompt": .bool(isPrompt),
            "isMarkdown": .bool(isMarkdown), "isEdit": .bool(isEdit),
            "depth": depth.map { .number(Double($0)) } ?? .null,
            "macros": .object(macros.mapValues(JSONValue.string))
        ])
        context.exception = nil
        context.setObject(text, forKeyedSubscript: "__tpText" as NSString)
        context.setObject(JSONValue.array(rules.map(\.raw)).helperCompactJSON, forKeyedSubscript: "__tpRulesJSON" as NSString)
        context.setObject(options.helperCompactJSON, forKeyedSubscript: "__tpOptionsJSON" as NSString)
        let output: String?
        if let log, log.isRecording {
            let result = context.evaluateScript("__tpRegexEngine.inspect(__tpText, JSON.parse(__tpRulesJSON), JSON.parse(__tpOptionsJSON))")
            let inspected = JSRegexInspection.read(result, fallback: text)
            log.recordRegex(inspected, rules: rules.map(\.raw), stage: isMarkdown ? .display : .regex,
                            placement: placement, depth: depth, phase: phase, messageID: messageID)
            output = inspected.output
        } else {
            output = context.evaluateScript("__tpRegexEngine.transform(__tpText, JSON.parse(__tpRulesJSON), JSON.parse(__tpOptionsJSON))")?.toString()
        }
        context.setObject(nil, forKeyedSubscript: "__tpText" as NSString)
        context.setObject(nil, forKeyedSubscript: "__tpRulesJSON" as NSString)
        context.setObject(nil, forKeyedSubscript: "__tpOptionsJSON" as NSString)
        return output ?? text
    }
}

nonisolated extension JSRegexInspection {
    static func read(_ result: JSValue?, fallback: String) -> JSRegexInspection {
        let output = result?.objectForKeyedSubscript("output")
        let steps = result?.objectForKeyedSubscript("steps")?.toArray() ?? []
        let values = steps.compactMap { raw -> JSONValue? in
            guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
            return try? JSONValue.decode(data: data)
        }
        return .init(output: output?.isString == true ? output?.toString() ?? fallback : fallback, steps: values)
    }
}

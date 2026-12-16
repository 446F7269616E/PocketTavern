import Foundation
@preconcurrency import JavaScriptCore

struct ScriptRunResult: Sendable {
    var succeeded: Bool
    var summary: String
    var logs: [String]
    var variables: [String: JSONValue]
    var queuedUserMessages: [String]
    var blockedFeatures: [String]
}

/// A native bridge for synchronous data scripts.
/// It does not expose private credential data, URLSession, DOM APIs, or arbitrary native objects.
final class TavernHelperRuntime {
    func execute(script: TavernScript, variables: [String: JSONValue]) -> ScriptRunResult {
        #if POCKET_TAVERN_APP_STORE
        return ScriptRunResult(succeeded: false, summary: "", logs: [], variables: variables,
                               queuedUserMessages: [], blockedFeatures: [])
        #else
        let blockedFeatures = ScriptCapabilityScanner.blockedFeatures(in: script.content)
        guard blockedFeatures.isEmpty else {
            return ScriptRunResult(
                succeeded: false,
                summary: String(localized: "脚本使用了原生沙箱未开放的浏览器能力。"),
                logs: [],
                variables: variables,
                queuedUserMessages: [],
                blockedFeatures: blockedFeatures
            )
        }
        guard script.isRunnable else {
            return ScriptRunResult(
                succeeded: false,
                summary: String(localized: "脚本未启用或没有内容。"),
                logs: [], variables: variables, queuedUserMessages: [], blockedFeatures: []
            )
        }
        guard let context = JSContext() else {
            return ScriptRunResult(
                succeeded: false,
                summary: String(localized: "无法创建 JavaScript 运行环境。"),
                logs: [], variables: variables, queuedUserMessages: [], blockedFeatures: []
            )
        }

        let state = ScriptBridgeState(variables: variables)
        installBridge(in: context, state: state)
        context.evaluateScript("""
        globalThis.TavernHelper = Object.freeze({
          getVariables: function() { return JSON.parse(__tpGetVariables()); },
          getAllVariables: function() { return JSON.parse(__tpGetVariables()); },
          replaceVariables: function(value) { return __tpReplaceVariables(JSON.stringify(value)); },
          insertOrAssignVariables: function(value) { return __tpMergeVariables(JSON.stringify(value)); },
          triggerSlash: function(command) { return __tpSlash(String(command)); },
          _th_impl: { _log: function(value) { __tpLog(String(value)); } }
        });
        globalThis.console = Object.freeze({
          log: function() { __tpLog(Array.prototype.join.call(arguments, ' ')); },
          warn: function() { __tpLog('WARN: ' + Array.prototype.join.call(arguments, ' ')); },
          error: function() { __tpLog('ERROR: ' + Array.prototype.join.call(arguments, ' ')); }
        });
        """)
        context.exception = nil
        context.evaluateScript("(function () { 'use strict';\n\(script.content)\n})()", withSourceURL: nil)
        let error = state.error ?? context.exception?.toString()
        return ScriptRunResult(
            succeeded: error == nil,
            summary: error ?? String(localized: "脚本已运行。"),
            logs: state.logs,
            variables: state.variables,
            queuedUserMessages: state.queuedUserMessages,
            blockedFeatures: []
        )
        #endif
    }

    private func installBridge(in context: JSContext, state: ScriptBridgeState) {
        let getVariables: @convention(block) () -> String = { [state] in
            JSONValue.object(state.variables).prettyPrintedString()
        }
        let replaceVariables: @convention(block) (String) -> Bool = { [state] source in
            guard let data = source.data(using: .utf8),
                  case let .object(value) = try? JSONValue.decode(data: data) else {
                state.logs.append(String(localized: "ERROR: replaceVariables 需要一个对象。"))
                return false
            }
            state.variables = value
            return true
        }
        let mergeVariables: @convention(block) (String) -> Bool = { [state] source in
            guard let data = source.data(using: .utf8),
                  case let .object(value) = try? JSONValue.decode(data: data) else {
                state.logs.append(String(localized: "ERROR: insertOrAssignVariables 需要一个对象。"))
                return false
            }
            state.variables.merge(value) { _, new in new }
            return true
        }
        let log: @convention(block) (String) -> Void = { [state] message in
            state.logs.append(message)
        }
        let slash: @convention(block) (String) -> String = { [state] command in
            Self.executeSlash(command, state: state)
        }
        context.setObject(getVariables, forKeyedSubscript: "__tpGetVariables" as NSString)
        context.setObject(replaceVariables, forKeyedSubscript: "__tpReplaceVariables" as NSString)
        context.setObject(mergeVariables, forKeyedSubscript: "__tpMergeVariables" as NSString)
        context.setObject(log, forKeyedSubscript: "__tpLog" as NSString)
        context.setObject(slash, forKeyedSubscript: "__tpSlash" as NSString)
        context.exceptionHandler = { [state] _, exception in
            state.error = exception?.toString() ?? String(localized: "JavaScript 执行失败。")
        }
    }

    static func executeSlash(_ command: String, state: ScriptBridgeState, onRejected: ((String) -> Void)? = nil) -> String {
        func reject(_ message: String) -> String {
            onRejected?(message)
            return message
        }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return reject(String(localized: "Slash 命令应以 / 开头。")) }
        let body = String(trimmed.dropFirst())
        let pieces = body.split(maxSplits: 1, whereSeparator: \Character.isWhitespace)
        let verb = pieces.first?.lowercased() ?? ""
        let argument = pieces.count > 1 ? String(pieces[1]) : ""
        switch verb {
        case "echo":
            state.logs.append(argument)
            return argument
        case "getvar":
            return state.variables[argument]?.prettyPrintedString() ?? ""
        case "setvar":
            let assignment = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard assignment.count == 2 else { return reject(String(localized: "用法：/setvar 名称=值")) }
            let name = String(assignment[0]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(assignment[1]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return reject(String(localized: "变量名不能为空。")) }
            state.variables[name] = parseValue(rawValue)
            return rawValue
        case "send":
            guard !argument.isEmpty else { return reject(String(localized: "用法：/send 内容")) }
            state.queuedUserMessages.append(argument)
            return argument
        default:
            return reject(String(localized: "原生运行时目前支持 /echo、/getvar、/setvar 和 /send；未识别 /\(verb)。"))
        }
    }

    private static func parseValue(_ string: String) -> JSONValue {
        guard let data = string.data(using: .utf8), let value = try? JSONValue.decode(data: data) else {
            return .string(string)
        }
        return value
    }
}

final class ScriptBridgeState {
    var variables: [String: JSONValue]
    var logs: [String] = []
    var queuedUserMessages: [String] = []
    var error: String?

    init(variables: [String: JSONValue]) {
        self.variables = variables
    }
}

enum ScriptCapabilityScanner {
    static func blockedFeatures(in source: String) -> [String] {
        let rules: [(String, String)] = [
            ("document\\s*\\.", "DOM/document"),
            ("XMLHttpRequest|\\bfetch\\s*\\(", String(localized: "网络请求")),
            ("\\bimport\\s*\\(|\\brequire\\s*\\(", String(localized: "动态模块加载")),
            ("\\beval\\s*\\(|\\bFunction\\s*\\(", String(localized: "动态代码执行")),
            ("localStorage|sessionStorage|indexedDB", String(localized: "浏览器存储")),
            ("iframe|HTMLIFrameElement", "iframe")
        ]
        return rules.compactMap { pattern, title in
            source.range(of: pattern, options: .regularExpression) == nil ? nil : title
        }
    }
}

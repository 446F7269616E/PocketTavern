import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatGenerationLogsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection = LogExportSelection()
    @State private var filter: ChatLogFilter = .all
    let conversationID: UUID

    var body: some View {
        NavigationStack {
            if store.isGenerationLoggingEnabled {
                logList
                    .navigationTitle(ChatQuickTool.generationLogs.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(String(localized: "完成")) { dismiss() }
                        }
                    }
            }
        }
        .onChange(of: store.isGenerationLoggingEnabled) { _, enabled in
            if !enabled { dismiss() }
        }
    }

    private var logList: some View {
        let records = store.chatGenerationLogs.records(in: conversationID)
        let messages = store.state.conversations.first(where: { $0.id == conversationID })?.messages ?? []
        let rowsByID = Dictionary(messages.enumerated().map { ($0.element.id, $0.offset) },
                                  uniquingKeysWith: { first, _ in first })
        let sections = ChatLogSection.sections(records, filter: filter)
        return List {
            if !records.isEmpty {
                Picker(String(localized: "按消息角色筛选"), selection: $filter) {
                    ForEach(ChatLogFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
            if sections.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "暂无生成日志"), systemImage: ChatQuickTool.generationLogs.systemImage)
                } description: {
                    if records.isEmpty {
                        Text("开启生成日志后发出的请求会显示在这里。")
                    } else {
                        Text("当前筛选下没有记录。")
                    }
                }
                .listRowBackground(Color.clear)
            }
            ForEach(sections) { section in
                let index = section.target.flatMap { rowsByID[$0.messageID] }
                let title = section.title(messageIndex: index, message: index.map { messages[$0] })
                Section(title) {
                    ForEach(section.logs) { log in
                        if selection.selecting {
                            LogSelectionRow(selection: $selection, id: log.id) { row(log) }
                        } else {
                            NavigationLink {
                                ChatGenerationLogDetail(log: log, targetTitle: title)
                            } label: { row(log) }
                            .contextMenu {
                                Button(String(localized: "导出日志"), systemImage: "square.and.arrow.up") {
                                    if let record = GenerationLogRecord(log) { selection.export = .generation([record]) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .logExport($selection, visible: Set(sections.flatMap { $0.logs.map(\.id) })) { ids in
            .generation(records.filter { ids.contains($0.id) }.compactMap(GenerationLogRecord.init))
        }
    }

    private func row(_ log: ChatGenerationLog) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(log.origin.title).font(.headline)
            HStack {
                Text(log.model).lineLimit(1)
                Spacer(minLength: 6)
                Text(log.createdAt, format: .dateTime.month().day().hour().minute().second())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private enum ChatLogFilter: CaseIterable, Identifiable {
    case all, user, assistant, other

    var id: Self { self }
    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .user: String(localized: "你的消息")
        case .assistant: String(localized: "角色消息")
        case .other: String(localized: "其他")
        }
    }

    func includes(_ target: ChatLogMessageTarget?) -> Bool {
        switch self {
        case .all: true
        case .user: target?.role == .user
        case .assistant: target?.role == .assistant
        case .other: target == nil || target?.role == .system
        }
    }
}

private struct ChatLogSection: Identifiable {
    let target: ChatLogMessageTarget?
    var logs: [ChatGenerationLog]

    var id: String {
        guard let target else { return "conversation" }
        return "\(target.messageID.uuidString):\(target.variantID?.uuidString ?? "baseline"):\(target.role.rawValue)"
    }

    func title(messageIndex: Int?, message: ChatMessage?) -> String {
        guard let target else { return String(localized: "未关联消息的请求") }
        let role: String = switch target.role {
        case .user: String(localized: "你的消息")
        case .assistant: String(localized: "角色消息")
        case .system: String(localized: "系统消息")
        }
        guard let messageIndex, let message else {
            return String(localized: "\(role) · 聊天中无对应记录")
        }
        let position = messageIndex + 1
        guard target.role == .assistant, let id = target.variantID, id != message.id || message.variantCount > 1 else {
            return String(localized: "\(role) · 第 \(position) 条")
        }
        if let index = message.variants?.firstIndex(where: { $0.id == id }) {
            let version = index + 1
            return String(localized: "\(role) · 第 \(position) 条 · 回复 \(version)")
        }
        return String(localized: "\(role) · 第 \(position) 条 · 回复未归档")
    }

    static func sections(_ records: [ChatGenerationLog], filter: ChatLogFilter) -> [Self] {
        var sections: [Self] = []
        var indices: [String: Int] = [:]
        for log in records {
            guard let summary = log.summary else { continue }
            let targets: [ChatLogMessageTarget?] = summary.targets.isEmpty ? [nil] : summary.targets.map(Optional.some)
            for target in targets where filter.includes(target) {
                let section = Self(target: target, logs: [log])
                if let index = indices[section.id] { sections[index].logs.append(log) }
                else {
                    indices[section.id] = sections.count
                    sections.append(section)
                }
            }
        }
        return sections
    }
}

private struct ChatGenerationLogDetail: View {
    @Environment(AppStore.self) private var store
    @State private var refresh = 0
    @State private var selection = LogExportSelection()
    let log: ChatGenerationLog
    let targetTitle: String

    var body: some View {
        let _ = store.chatGenerationLogs.revision
        let _ = refresh
        List {
            if store.isGenerationLoggingEnabled, let snapshot = log.snapshot() {
                Section {
                    LabeledContent(String(localized: "模型"), value: log.model)
                    LabeledContent(String(localized: "状态"), value: status(snapshot.completion))
                } header: { Text(targetTitle) }
                if snapshot.entries.isEmpty {
                    Text("此请求尚无可显示的处理记录。")
                        .foregroundStyle(.secondary)
                }
                Section(String(localized: "处理记录")) {
                    ForEach(snapshot.entries) { entry in
                        NavigationLink {
                            ChatLogContentView(entryID: entry.id, log: log)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.stage.title).font(.headline)
                                if !entry.name.isEmpty {
                                    Text(verbatim: entry.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView(String(localized: "日志已清除"), systemImage: "doc.text.magnifyingglass")
            }
        }
        .logExport($selection)
        .navigationTitle(log.origin.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if store.isGenerationLoggingEnabled, log.isRecording {
                    Button(String(localized: "导出日志"), systemImage: "square.and.arrow.up") {
                        if let record = GenerationLogRecord(log) { selection.export = .generation([record]) }
                    }
                    Button(String(localized: "刷新"), systemImage: "arrow.clockwise") { refresh &+= 1 }
                }
            }
        }
    }

    private func status(_ state: MessageGenerationState?) -> String {
        switch state {
        case .completed: String(localized: "已完成")
        case .stopped: String(localized: "已停止")
        case .failed: String(localized: "失败")
        case nil: String(localized: "进行中")
        }
    }
}

/// Breaks only the rendered projection into pages. The original text remains
/// the source for every page and for an explicit full copy.
private struct ChatLogContentView: View {
    @Environment(AppStore.self) private var store
    @State private var page = 0
    @State private var pages: [Range<String.Index>] = []
    let entryID: UUID
    let log: ChatGenerationLog

    var body: some View {
        let _ = store.chatGenerationLogs.revision
        if store.isGenerationLoggingEnabled, let entry = log.snapshot()?.entries.first(where: { $0.id == entryID }) {
            ScrollView {
                if pages.indices.contains(page) {
                    Text(verbatim: String(entry.content[pages[page]]))
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .id(page)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if pages.count > 1 { pagePicker }
            }
            .navigationTitle(entry.stage.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "复制完整内容"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([[UTType.plainText.identifier: entry.content]],
                                                      options: [.localOnly: true])
                    }
                }
            }
            .task(id: entry.id) { pages = Self.pageRanges(entry.content) }
        } else {
            ContentUnavailableView(String(localized: "日志已清除"), systemImage: "doc.text.magnifyingglass")
        }
    }

    private var pagePicker: some View {
        HStack {
            Button(String(localized: "上一页"), systemImage: "chevron.left") { page -= 1 }
                .disabled(page == 0)
            Spacer()
            Text("\(page + 1) / \(pages.count)")
                .monospacedDigit()
            Spacer()
            Button(String(localized: "下一页"), systemImage: "chevron.right") { page += 1 }
                .disabled(page + 1 >= pages.count)
        }
        .padding()
        .background(.bar)
    }

    private static func pageRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex {
            let next = text.index(start, offsetBy: 16_384, limitedBy: text.endIndex) ?? text.endIndex
            ranges.append(start..<next)
            start = next
        }
        return ranges
    }
}

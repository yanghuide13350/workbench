import SwiftUI
import AppKit
import Observation

/// 助手的界面状态：当前对话、流式输出、运行和取消。
@MainActor
@Observable
final class AgentController {
    var showing = false
    var conversationId: String?
    var messages: [AgentMessage] = []
    var streamingText = ""
    var streamingReasoning = ""
    var activeTool: String?
    var running = false
    var error: String?
    var conversations: [AgentJournal.Conversation] = []
    var draft = ""
    private var task: Task<Void, Never>?

    func toggle(_ store: Store?) {
        showing.toggle()
        if showing, let store { reloadList(store) }
    }

    func reloadList(_ store: Store) {
        conversations = (try? AgentJournal.conversations(store)) ?? []
    }

    func newConversation() {
        stop()
        conversationId = nil
        messages = []
        error = nil
        draft = ""
    }

    func open(_ id: String, store: Store) {
        stop()
        conversationId = id
        messages = (try? AgentJournal.messages(store, conversation: id)) ?? []
        error = nil
    }

    func delete(_ id: String, store: Store) {
        try? AgentJournal.delete(store, conversation: id)
        if conversationId == id { newConversation() }
        reloadList(store)
    }

    func send(_ raw: String, model: AppModel) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running, let store = model.store else { return }
        let config = AI.load(store)
        guard config.isReady else { error = "先在「设置 → AI 配置」里填好接口地址、模型和密钥"; return }
        error = nil
        draft = ""
        if conversationId == nil { conversationId = try? AgentJournal.create(store, title: text) }
        guard let conversation = conversationId else { error = "对话记录存不了，检查一下数据目录"; return }
        let message = AgentMessage.user(text)
        messages.append(message)
        try? AgentJournal.append(store, conversation: conversation, message)

        let selected = model.requirement(model.selectedRequirementId)
        let scene = AgentScene(page: model.page.rawValue, requirementId: selected?.id, requirementTitle: selected?.title, projectName: selected?.projectName)
        let history = messages
        running = true
        streamingText = ""; streamingReasoning = ""; activeTool = nil
        task = Task { [weak self] in
            let stream = AgentRunner.run(config: config, store: store, conversation: conversation, history: history, scene: scene)
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.handle(event, store: store, conversation: conversation)
            }
            self?.finish(store)
        }
    }

    private func handle(_ event: AgentEvent, store: Store, conversation: String) {
        switch event {
        case .delta(.text(let piece)): streamingText += piece
        case .delta(.reasoning(let piece)): streamingReasoning += piece
        case .delta(.toolStarted(let name)): activeTool = AgentTools.named(name)?.label ?? name
        case .message(let message):
            if conversationId == conversation {
                messages.append(message)
            }
            try? AgentJournal.append(store, conversation: conversation, message)
            if message.role == .assistant { streamingText = ""; streamingReasoning = "" }
            if message.role == .tool { activeTool = nil }
        case .failed(let message): error = message
        }
    }

    private func finish(_ store: Store) {
        running = false
        task = nil
        activeTool = nil
        streamingText = ""; streamingReasoning = ""
        reloadList(store)
    }

    /// 停下：已经流出来的文字留着，标一句「已停止」。
    func stop() {
        guard running else { return }
        task?.cancel()
        task = nil
        running = false
        activeTool = nil
        let partial = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        streamingText = ""; streamingReasoning = ""
        if !partial.isEmpty {
            var message = AgentMessage(role: .assistant)
            message.text = partial + "\n\n（已停止）"
            messages.append(message)
        }
    }

    /// 停止时补的那条要不要存：在 stop 里拿不到 store，由面板在停止后补存。
    func persistLast(_ store: Store) {
        guard let conversationId, let last = messages.last, last.role == .assistant, last.text.hasSuffix("（已停止）") else { return }
        try? AgentJournal.append(store, conversation: conversationId, last)
    }
}

// MARK: 面板

struct AgentPanel: View {
    @Environment(AppModel.self) private var model
    @FocusState private var inputFocused: Bool

    private var agent: AgentController { model.agent }
    private var config: AIConfig? { model.store.map { AI.load($0) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.rule).frame(height: 1)
            conversation
            if let error = agent.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13)).foregroundStyle(Theme.urgent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.urgentSoft)
                    .textSelection(.enabled)
            }
            input
        }
        .background(Theme.sheet)
        .onAppear { inputFocused = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AgentGlow(active: agent.running, size: 22)
            Text("助手").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
            if let config {
                let source = config.allowsSource
                Text(source ? "可以读源码" : "不读源码")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(source ? Theme.moss : Theme.ink3)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(source ? Theme.mossSoft : Theme.sunk))
                    .help(source ? "当前接口标记为可信接口，助手可以搜代码、读文件" : "当前接口不是可信接口，助手只看需求、分支和提交说明。可以在设置里标记")
            }
            Spacer()
            Menu {
                if agent.conversations.isEmpty { Text("还没有对话记录") }
                ForEach(agent.conversations.prefix(30)) { item in
                    Button("\(item.title)  ·  \(item.updatedAt.prefix(10).dropFirst(5))") {
                        if let store = model.store { agent.open(item.id, store: store) }
                    }
                }
                if let id = agent.conversationId {
                    Divider()
                    Button("删除当前对话", role: .destructive) { if let store = model.store { agent.delete(id, store: store) } }
                }
            } label: { Image(systemName: "clock.arrow.circlepath") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("对话记录")
            Button { agent.newConversation(); inputFocused = true } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(IconButtonStyle(size: 30)).help("新对话")
            Button { agent.showing = false } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(size: 30)).help("关闭（⌘J）")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if agent.messages.isEmpty && !agent.running { suggestions }
                    ForEach(agent.messages) { message in
                        AgentMessageRow(message: message)
                    }
                    if agent.running { live }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
            }
            .onChange(of: agent.messages.count) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: agent.streamingText) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !agent.streamingText.isEmpty {
                MarkdownText(text: agent.streamingText)
            } else {
                HStack(spacing: 8) {
                    AgentGlow(active: true, size: 14)
                    Text(agent.activeTool.map { "正在\($0)…" } ?? "正在想…")
                        .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2)
                }
                if !agent.streamingReasoning.isEmpty {
                    Text(String(agent.streamingReasoning.suffix(160)).replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineLimit(2)
                }
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("可以这样问").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
            let items = ["今天有什么要处理的？", "上周我都改了什么？", "哪个需求最可能延期？"]
                + ((config?.allowsSource ?? false) ? ["某个公共组件被多少个页面用到？"] : [])
            ForEach(items, id: \.self) { item in
                Button { agent.draft = item; inputFocused = true } label: {
                    Text(item).font(.system(size: 14)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.sunk))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let selected = model.requirement(model.selectedRequirementId) {
                Text("会带上你正在看的需求：\(selected.title)").font(.system(size: 12.5)).foregroundStyle(Theme.ink3).padding(.top, 4)
            }
        }
    }

    private var input: some View {
        @Bindable var agent = model.agent
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("问点什么，回车发送", text: $agent.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14))
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit { agent.send(agent.draft, model: model) }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sunk))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.rule))
            if agent.running {
                Button {
                    agent.stop()
                    if let store = model.store { agent.persistLast(store) }
                } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(IconButtonStyle(size: 38)).help("停止")
            } else {
                Button { agent.send(agent.draft, model: model) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(IconButtonStyle(size: 38))
                    .disabled(agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("发送")
            }
        }
        .padding(14)
    }
}

struct AgentMessageRow: View {
    let message: AgentMessage
    @State private var showReasoning = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text).font(.system(size: 14)).foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.slateSoft))
            }
        case .tool:
            HStack(spacing: 7) {
                Image(systemName: message.failed ? "exclamationmark.circle" : (message.sensitive ? "doc.text.magnifyingglass" : "magnifyingglass"))
                    .font(.system(size: 12)).foregroundStyle(message.failed ? Theme.urgent : Theme.ink3)
                Text((AgentTools.named(message.toolName)?.label ?? message.toolName) + " · " + message.summary)
                    .font(.system(size: 12.5)).foregroundStyle(message.failed ? Theme.urgent : Theme.ink3).lineLimit(1)
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                if !message.reasoning.isEmpty && !message.text.isEmpty {
                    Button { showReasoning.toggle() } label: {
                        Label(showReasoning ? "收起思考过程" : "看思考过程", systemImage: showReasoning ? "chevron.down" : "chevron.right")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                    }
                    .buttonStyle(.plain)
                    if showReasoning {
                        Text(message.reasoning).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).textSelection(.enabled)
                    }
                }
                if !message.text.isEmpty { MarkdownText(text: message.text) }
            }
        }
    }
}

/// 助手回答的排版：标题、段落、列表、代码块分开排，层次靠字号、间距和缩进区分。
/// 只认常见的几种 Markdown 写法；提交号这类十六进制串自动换成等宽灰字，和正文拉开。
struct MarkdownText: View {
    let text: String

    enum Block {
        case heading(String, level: Int)
        case paragraph(String)
        case bullet(String, depth: Int)
        case numbered(String, String, depth: Int)
        case quote(String)
        case code(String)
        case rule
    }

    var body: some View {
        let blocks = Self.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                Self.view(block)
                    .padding(.top, index == 0 ? 0 : Self.gap(before: block, after: blocks[index - 1]))
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 块之间的距离：标题前空得多，同一组列表项之间空得少。
    static func gap(before block: Block, after previous: Block) -> CGFloat {
        switch (previous, block) {
        case (_, .heading): return 18
        case (.heading, _): return 8
        case (.bullet, .bullet), (.numbered, .numbered), (.bullet, .numbered), (.numbered, .bullet): return 6
        default: return 10
        }
    }

    @ViewBuilder
    static func view(_ block: Block) -> some View {
        switch block {
        case .heading(let text, let level):
            Text(inline(text))
                .font(.system(size: level <= 2 ? 16 : 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            body(text)
        case .bullet(let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(depth == 0 ? Theme.ink3 : Theme.rule).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                body(text)
            }
            .padding(.leading, CGFloat(depth) * 16 + 2)
        case .numbered(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.ink2)
                    .frame(minWidth: 18, alignment: .trailing)
                body(text)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            HStack(spacing: 10) {
                Rectangle().fill(Theme.rule).frame(width: 3)
                body(text, color: Theme.ink2)
            }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.sunk))
        case .rule:
            Rectangle().fill(Theme.rule).frame(height: 1)
        }
    }

    static func body(_ text: String, color: Color = Theme.ink) -> some View {
        Text(inline(text)).font(.system(size: 14)).foregroundStyle(color).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]? = nil
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil }
                else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
            let depth = min(2, indent / 2)
            if trimmed.isEmpty { flush(); continue }
            if trimmed == "---" || trimmed == "***" { flush(); blocks.append(.rule); continue }
            if trimmed.hasPrefix("#") {
                flush()
                let level = trimmed.prefix { $0 == "#" }.count
                blocks.append(.heading(trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), level: level))
                continue
            }
            // 整行加粗的短句当小标题
            if trimmed.hasPrefix("**"), trimmed.hasSuffix("**"), trimmed.count > 4, trimmed.count < 60,
               !trimmed.dropFirst(2).dropLast(2).contains("**") {
                flush(); blocks.append(.heading(String(trimmed.dropFirst(2).dropLast(2)), level: 3)); continue
            }
            if let marker = ["- ", "* ", "• ", "· "].first(where: { trimmed.hasPrefix($0) }) {
                flush(); blocks.append(.bullet(String(trimmed.dropFirst(marker.count)), depth: depth)); continue
            }
            if let match = trimmed.range(of: "^[0-9]{1,2}[.、)）] ?", options: .regularExpression) {
                flush()
                let marker = trimmed[match].trimmingCharacters(in: .whitespaces)
                let number = marker.filter(\.isNumber)
                blocks.append(.numbered(number + ".", String(trimmed[match.upperBound...]), depth: depth)); continue
            }
            if trimmed.hasPrefix(">") { flush(); blocks.append(.quote(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))); continue }
            paragraph.append(trimmed)
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// 行内格式：粗体、斜体、链接交给系统解析；`代码` 和提交号用等宽灰字。
    static func inline(_ raw: String) -> AttributedString {
        // 提交号（7–12 位十六进制，字母数字都有）包成行内代码
        let text = raw.replacingOccurrences(of: "(?<![`0-9A-Za-z/])([0-9a-f]{7,12})(?![`0-9A-Za-z/])", with: "`$1`", options: .regularExpression)
        var result = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(size: 13, design: .monospaced)
            result[run.range].foregroundColor = Theme.ink2
            result[run.range].backgroundColor = Theme.sunk
        }
        for run in result.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            result[run.range].font = .system(size: 14, weight: .semibold)
        }
        return result
    }
}

/// 助手的标识：品牌标中间那块琥珀色的光。思考时一明一暗地亮。
struct AgentGlow: View {
    var active: Bool
    var size: CGFloat = 22
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(Self.amber.opacity(active ? 0.35 : 0.18)).frame(width: size, height: size)
                .blur(radius: size * 0.22)
                .scaleEffect(active && pulse ? 1.25 : 1)
            Circle().fill(RadialGradient(colors: [Color(hex: 0xFFE2A8), Self.amber], center: .center, startRadius: 0, endRadius: size * 0.3))
                .frame(width: size * 0.52, height: size * 0.52)
                .opacity(active && pulse ? 1 : 0.85)
        }
        .frame(width: size, height: size)
        .onAppear { pulse = active }
        .onChange(of: active) { pulse = active }
        .animation(active ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: pulse)
    }

    static let amber = Color(hex: 0xE09A2B)
}

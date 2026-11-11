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

/// 简单的 Markdown：``` 代码块单独排成等宽，其余按行渲染行内格式（粗体、代码、链接），# 标题加粗。
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                if block.code {
                    ScrollView(.horizontal) {
                        Text(block.text).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.ink)
                            .textSelection(.enabled).padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.sunk))
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(block.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            Self.line(line)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func blocks(_ text: String) -> [(code: Bool, text: String)] {
        var result: [(Bool, String)] = []
        for (index, part) in text.components(separatedBy: "```").enumerated() {
            if index % 2 == 1 {
                // 去掉语言标记那一行
                var lines = part.components(separatedBy: "\n")
                if let first = lines.first, !first.contains(" "), lines.count > 1 { lines.removeFirst() }
                let code = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !code.isEmpty { result.append((true, code)) }
            } else {
                let plain = part.trimmingCharacters(in: .newlines)
                if !plain.isEmpty { result.append((false, plain)) }
            }
        }
        return result
    }

    @ViewBuilder
    static func line(_ raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 2)
        } else if trimmed.hasPrefix("#") {
            Text(inline(trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).padding(.top, 4)
        } else {
            Text(inline(raw)).font(.system(size: 14)).foregroundStyle(Theme.ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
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

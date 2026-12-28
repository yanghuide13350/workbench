import SwiftUI
import AppKit
import Observation

/// 助手的界面状态：当前对话、流式输出、运行和取消。
@MainActor
@Observable
final class AgentController {
    struct ModelInfo {
        let name: String
        let effort: String
        let allowsSource: Bool

        init(_ config: AIConfig) {
            name = config.resolvedAgentModel
            effort = ["low": "低", "medium": "中", "high": "高"][config.agentThinking] ?? config.agentThinking
            allowsSource = config.allowsSource
        }
    }

    private(set) var modelInfo: ModelInfo?

    func refreshModelInfo(_ store: Store?) {
        guard !running else { return }
        modelInfo = store.map { ModelInfo(AI.load($0)) }
    }

    var showing = false {
        didSet { if !showing { historyVisible = false } }
    }
    var historyVisible = false
    private var drafts: [String: String] = [:]

    private func rememberDraft() {
        drafts[conversationId ?? ""] = draft.isEmpty ? nil : draft
    }
    var conversationId: String?
    var messages: [AgentMessage] = []
    var streamingText = ""
    var streamingReasoning = ""
    var activeTool: String?
    var running = false
    var error: String?
    var conversations: [AgentJournal.Conversation] = []
    var draft = ""
    var navigationChanges: [NavigationChange] = []
    private var task: Task<Void, Never>?

    func toggle(_ store: Store?) {
        showing.toggle()
        if showing, let store { reloadList(store) }
    }

    func reloadList(_ store: Store) {
        conversations = (try? AgentJournal.conversations(store, limit: -1)) ?? []
    }

    func newConversation() {
        historyVisible = false
        rememberDraft()
        stop()
        navigationChanges = []
        conversationId = nil
        messages = []
        error = nil
        draft = drafts[""] ?? ""
    }

    func open(_ id: String, store: Store) {
        rememberDraft()
        stop()
        navigationChanges = []
        draft = drafts[id] ?? ""
        conversationId = id
        messages = (try? AgentJournal.messages(store, conversation: id)) ?? []
        error = nil
    }

    func delete(_ id: String, store: Store) {
        try? AgentJournal.delete(store, conversation: id)
        if conversationId == id { newConversation() }
        drafts[id] = nil
        reloadList(store)
    }

    func send(_ raw: String, model: AppModel) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running, navigationChanges.isEmpty, let store = model.store else { return }
        let config = AI.load(store)
        modelInfo = ModelInfo(config)
        guard config.isReady else { error = "先在「设置 → AI 配置」里填好接口地址、模型和密钥"; return }
        error = nil
        if conversationId == nil {
            conversationId = try? AgentJournal.create(store, title: text)
            if conversationId != nil { drafts[""] = nil }
        }
        guard let conversation = conversationId else { error = "对话记录存不了，检查一下数据目录"; return }
        drafts[conversation] = nil
        draft = ""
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
            if !Task.isCancelled { self?.finish(store) }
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
        case .navigation(let change):
            if conversationId == conversation { navigationChanges.append(change) }
        case .failed(let message): error = message
        }
    }

    func resolve(_ change: NavigationChange, apply: Bool, model: AppModel) {
        guard !running, let store = model.store, let conversation = conversationId,
              navigationChanges.first?.id == change.id else { return }
        do {
            if apply {
                try change.apply(to: store)
                model.reloadLinks()
            }
            let name = change.draft?.title ?? change.original?.title ?? ""
            var message = AgentMessage(role: .assistant)
            message.navigationApplied = apply
            let action = change.draft == nil ? "删除" : (change.original == nil ? "新增" : "修改")
            message.text = apply ? "已" + action + "「" + name + "」" : "已取消" + action + "「" + name + "」"
            if apply, change.onlyChangesPin, let draft = change.draft {
                message.text = draft.pinned ? "已将「\(name)」置顶到菜单栏" : "已取消「\(name)」的菜单栏置顶"
            } else if apply, let old = change.original, let draft = change.draft, old.pinned != draft.pinned {
                message.text += draft.pinned ? "，已置顶到菜单栏" : "，已取消菜单栏置顶"
            }
            messages.append(message)
            try? AgentJournal.append(store, conversation: conversation, message)
            navigationChanges.removeFirst()
            error = nil
        } catch { self.error = error.localizedDescription }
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

private extension NavigationChange {
    var onlyChangesPin: Bool {
        guard let old = original, let draft, placement == nil, !websiteIcon else { return false }
        return old.pinned != draft.pinned && old.title == draft.title && old.groupName == draft.groupName
            && old.url == draft.url && old.prodUrl == draft.prodUrl && old.icon == draft.icon
            && old.customIcon == draft.customIcon && old.color == draft.color
            && old.note == draft.note && old.projectIds == draft.projectIds
    }
}

// MARK: 面板

struct AgentPanel: View {
    @Environment(AppModel.self) private var model
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var deleting = false
    @State private var following = true

    private var agent: AgentController { model.agent }
    private var pending: Bool { !agent.navigationChanges.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.55)
            ZStack {
                VStack(spacing: 0) {
                    conversation
                        .id(agent.conversationId)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 7)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: agent.conversationId)
                    if let change = agent.navigationChanges.first { preview(change) }
                    if let error = agent.error {
                        ScrollView {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 13)).foregroundStyle(Theme.urgent)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 68).padding(10).background(Theme.urgentSoft)
                    }
                    input
                }
                .allowsHitTesting(!agent.historyVisible)
                .accessibilityHidden(agent.historyVisible)
                if agent.historyVisible {
                    AgentHistory { deleting = true }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -10)))
                        .zIndex(1)
                }
            }.clipped()
        }
        .background(Theme.sheet)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: agent.historyVisible)
        .onChange(of: agent.historyVisible) { inputFocused = !agent.historyVisible }
        .onAppear {
            agent.refreshModelInfo(model.store)
            inputFocused = true
        }
        .onChange(of: agent.running) { agent.refreshModelInfo(model.store) }
        .onChange(of: pending) { if !pending { inputFocused = true } }
        .alert("删除当前对话？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let store = model.store, let id = agent.conversationId { agent.delete(id, store: store) }
            }
        } message: { Text("删除后无法恢复这段对话。") }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AgentRibbon(size: 29, active: agent.running)
            Text(agent.historyVisible ? "历史会话" : "助手")
                .font(.system(size: 16, weight: .semibold)).padding(.leading, 3)
                .contentTransition(.opacity)
            Spacer()
            Button {
                if !agent.historyVisible, let store = model.store {
                    agent.reloadList(store)
                }
                agent.historyVisible.toggle()
            } label: {
                Image(systemName: agent.historyVisible ? "chevron.backward" : "clock.arrow.circlepath")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(AgentControlStyle(selected: agent.historyVisible))
            .disabled(pending || agent.running)
            .accessibilityLabel(agent.historyVisible ? "返回对话" : "历史会话")
            .help(agent.historyVisible ? "返回对话（Esc）" : "历史会话")
            Button {
                if agent.conversationId != nil || !agent.messages.isEmpty {
                    agent.newConversation()
                    following = true
                }
                agent.historyVisible = false
                inputFocused = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                    Text("新会话").font(.system(size: 13, weight: .medium))
                }.padding(.horizontal, 10).frame(height: 32)
            }
            .buttonStyle(AgentControlStyle(filled: true))
            .disabled(pending || agent.running).help("新会话")
            Divider().frame(height: 15).padding(.horizontal, 3)
            Button { agent.showing = false } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                .buttonStyle(AgentControlStyle())
                .accessibilityLabel("收起助手").help("收起助手（Esc 或 ⌘J）")
        }
        .foregroundStyle(Theme.ink).font(.system(size: 14))
        .padding(.leading, 18).padding(.trailing, 12).frame(height: 60)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if agent.messages.isEmpty && !agent.running { suggestions }
                        ForEach(AgentTurn.group(agent.messages)) { turn in
                            AgentTurnView(turn: turn)
                        }
                        if agent.running { live }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 19).padding(.top, 20)
                    .background(GeometryReader { content in
                        let rect = content.frame(in: .named("agentScroll"))
                        Color.clear.onChange(of: rect.minY) {
                            following = rect.maxY <= viewport.size.height + 48
                        }
                    })
                }
                .coordinateSpace(name: "agentScroll")
                .overlay(alignment: .bottom) {
                    if !following {
                        Button {
                            following = true
                            proxy.scrollTo("bottom", anchor: .bottom)
                        } label: {
                            Label("回到最新", systemImage: "arrow.down").font(.caption)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Theme.sheet, in: Capsule()).shadow(color: .black.opacity(0.16), radius: 5)
                        }.buttonStyle(.plain).padding(.bottom, 8)
                    }
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: agent.conversationId) { following = true; proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: agent.messages.last?.id) {
                    if agent.messages.last?.role == .user || agent.messages.last?.navigationApplied != nil { following = true }
                    if following { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: agent.streamingText) { if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: viewport.size.height) { if following { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        }
    }

    @ViewBuilder private var live: some View {
        if agent.streamingText.isEmpty {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text(agent.activeTool.map { "正在\($0)…" } ?? "正在思考…").foregroundStyle(Theme.ink2)
            }
        } else { MarkdownText(text: agent.streamingText) }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.page == .links ? "想怎么整理导航？" : "今天想先看什么？")
                .font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.ink).padding(.bottom, 8)
            let items = model.page == .links ? ["查看菜单栏置顶的网站", "把 Gemini 放在 ChatGPT 后面", "添加 Claude，使用官网图标"] : ["今天有什么要处理的？", "上周我都改了什么？", "哪个需求最可能延期？"]
                + ((agent.modelInfo?.allowsSource ?? false) ? ["某个公共组件被多少个页面用到？"] : [])
            ForEach(items, id: \.self) { item in
                Button { agent.draft = item; inputFocused = true } label: {
                    HStack {
                        Text(item).font(Theme.body).foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "arrow.up.left").foregroundStyle(Theme.ink3)
                    }.padding(13).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).help("填入输入框")
            }
        }.padding(.top, 24)
    }

    private func preview(_ change: NavigationChange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(change.heading, systemImage: change.draft == nil ? "trash" : "safari")
                    .font(.headline).foregroundStyle(change.draft == nil ? Theme.urgent : Theme.accent)
                Spacer()
                Text(agent.navigationChanges.count > 1 ? "待确认 · 共 \(agent.navigationChanges.count) 项" : "待确认")
                    .font(.caption).foregroundStyle(Theme.ink2)
            }
            if change.onlyChangesPin, let old = change.original {
                HStack(spacing: 10) {
                    LinkBadge(link: old, size: 34, prominent: false, allowFetch: false)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(old.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                        Text(old.groupName + " · " + old.displayHost).font(.caption).foregroundStyle(Theme.ink2).lineLimit(1)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Text(old.pinned ? "已置顶" : "未置顶").foregroundStyle(Theme.ink2)
                        Image(systemName: "arrow.right").foregroundStyle(Theme.ink3)
                        Text(old.pinned ? "取消置顶" : "菜单栏置顶").foregroundStyle(Theme.brand).bold()
                    }.font(.system(size: 12)).fixedSize()
                }.help(old.primaryUrl)
            } else {
                ScrollView {
                    if let candidate = change.iconPreview {
                        NavigationIconComparison(original: change.original, candidate: candidate)
                    }
                    Text(verbatim: change.details).font(.system(size: 13)).lineSpacing(3)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: change.iconPreview == nil ? 114 : 208)
            }
            HStack {
                Spacer()
                Button("取消") { agent.resolve(change, apply: false, model: model) }.buttonStyle(SecondaryButtonStyle())
                Button(change.draft == nil ? "确认删除" : "确认应用") {
                    agent.resolve(change, apply: true, model: model)
                }.buttonStyle(PrimaryButtonStyle(danger: change.draft == nil))
            }.disabled(agent.running)
        }.padding(14).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 14)).padding(.horizontal, 14)
    }

    private var input: some View {
        @Bindable var agent = model.agent
        let ready = !pending && !agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            TextField("给助手发消息", text: $agent.draft, axis: .vertical)
                .textFieldStyle(.plain).font(Theme.body).lineLimit(1...5)
                .focused($inputFocused)
                .onSubmit { agent.send(agent.draft, model: model) }
                .padding(.horizontal, 4).padding(.top, 5)
            if let selected = model.requirement(model.selectedRequirementId) {
                Label(selected.title, systemImage: "paperclip").lineLimit(1)
                    .font(.caption).foregroundStyle(Theme.ink2).padding(.leading, 4)
                    .help("随消息发送当前需求 · " + selected.title)
            }
            HStack(spacing: 6) {
                if let info = agent.modelInfo {
                    Image(systemName: "cpu")
                    Text(verbatim: info.name).lineLimit(1).truncationMode(.middle)
                        .help(info.name)
                    Text("·  " + info.effort).fixedSize()
                }
                Spacer()
                if !agent.running {
                    Text(pending ? "请先处理预览" : "↵ 发送").fixedSize()
                }
                Button {
                    if agent.running {
                        agent.stop()
                        if let store = model.store { agent.persistLast(store) }
                    } else { agent.send(agent.draft, model: model) }
                    inputFocused = true
                } label: {
                    Image(systemName: agent.running ? "stop.fill" : "arrow.up")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(agent.running || ready ? Theme.accent : Theme.ink3.opacity(0.48), in: Circle())
                }.buttonStyle(.plain).disabled(!agent.running && !ready).help(agent.running ? "停止" : "发送")
            }.font(.system(size: 12)).foregroundStyle(Theme.ink2).padding(.leading, 4)
        }
        .padding(10).background(Theme.sheet, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(inputFocused ? Theme.brand.opacity(0.52) : Theme.rule))
        .shadow(color: Theme.accent.opacity(0.07), radius: 8, y: 3)
        .padding(14)
    }
}

private struct AgentControlStyle: ButtonStyle {
    var selected = false
    var filled = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let hot = hovering && enabled
        let pressed = configuration.isPressed
        return configuration.label
            .foregroundStyle(selected || hot || filled ? Theme.brand : Theme.ink2)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(pressed ? Theme.brand.opacity(0.18) : selected || hot ? Theme.slateSoft : filled ? Theme.sunk : .clear)
            }
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.14), value: hot)
            .animation(.easeOut(duration: 0.1), value: pressed)
    }
}

private struct AgentHistory: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searching: Bool
    @State private var query = ""
    let deleteCurrent: () -> Void

    var body: some View {
        let agent = model.agent
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = agent.conversations.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
                TextField("搜索会话标题", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let item = items.first { select(item) } }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }.padding(11).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 11))
                .padding(.horizontal, 16).padding(.top, 16)
            if items.isEmpty {
                Text(filter.isEmpty ? "还没有历史会话" : "没有匹配的会话")
                    .foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(items) { item in
                            let current = item.id == agent.conversationId
                            Button { select(item) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: current ? "checkmark.circle.fill" : "bubble.left")
                                        .foregroundStyle(current ? Theme.brand : Theme.ink3).frame(width: 17)
                                    Text(verbatim: item.title).font(Theme.body).lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .foregroundStyle(current ? Theme.brand : Theme.ink)
                                    Spacer(minLength: 0)
                                    Text(current ? "当前" : dateLabel(item.updatedAt))
                                        .font(.caption.monospacedDigit()).fixedSize()
                                        .foregroundStyle(current ? Theme.brand : Theme.ink2)
                                }.padding(.horizontal, 11).padding(.vertical, 12)
                            }.buttonStyle(AgentControlStyle(selected: current)).help(item.title)
                        }
                    }.padding(.horizontal, 12)
                }.id(filter)
            }
            if agent.conversationId != nil {
                Divider()
                Button(action: deleteCurrent) {
                    Label("删除当前会话", systemImage: "trash").font(.system(size: 12))
                        .foregroundStyle(Theme.ink2).padding(8)
                }.buttonStyle(AgentControlStyle()).padding(.bottom, 8)
            }
        }.background(Theme.sheet).onAppear { searching = true }
    }

    private func dateLabel(_ stamp: String) -> String {
        if stamp.hasPrefix(Clock.dayKey()) { return String(stamp.dropFirst(11).prefix(5)) }
        return String(stamp.prefix(10))
    }

    private func select(_ item: AgentJournal.Conversation) {
        guard let store = model.store else { return }
        if model.agent.conversationId != item.id { model.agent.open(item.id, store: store) }
        model.agent.historyVisible = false
    }
}

/// 只在展示层按提问分组，保留发送给模型的完整消息顺序。
struct AgentTurn: Identifiable {
    let id: String
    var question: AgentMessage?
    var steps: [AgentMessage] = []
    var answers: [AgentMessage] = []
    var results: [AgentMessage] = []

    static func group(_ messages: [AgentMessage]) -> [Self] {
        var turns: [Self] = []
        for message in messages {
            if message.role == .user || turns.isEmpty { turns.append(Self(id: message.id)) }
            let i = turns.count - 1
            switch message.role {
            case .user: turns[i].question = message
            case .tool: turns[i].steps.append(message)
            case .assistant:
                guard !message.text.isEmpty else { continue }
                if message.navigationApplied != nil {
                    turns[i].results.append(message)
                } else {
                    turns[i].answers.append(message)
                }
            }
        }
        return turns
    }
}

private struct AgentTurnView: View {
    let turn: AgentTurn
    @State private var expanded = false

    private func processTitle(failed: Bool, resolved: Bool) -> String {
        if failed { return "部分步骤失败 · 共 \(turn.steps.count) 步" }
        if resolved { return "原预览及过程" }
        if turn.steps.isEmpty { return "思考过程" }
        return "执行过程 · \(turn.steps.count) 步"
    }

    var body: some View {
        let failed = turn.steps.contains(where: \.failed)
        let planned = turn.steps.contains { $0.toolName == "plan_navigation" && !$0.failed }
        // 旧对话只有纯文本结果。收起之前的预览，但不把模型文本标成已验证的本地操作。
        let legacy = planned && turn.results.isEmpty && turn.answers.count > 1 &&
            turn.answers.last?.text.range(of: "^已(完成|取消)(修改导航|新增网址|删除网址)「.+」$", options: .regularExpression) != nil
        let resolved = planned && (!turn.results.isEmpty || legacy)
        VStack(alignment: .leading, spacing: 12) {
            if let question = turn.question { AgentMessageRow(message: question).padding(.bottom, 4) }
            let reasons = turn.answers.filter { !$0.reasoning.isEmpty }
            if !turn.steps.isEmpty || !reasons.isEmpty {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: failed ? "exclamationmark.circle" : "list.bullet")
                        Text(processTitle(failed: failed, resolved: resolved))
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 10))
                    }.font(.system(size: 12)).foregroundStyle(failed ? Theme.urgent : Theme.ink2).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if expanded {
                    ForEach(turn.steps) { AgentMessageRow(message: $0) }
                    ForEach(reasons) { answer in
                        Text(verbatim: answer.reasoning).font(.system(size: 12.5)).lineSpacing(4)
                            .foregroundStyle(Theme.ink2).textSelection(.enabled)
                    }
                    if resolved {
                        ForEach(legacy ? Array(turn.answers.dropLast()) : turn.answers) { AgentMessageRow(message: $0) }
                    }
                }
            }
            if !resolved {
                ForEach(turn.answers) { AgentMessageRow(message: $0) }
            } else if legacy, let last = turn.answers.last {
                AgentMessageRow(message: last)
            }
            ForEach(turn.results) { result in
                Label(result.text, systemImage: result.navigationApplied == true ? "checkmark.circle.fill" : "xmark.circle")
                    .font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                    .foregroundStyle(result.navigationApplied == true ? Theme.moss : Theme.ink2)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(result.navigationApplied == true ? Theme.mossSoft : Theme.sunk, in: RoundedRectangle(cornerRadius: 12))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AgentMessageRow: View {
    let message: AgentMessage
    @Environment(AppModel.self) private var model

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.text, forType: .string)
    }

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(verbatim: message.text).font(.system(size: 14)).foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.slateSoft))
                    .contextMenu {
                        Button("复制") { copyText() }
                        Button("填入输入框") { model.agent.draft = message.text }
                    }
            }
        case .tool:
            HStack(spacing: 7) {
                Image(systemName: message.failed ? "exclamationmark.circle" : (message.sensitive ? "doc.text.magnifyingglass" : "magnifyingglass"))
                    .font(.system(size: 12)).foregroundStyle(message.failed ? Theme.urgent : Theme.ink3)
                Text((AgentTools.named(message.toolName)?.label ?? message.toolName) + " · " + message.summary)
                    .font(.system(size: 12.5)).foregroundStyle(message.failed ? Theme.urgent : Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        case .assistant:
            MarkdownText(text: message.text)
                .contextMenu { Button("复制回答") { copyText() } }
        }
    }
}

struct MarkdownText: View {
    let text: String
    var body: some View { ReplyBody(blocks: ReplyBlocks.parse(text)) }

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

struct NavigationIconComparison: View {
    let original: QuickLink?
    let candidate: QuickLink

    var body: some View {
        HStack(spacing: 18) {
            if let original {
                sample(original, label: "当前")
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            sample(candidate, label: "预览")
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func sample(_ link: QuickLink, label: String) -> some View {
        let style = !link.customIcon.isEmpty ? "自定义" : (!link.icon.isEmpty ? link.colorToken.label : (link.usesWebsiteIcon ? "网站自动" : "业务自动"))
        return VStack(spacing: 6) {
            LinkBadge(link: link, size: 46, prominent: true, allowFetch: false)
            Text(label + " · " + style).font(.caption).foregroundStyle(.secondary)
        }
    }
}

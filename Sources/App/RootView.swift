import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 216)
            Rectangle().fill(Color.black.opacity(0.05)).frame(width: 1)
            Group {
                if let error = model.startupError {
                    EmptyNote(symbol: "externaldrive.badge.xmark", title: "数据库打不开", detail: error)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch model.page {
                    case .today: TodayView()
                    case .requirements: RequirementsView()
                    case .worklog: WorklogView()
                    case .report: ReportView()
                    case .repos: ReposView()
                    case .links: LinksView()
                    case .settings: SettingsPage()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper)
            .overlay(alignment: .bottomTrailing) {
                if model.startupError == nil { AgentDock() }
            }
        }
        .background(Theme.paper)
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                HStack(spacing: 8) {
                    Image(systemName: model.toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(model.toastIsError ? Theme.urgent : Theme.moss)
                    Text(toast).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 11).frame(minHeight: 42).frame(maxWidth: 560)
                .background(Capsule().fill(Theme.sheet).shadow(color: .black.opacity(0.12), radius: 16, y: 6))
                .overlay(Capsule().strokeBorder(model.toastIsError ? Theme.urgent.opacity(0.25) : Color.black.opacity(0.05)))
                .padding(.bottom, 28)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.toast)
        .sheet(isPresented: $model.showingNewRequirement) { RequirementEditor(editing: nil) }
        .sheet(item: $model.cancelChoice) { CancelRequirementSheet(choice: $0) }
        .sheet(item: $model.fixingRequirement) { FixSheet(parent: $0) }
        .sheet(isPresented: Binding(get: { model.pendingRelease != nil }, set: { if !$0 && !model.releasing { model.pendingRelease = nil } })) {
            ReleaseConfirmSheet()
        }
        .sheet(isPresented: Binding(get: { model.openReleaseNoteId != nil }, set: { if !$0 { model.openReleaseNoteId = nil } })) {
            if let id = model.openReleaseNoteId { ReleaseNoteSheet(noteId: id) }
        }
        .preferredColorScheme(.light)
        .tint(Theme.accent)
        // 滚动条一律不显示（系统设成"始终显示"也不显示），靠触控板和滚轮滚动
        .scrollIndicators(.never)
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var editingAuthor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 红绿灯按钮占位
            Color.clear.frame(height: 40)
            // 品牌区只放 logo 和名字，一行。作者名在「设置 → 统计」里改；还没填时才在这里提醒一句
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    BrandMark(size: 30)
                    Text("纵览台").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                }
                if model.store != nil && model.author.isEmpty && model.lastRefresh != nil {
                    Button { editingAuthor = true } label: {
                        Label("还没填提交作者名", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.urgent)
                    }
                    .buttonStyle(.plain).help("当量、报工、报表都按这个名字找你的提交")
                    .popover(isPresented: $editingAuthor, arrowEdge: .bottom) { AuthorPopover() }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)

            VStack(spacing: 3) {
                ForEach(Array(Page.allCases.filter { $0 != .settings }.enumerated()), id: \.element) { index, page in
                    NavItem(page: page, badge: badge(for: page), shortcut: index + 1)
                }
            }
            .padding(.horizontal, 10)

            Spacer()
            NavItem(page: .settings, badge: 0, shortcut: 0).padding(.horizontal, 10)
            ScanFooter().padding(12)
        }
        .background(Color(hex: 0xE6E6E3))
    }

    private func badge(for page: Page) -> Int {
        switch page {
        case .today: return model.urgentCount
        case .requirements: return model.requirements.filter(\.isOpen).count
        default: return 0
        }
    }
}

struct NavItem: View {
    @Environment(AppModel.self) private var model
    let page: Page
    let badge: Int
    let shortcut: Int
    @State private var hovering = false

    var body: some View {
        let selected = model.page == page
        Button { model.page = page } label: {
            HStack(spacing: 11) {
                Image(systemName: page.symbol)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Theme.accent : Theme.ink2)
                Text(page.rawValue)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                Spacer()
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(page == .today ? .white : Theme.ink2)
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 19)
                        .background(Capsule().fill(page == .today ? Theme.urgent : Color.black.opacity(0.06)))
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.sheet)
                        .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.black.opacity(0.035))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(shortcut == 0 ? "\(page.rawValue)（⌘,）" : "\(page.rawValue)（⌘\(shortcut)）")
    }
}

/// 同一个白色外壳在面板和入口之间连续变化，内容保持原排版。
struct AgentDock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let showing = model.agent.showing
        GeometryReader { geometry in
            AgentSurface(progress: showing ? 1 : 0, height: min(760, geometry.size.height - 44))
                .animation(reduceMotion ? nil : .smooth(duration: 0.46), value: showing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding([.bottom, .trailing], 12)
        }
    }
}

private struct AgentSurface: View, Animatable {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    var progress: CGFloat
    let height: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(1, max(0, progress))
        let showing = model.agent.showing
        let width = 54 + 366 * p
        let panelHeight = 54 + (height - 54) * p * (0.6 + 0.4 * p)
        let shape = RoundedRectangle(cornerRadius: 19 + 8 * (1 - p) + 45 * sin(.pi * p), style: .circular)
        ZStack {
            if p > 0.48 {
                AgentPanel()
                    .frame(width: 420, height: height)
                    .background(AgentDismissEvents(agent: model.agent))
                    .scaleEffect(min(width / 420, panelHeight / height))
                    .opacity(min(1, (p - 0.48) / 0.42))
                    .allowsHitTesting(showing)
                    .transition(.identity)
            }
            if p < 0.54 {
                AgentRibbon(size: 54, active: model.agent.running, hovering: hovering)
                    .scaleEffect(1 + 1.6 * p)
                    .opacity(min(1, (0.54 - p) * 3.4))
                    .transition(.identity)
            }
        }
        .frame(width: width, height: panelHeight)
        .background(Theme.sheet.opacity(min(1, p * 3)))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.06 * p)))
        .shadow(color: Color(hex: 0xFA4420).opacity(0.24 * (1 - p)), radius: 9, y: 3)
        .shadow(color: .black.opacity(0.12 * p), radius: 6 + 12 * p, y: 3 + 3 * p)
        .overlay {
            if !showing {
                Button { model.agent.toggle(model.store) } label: {
                    Circle().fill(.black.opacity(0.001)).frame(width: 54, height: 54).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityLabel(model.agent.running ? "助手正在处理，点击展开" : "打开助手")
                .help("打开助手（⌘J）")
                .transition(.identity)
            }
        }
        .scaleEffect(hovering && !showing && !reduceMotion ? 1.05 : 1)
        .animation(.easeOut(duration: 0.16), value: hovering)
        .offset(x: -16 * (1 - p), y: -16 * (1 - p))
    }
}

/// 入口与标题共用的动态丝带。
struct AgentRibbon: View {
    let size: CGFloat
    let active: Bool
    var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var origin = Date()
    @State private var basePhase = 0.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tick in
            let elapsed = tick.date.timeIntervalSince(origin)
            let t = reduceMotion ? 0.7 : basePhase + elapsed * (active ? 2.65 : 1.15)
            Canvas { context, bounds in
                let unit = bounds.width / 100
                context.scaleBy(x: unit, y: unit)
                Self.draw(in: &context, time: t, active: active, hovering: hovering)
            }
            .frame(width: size, height: size)
        }
        .onChange(of: active) { old, _ in
            let now = Date()
            basePhase += now.timeIntervalSince(origin) * (old ? 2.65 : 1.15)
            origin = now
        }
        .accessibilityHidden(true)
    }

    private static func draw(in ctx: inout GraphicsContext, time t: Double, active: Bool, hovering: Bool) {
        let breath = sin(t * 1.65)
        let twist = 2.25 + 0.65 * cos(t * 1.15)
        let lift = (active ? 8.3 : 7.2) + 1.25 * breath + (hovering ? 0.7 : 0)
        ctx.translateBy(x: 50, y: 50)
        ctx.rotate(by: .radians(t * 0.38))
        let gradient = Gradient(colors: [0xFF4B1B, 0xFFAF17, 0xFF6320, 0xE50053, 0xAA0644, 0xFF3477, 0xFF4B1B].map { Color(hex: $0) })
        let silk = GraphicsContext.Shading.conicGradient(gradient, center: .zero, angle: .radians(-t * 0.81))

        // 同一条曲面上的经线随半径改变相位，折叠处线条聚拢。
        let count = 32
        for index in 0...count {
            let f = Double(index) / Double(count)
            let phase = f * twist + 0.6 * sin(2.4 * t)
            var path = Path()
            for step in 0..<96 {
                let a = Double(step) * .pi / 48
                let wave = sin(3 * a + phase)
                let ripple = sin(2 * a - t * 1.2 - 2.6 * f)
                let r = 16.0 + 20.0 * f + (0.35 + 0.65 * f) * lift * wave + 1.8 * ripple + breath
                let point = CGPoint(x: r * cos(a), y: r * sin(a))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            let edge = index == 0 || index == count
            ctx.opacity = edge ? 0.96 : 0.36 + 0.21 * sin(.pi * f)
            ctx.stroke(path, with: silk, lineWidth: edge ? 1.5 : 0.86)
        }
    }
}

/// 只监听助手所在窗口，外部点击继续传给原控件，输入法组字和模态窗口优先处理 Esc。
private struct AgentDismissEvents: NSViewRepresentable {
    let agent: AgentController

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.agent = agent }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }

    final class Listener: NSView {
        weak var agent: AgentController?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, let agent = self.agent, agent.showing else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53, !event.isARepeat,
                          (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return event }
                    if agent.historyVisible { agent.historyVisible = false }
                    else { agent.showing = false }
                    return nil
                }
                if !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    agent.showing = false
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct ScanFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.refreshing ? "正在扫描…" : (model.lastRefresh.map { "\($0.formatted(date: .omitted, time: .shortened)) 扫描过" } ?? "还没扫描"))
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2)
                Text(model.nextScanLabel).font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                if let error = model.refreshError {
                    Text(error).font(.system(size: 11)).foregroundStyle(Theme.urgent).lineLimit(2).help(error)
                }
            }
            Spacer(minLength: 4)
            Button { Task { await model.refresh() } } label: {
                // 不用 repeatForever：那种动画在扫描结束后不一定停得下来。只在扫描时按时间算角度，扫完这个视图就没了
                if model.refreshing {
                    TimelineView(.animation) { timeline in
                        let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                        Image(systemName: "arrow.clockwise").rotationEffect(.degrees(turn * 360))
                    }
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(IconButtonStyle(size: 32))
            .disabled(model.refreshing)
            .help("重新扫描（⌘R）")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.7)))
    }
}

struct PendingView: View {
    let title: String
    let symbol: String
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(title)
            EmptyNote(symbol: symbol, title: "这一页还在做", detail: note + "\n旧版纵览台里的功能照常能用。")
                .card()
            Spacer()
        }
        .padding(.horizontal, 36).padding(.top, 34)
    }
}


/// 点侧栏的名字就地改提交作者名。当量、报工、报表都按这个名字精确匹配提交作者。
struct AuthorPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var candidates: [(name: String, projects: [String])] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("提交作者名").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("当量、报工、报表都按这个名字找你的提交，要和提交记录里的作者名一字不差。")
                .font(.system(size: 12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            TextField("比如 张三", text: $name).fieldBox().onSubmit(save)
            if !candidates.isEmpty {
                Text("仓库里配置的名字").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink2)
                ForEach(candidates, id: \.name) { item in
                    Button { name = item.name } label: {
                        HStack(spacing: 8) {
                            Image(systemName: name == item.name ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(name == item.name ? Theme.accent : Theme.ink3)
                            Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Text(item.projects.count > 2 ? "\(item.projects.count) 个项目" : item.projects.joined(separator: "、"))
                                .font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let summary = model.summary, name == model.author, !name.isEmpty {
                Text("按这个名字，本月找到 \(summary.monthCommits) 次提交")
                    .font(.system(size: 12)).foregroundStyle(summary.monthCommits > 0 ? Theme.moss : Theme.amber)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle())
                Button("保存") { save() }.buttonStyle(PrimaryButtonStyle())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear {
            name = model.author
            let projects = model.projects
            Task {
                candidates = await Task.detached { AuthorPopover.configuredNames(projects) }.value
            }
        }
    }

    /// 各仓库 git config user.name（含全局配置）的取值，按名字归并。
    nonisolated static func configuredNames(_ projects: [Project]) -> [(name: String, projects: [String])] {
        let names = ConcurrentMap.run(projects) { p in
            (try? Git.output(p.path, ["config", "user.name"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        var grouped: [String: [String]] = [:], order: [String] = []
        for (project, name) in zip(projects, names) where !name.isEmpty {
            if grouped[name] == nil { order.append(name) }
            grouped[name, default: []].append(project.name)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    private func save() {
        let value = name.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        dismiss()
        guard value != model.author else { return }
        try? model.store?.setSetting("git_author", value)
        model.author = value
        Task { await model.refresh() }
        model.show("已改成「\(value)」，正在重新统计")
    }
}

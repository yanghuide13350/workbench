import SwiftUI
import AppKit

/// 设置页：项目（增删改、分支配置、排序）、AI、统计。⌘, 也打开这里。
struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var tab = Tab.projects

    enum Tab: String, CaseIterable { case projects = "项目", ai = "AI 配置", stats = "统计" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader("设置", subtitle: "项目和分支、AI、统计口径。数据和旧版工作台共用")
                Segmented(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: $tab).frame(width: 360)
                switch tab {
                case .projects: ProjectsSection()
                case .ai: AISection().card(padding: 26)
                case .stats: StatsSection().card(padding: 26)
                }
            }
            .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 40)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: 项目

struct ProjectsSection: View {
    @Environment(AppModel.self) private var model
    @State private var projects: [Project] = []
    @State private var removed: [RemovedProject] = []
    @State private var editing: ProjectDraft?
    @State private var confirmRemove: Project?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionHeader("已添加项目", subtitle: "\(projects.filter { !$0.archived }.count) 个在用" + (projects.contains(where: \.archived) ? " · \(projects.filter(\.archived).count) 个停用" : ""))
                    Button { addProject() } label: { Label("添加项目", systemImage: "plus") }
                        .buttonStyle(PrimaryButtonStyle()).fixedSize()
                }
                .padding(.bottom, 14)
                Text("流程是：需求分支 → 合进测试分支提测 → 合进生产分支发布。新建需求时，分支从「新分支基线」拉出来。")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.ink3).padding(.bottom, 14)
                if projects.isEmpty {
                    EmptyNote(symbol: "folder.badge.plus", title: "还没有项目", detail: "点右上角「添加项目」，选一个本机 Git 仓库的根目录")
                }
                ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { Divider().overlay(Theme.ruleSoft) }
                    ProjectRow(project: project, first: index == 0, last: index == projects.count - 1,
                               move: { move(project, by: $0) },
                               edit: { editing = ProjectDraft(id: project.id, name: project.name, path: project.path,
                                                              testBranch: project.testLine, prodBranch: project.prodLine, baseBranch: project.baseBranch) },
                               toggle: { setArchived(project, !project.archived) },
                               remove: { confirmRemove = project })
                }
            }
            .card()

            if !removed.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader("已移除", subtitle: "30 天内可以恢复，到期删掉工作台里的记录；Git 仓库文件一直不动")
                    ForEach(removed) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink2)
                                Text(item.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text("还剩 \(item.daysLeft) 天").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                            Button("恢复") { restore(item) }.buttonStyle(SecondaryButtonStyle())
                        }
                        .padding(.vertical, 6)
                    }
                }
                .card()
            }
        }
        .task { load() }
        .sheet(item: Binding(get: { editing.map { EditingBox(draft: $0) } }, set: { editing = $0?.draft })) { box in
            ProjectEditor(draft: box.draft) { load(); Task { await model.refresh(); await model.loadBranches() } }
        }
        .confirmationDialog(confirmRemove.map { "移除「\($0.name)」？" } ?? "", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("移除", role: .destructive) { if let p = confirmRemove { remove(p) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不再扫描和统计，需求和备注保留 30 天，期间可以恢复。Git 仓库文件不会动。")
        }
    }

    struct EditingBox: Identifiable { let draft: ProjectDraft; var id: String { "\(draft.id ?? 0)\(draft.path)" } }

    private func load() {
        guard let store = model.store else { return }
        projects = (try? store.projects(includeArchived: true)) ?? []
        removed = (try? store.removedProjects()) ?? []
    }

    private func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选这个仓库"
        panel.message = "选一个本机 Git 仓库的根目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path
        let guess = Store.guessBranches(repo: path)
        editing = ProjectDraft(name: url.lastPathComponent, path: path, testBranch: guess.test, prodBranch: guess.prod, baseBranch: guess.base)
    }

    private func apply(_ label: String, _ action: (Store) throws -> Void) {
        guard let store = model.store else { return }
        do { try action(store); model.show(label); load(); Task { await model.refresh(); await model.loadBranches() } }
        catch { model.show(error.localizedDescription, error: true) }
    }

    private func setArchived(_ project: Project, _ archived: Bool) {
        apply(archived ? "已停用，不再扫描和统计" : "已启用") { try $0.setArchived(project.id, archived) }
    }
    private func remove(_ project: Project) { apply("已移除，30 天内可以恢复") { try $0.removeProject(project.id) } }
    private func restore(_ item: RemovedProject) { apply("已恢复") { try $0.restoreProject(item.id) } }

    private func move(_ project: Project, by delta: Int) {
        guard let index = projects.firstIndex(of: project), projects.indices.contains(index + delta) else { return }
        var ids = projects.map(\.id)
        ids.swapAt(index, index + delta)
        guard let store = model.store else { return }
        do { try store.reorderProjects(ids); load(); Task { await model.refresh() } } catch { model.show(error.localizedDescription, error: true) }
    }
}

struct ProjectRow: View {
    let project: Project
    let first: Bool
    let last: Bool
    let move: (Int) -> Void
    let edit: () -> Void
    let toggle: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 2) {
                Button { move(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(first)
                Button { move(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(last)
            }
            .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink3)
            .opacity(hovering ? 1 : 0.25)
            .help("调整顺序")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(project.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(project.archived ? Theme.ink3 : Theme.ink)
                    if project.archived {
                        Text("已停用").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 7).frame(height: 18).background(Theme.sunk, in: Capsule())
                    }
                }
                Text(project.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink3)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack(spacing: 6) {
                    chip("测试", project.testLine, Theme.amber, Theme.amberSoft)
                    chip("生产", project.prodLine, Theme.moss, Theme.mossSoft)
                    chip("新分支从", project.baseBranch, Theme.ink2, Theme.sunk)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Button("编辑", action: edit).buttonStyle(SecondaryButtonStyle())
                Button(project.archived ? "启用" : "停用", action: toggle).buttonStyle(QuietButtonStyle())
                    .help(project.archived ? "重新参与扫描和统计" : "暂时不扫描、不统计，记录都保留")
                Menu {
                    Button("移除项目…", role: .destructive, action: remove)
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func chip(_ label: String, _ value: String, _ tint: Color, _ soft: Color) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(tint.opacity(0.8))
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(tint)
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 8).frame(height: 22)
        .background(soft, in: Capsule())
    }
}

/// 添加 / 编辑项目：分支从本机已有的里面选，也可以手填。
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ProjectDraft
    let saved: () -> Void
    @State private var branches: [String] = []
    @State private var error: String?
    @State private var warning: String?

    var body: some View {
        DialogFrame(symbol: draft.id == nil ? "folder.badge.plus" : "folder", title: draft.id == nil ? "添加项目" : "编辑项目",
                    subtitle: draft.path, width: 560) {
            VStack(alignment: .leading, spacing: 16) {
                FormField("显示名称") { TextField("", text: $draft.name).fieldBox() }
                FormField("仓库路径", hint: "Git 仓库根目录") {
                    HStack(spacing: 8) {
                        TextField("", text: $draft.path).fieldBox(mono: true)
                        Button("选择…") { choose() }.buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    FormField("测试分支", hint: "提测合进这里") { BranchField(text: $draft.testBranch, options: branches) }
                    FormField("生产分支", hint: "发布合进这里") { BranchField(text: $draft.prodBranch, options: branches) }
                }
                FormField("新分支基线", hint: "新建需求时，开发分支默认从这里拉；一般和生产分支一样") {
                    BranchField(text: $draft.baseBranch, options: branches)
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
        } footer: {
            if let error { Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.urgent).lineLimit(2) }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button(draft.id == nil ? "添加" : "保存") { save() }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
        }
        .task(id: draft.path) { await loadBranches() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: draft.path)
        if panel.runModal() == .OK, let url = panel.url { draft.path = url.path }
    }

    private func loadBranches() async {
        let path = draft.path
        branches = await Task.detached { () -> [String] in
            guard let repo = try? Git.checkedRepo(path),
                  let raw = try? Git.output(repo, ["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads", "refs/remotes/origin"]) else { return [] }
            var seen = Set<String>(), list: [String] = []
            for line in raw.split(separator: "\n") {
                let name = line.hasPrefix("origin/") ? String(line.dropFirst(7)) : String(line)
                if name != "HEAD", name != "origin", seen.insert(name).inserted { list.append(name) }
            }
            let preferred = ["dev", "develop", "test", "master", "main"].filter(seen.contains)
            return preferred + list.filter { !preferred.contains($0) }
        }.value
    }

    private func save() {
        guard let store = model.store else { return }
        let value = draft
        Task {
            let result = await Task.detached { Result { try store.saveProject(value) } }.value
            switch result {
            case .success(let missing):
                model.show(value.id == nil ? "项目已添加" : "已保存")
                if !missing.isEmpty { model.show("已保存，但本机没找到分支：\(missing.joined(separator: "、"))，同步远端后再看看") }
                saved()
                dismiss()
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}

/// 分支输入框：可以手填，右边下拉从本机分支里选。
struct BranchField: View {
    @Binding var text: String
    let options: [String]
    var body: some View {
        HStack(spacing: 0) {
            TextField("", text: $text).textFieldStyle(.plain).font(.system(size: 13.5, design: .monospaced))
            Menu {
                ForEach(options.prefix(80), id: \.self) { name in Button(name) { text = name } }
            } label: { Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(options.isEmpty)
        }
        .padding(.horizontal, 11).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.sunk))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.rule))
    }
}

// MARK: AI

struct AISection: View {
    @Environment(AppModel.self) private var model
    @State private var config = AIConfig()
    @State private var hasKey = false
    @State private var models: [String] = []
    @State private var status: (String, Bool)?
    @State private var busy = false
    @State private var retention = "30"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("AI 配置") {
                if hasKey { Label("已配置", systemImage: "checkmark.seal.fill").font(.system(size: 12.5)).foregroundStyle(Theme.moss) }
            }
            Text("起分支名、整理报表标题、写发版说明用上面这套；助手和它共用接口和密钥，模型和思考强度单独配。配置只存在本机。")
                .font(.system(size: 12.5)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            FormField("接口协议") {
                Segmented(options: [("anthropic", "Anthropic Messages"), ("openai", "OpenAI 兼容")], selection: $config.protocolName).frame(maxWidth: 420)
            }
            FormField("接口地址") { TextField("", text: $config.baseURL, prompt: Text("https://example.com/v1")).fieldBox(mono: true) }
            FormField("模型") {
                HStack(spacing: 8) {
                    BranchField(text: $config.model, options: models)
                    Button { fetchModels() } label: { Label("获取模型列表", systemImage: "arrow.clockwise") }
                        .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                }
            }
            FormField("API 密钥", hint: hasKey ? "已经存了一个密钥，留空就继续用它" : nil) {
                SecureField("", text: $config.apiKey, prompt: Text(hasKey ? "••••••••（不改就留空）" : "输入 API 密钥")).fieldBox()
            }
            FormField("思考模式", hint: "起名、整理标题一般不用深度思考；接口不支持思考参数就选跟随默认") {
                Segmented(options: [("disabled", "关闭"), ("low", "低强度"), ("default", "跟随接口默认")], selection: $config.thinkingMode).frame(maxWidth: 420)
            }
            Text("助手").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).padding(.top, 6)
            FormField("助手用的模型", hint: "留空就和上面用同一个") {
                BranchField(text: $config.agentModel, options: models)
            }
            FormField("思考强度", hint: "越高想得越久，复杂的代码问题用中或高") {
                Segmented(options: [("low", "低"), ("medium", "中"), ("high", "高")], selection: $config.agentThinking).frame(maxWidth: 320)
            }
            FormField("读源码", hint: sourceHint) {
                Toggle(isOn: trustBinding) {
                    Text("这个接口是内部部署的，允许助手把源码发给它").font(.system(size: 14)).foregroundStyle(Theme.ink)
                }
                .toggleStyle(.checkbox)
                .disabled(config.host.isEmpty || config.isLocal)
            }
            FormField("对话记录保留", hint: "超过保留期的对话在下次打开工作台时删掉") {
                Segmented(options: [("30", "30 天"), ("90", "90 天"), ("0", "永久")], selection: $retention).frame(maxWidth: 320)
            }
            HStack(spacing: 10) {
                if let status {
                    Label(status.0, systemImage: status.1 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 12.5)).foregroundStyle(status.1 ? Theme.moss : Theme.urgent).lineLimit(2)
                }
                Spacer()
                Button { test() } label: { HStack(spacing: 6) { if busy { ProgressView().controlSize(.small) }; Text("测试连接") } }
                    .buttonStyle(SecondaryButtonStyle(large: true)).disabled(busy)
                Button("保存") { save() }.buttonStyle(PrimaryButtonStyle(large: true))
            }
        }
        .onAppear(perform: load)
    }

    /// 勾选记下的是当前接口的域名，接口地址一改就不再匹配，自动关闭。
    private var trustBinding: Binding<Bool> {
        Binding(get: { config.allowsSource }, set: { config.trustedHost = $0 ? config.host : "" })
    }

    private var sourceHint: String {
        if config.host.isEmpty { return "先填接口地址" }
        if config.isLocal { return "本机接口，默认可以读源码" }
        return "勾选的是 \(config.host)。只给内部部署的模型打开；以后换了接口地址会自动取消，要重新确认"
    }

    private func load() {
        guard let store = model.store else { return }
        retention = String(AgentJournal.retentionDays(store))
        if !["30", "90", "0"].contains(retention) { retention = "30" }
        var loaded = AI.load(store)
        hasKey = !loaded.apiKey.isEmpty
        loaded.apiKey = ""
        config = loaded
    }

    private func draft() -> AIConfig {
        guard let store = model.store else { return config }
        var value = config
        if value.apiKey.isEmpty { value.apiKey = AI.load(store).apiKey }
        return value
    }

    private func save() {
        guard let store = model.store else { return }
        do {
            try AI.save(store, config)
            try store.setSetting(AgentJournal.retentionKey, retention)
            status = ("已保存", true); load()
        } catch { status = (error.localizedDescription, false) }
    }

    private func test() {
        let value = draft()
        busy = true; status = nil
        Task {
            let result = await Task.detached { Result { try AI.complete(value, system: "只回复两个字：可以", user: "测试连接") } }.value
            busy = false
            switch result {
            case .success(let answer): status = ("连上了，模型回复：\(answer.prefix(30))", true)
            case .failure(let error): status = (error.localizedDescription, false)
            }
        }
    }

    private func fetchModels() {
        let value = draft()
        busy = true
        Task {
            let result = await Task.detached { Result { try AI.models(value) } }.value
            busy = false
            switch result {
            case .success(let list): models = list; status = ("找到 \(list.count) 个模型，点模型框右边的箭头选", true)
            case .failure(let error): status = (error.localizedDescription, false)
            }
        }
    }
}

// MARK: 统计

struct StatsSection: View {
    @Environment(AppModel.self) private var model
    @State private var author = ""
    @State private var target = ""
    @State private var watchDays = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("统计")
            FormField("Git 提交作者名称", hint: "当量、报工、报表都按这个名字找你的提交，要和 git config user.name 一致") {
                TextField("", text: $author).fieldBox().frame(maxWidth: 360)
            }
            FormField("日均当量目标", hint: "今天页的进度条和「每天要做到多少」按它算") {
                TextField("", text: $target).fieldBox().frame(maxWidth: 160)
            }
            FormField("上线后分支观察期（天）", hint: "需求上线后，分支先留这么多天不提示清理，线上有问题可以在原分支上继续修") {
                TextField("", text: $watchDays).fieldBox().frame(maxWidth: 160)
            }
            FormField("数据目录", hint: "和旧版桌面工作台是同一个数据库") {
                HStack {
                    Text(model.store?.dataDirectory ?? "—").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                    Button("在 Finder 里显示") {
                        if let dir = model.store?.dataDirectory { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir) }
                    }
                    .buttonStyle(QuietButtonStyle(color: Theme.accent))
                }
            }
            HStack { Spacer(); Button("保存") { save() }.buttonStyle(PrimaryButtonStyle(large: true)) }
        }
        .onAppear { author = model.author; target = String(Int(model.target)); watchDays = String(model.store?.watchDays ?? 14) }
    }

    private func save() {
        let name = author.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let value = Double(target), value > 0 else { model.show("作者和目标都要填，目标得是正数", error: true); return }
        guard let days = Int(watchDays.trimmingCharacters(in: .whitespaces)), (0...365).contains(days) else {
            model.show("观察期填 0 到 365 之间的天数", error: true); return
        }
        try? model.store?.setSetting("branch_watch_days", String(days))
        try? model.store?.setSetting("git_author", name)
        try? model.store?.setSetting("equivalent_target", String(Int(value.rounded())))
        Task { await model.refresh() }
        model.show("已保存，正在重新统计")
    }
}

import SwiftUI
import AppKit
import Observation

enum Page: String, CaseIterable, Identifiable {
    case today = "今天", requirements = "需求", worklog = "报工", report = "报表", repos = "仓库", links = "导航", settings = "设置"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .requirements: return "checklist"
        case .worklog: return "text.badge.checkmark"
        case .report: return "tablecells"
        case .repos: return "arrow.triangle.branch"
        case .links: return "safari"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var store: Store?
    var startupError: String?
    var page: Page = .today
    var selectedRequirementId: String?

    var author = ""
    var target: Double = 300
    var projects: [Project] = []
    var summary: Equivalent.Summary?
    var month: Worklog.Month?
    var requirements: [Requirement] = []
    var links: [QuickLink] = []
    var linkGroups: [String] = Store.defaultLinkGroups
    var pinnedLinks: [QuickLink] { links.filter(\.pinned) }
    var todayItems: [Today.Item] = []
    /// 今天页「助手看过了」：扫描完按规则算出来的几条提醒。
    var suggestions: [Suggestions.Item] = []
    /// 从别的页面跳到仓库页时要选中的分类（外层 Optional 表示有没有请求）。
    var requestedBranchCategory: BranchCategory?? = nil

    var refreshing = false
    var lastRefresh: Date?
    var refreshError: String?
    var toast: String?
    var toastIsError = false

    private var scanTimer: Timer?
    private var completedSlots: Set<String> = []
    let agent = AgentController()

    init() {
        do {
            store = try Store()
            // 助手的对话记录过了保留期就删
            if let store {
                AgentJournal.purge(store)
                try? ReleaseNotes.pruneExpired(store: store)
                _ = try? store.pruneExpiredClosed()
                links = (try? store.links()) ?? []
                linkGroups = store.linkGroups()
            }
        } catch {
            startupError = error.localizedDescription
        }
    }

    var pace: Today.Pace? {
        guard let summary, !projects.isEmpty else { return nil }
        return Today.pace(summary: summary, target: target)
    }

    var headline: String { Today.headline(author: author, pace: pace) }

    var todayKey: String { Clock.dayKey() }

    var todayCommits: [Worklog.Commit] { month?.commits(on: todayKey) ?? [] }

    var urgentCount: Int { todayItems.filter { $0.tone != .info }.count }

    func requirement(_ id: String?) -> Requirement? {
        guard let id else { return nil }
        return requirements.first { $0.id == id }
    }

    // MARK: 刷新

    private var requirementRead = 0
    var refreshingRequirementBoard = false

    func refresh() async {
        guard let store, !refreshing else { return }
        refreshing = true
        requirementRead += 1
        let read = requirementRead
        // 后台扫描时别被系统的 App Nap 降速
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "扫描本机仓库")
        defer { refreshing = false; ProcessInfo.processInfo.endActivity(activity) }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Snapshot, Error> in
            Result {
                try? ReleaseNotes.pruneExpired(store: store)
                _ = try? store.pruneExpiredClosed()
                return try Snapshot.load(store)
            }
        }.value
        switch result {
        case .success(let snapshot):
            author = snapshot.author
            target = snapshot.target
            projects = snapshot.projects
            summary = snapshot.summary
            month = snapshot.month
            if read == requirementRead {
                requirements = snapshot.requirements
                if let id = selectedRequirementId, !requirements.contains(where: { $0.id == id }) {
                    selectedRequirementId = nil
                }
            }
            refreshError = (snapshot.summary.errors + snapshot.month.errors).first
            lastRefresh = Date()
            rebuildToday()
            await refreshHeads()
            // 分支扫描放后面：今天页先出来，「助手看过了」等分支扫完再补上
            Task { await loadBranches() }
        case .failure(let error):
            refreshError = error.localizedDescription
        }
    }

    func rebuildSuggestions() {
        suggestions = branches.isEmpty && branchesLoadedAt == nil ? [] : Suggestions.make(requirements: requirements, branches: branches)
    }

    func open(_ suggestion: Suggestions.Item) {
        switch suggestion.action {
        case .requirement(let id):
            selectedRequirementId = id
            page = .requirements
        case .branches(let category):
            requestedBranchCategory = .some(category)
            page = .repos
        }
    }

    /// 「问助手」：打开面板，直接把问题发出去。
    func ask(_ question: String) {
        if !agent.showing { agent.toggle(store) }
        agent.newConversation()
        agent.send(question, model: self)
    }

    func rebuildToday() {
        let copied = store?.setting("worklog_copied_date") ?? ""
        todayItems = Today.items(requirements: requirements, todayCommits: todayCommits.count, worklogCopiedOn: copied)
        rebuildSuggestions()
        // 待办数只在侧栏"今天"上显示，Dock 图标不挂角标，免得一直打扰
        NSApp?.dockTile.badgeLabel = nil
    }

    /// 只重算需求（改期、关闭之后），不重跑当量。
    func reloadRequirements(notify: Bool = false) async {
        guard let store else { return }
        requirementRead += 1
        let read = requirementRead
        let projects = self.projects
        let result = await Task.detached {
            _ = try? store.pruneExpiredClosed()
            return Result { try store.requirements(projects: projects) }
        }.value
        guard read == requirementRead else { return }
        switch result {
        case .success(let items):
            requirements = items
            if let id = selectedRequirementId, !requirements.contains(where: { $0.id == id }) {
                selectedRequirementId = nil
            }
            rebuildToday()
            if notify { show("需求状态已刷新") }
        case .failure(let error):
            if notify { show(error.localizedDescription, error: true) }
        }
    }

    func reloadLinks() {
        guard let store else { return }
        links = (try? store.links()) ?? []
        linkGroups = store.linkGroups()
    }

    func links(forProject projectId: Int) -> [QuickLink] {
        links.filter { $0.projectIds.contains(projectId) }
    }

    func openURL(_ raw: String) {
        guard let normalized = QuickLink.normalizedURL(raw), let url = URL(string: normalized) else {
            show("无效的网址：\(raw)", error: true)
            return
        }
        if !NSWorkspace.shared.open(url) {
            show("没能打开浏览器：\(normalized)", error: true)
        }
    }

    func refreshRequirementBoard() async {
        guard !refreshingRequirementBoard, !refreshing, store != nil else { return }
        refreshingRequirementBoard = true
        defer { refreshingRequirementBoard = false }
        await reloadRequirements(notify: true)
        await refreshHeads()
    }

    // MARK: 操作

    @discardableResult
    func perform(_ label: String, _ action: @escaping @Sendable (Store) throws -> Void) async -> Bool {
        guard let store else { return false }
        let result = await Task.detached { Result { try action(store) } }.value
        switch result {
        case .success:
            show(label)
            await reloadRequirements()
            return true
        case .failure(let error):
            show(error.localizedDescription, error: true)
            return false
        }
    }

    // MARK: 切分支

    /// 各项目主工作区当前停在哪个分支上：projectId → 分支名。
    var currentBranches: [Int: String] = [:]
    var switchingRequirementId: String?
    /// 正在给哪个已上线的需求记一笔修复（弹窗）。
    var fixingRequirement: Requirement?

    /// 挂在这个需求下面、还没结束的修复记录。
    func openFix(of requirement: Requirement) -> Requirement? {
        requirement.followUpFixes(in: requirements).first(where: \.isOpen)
    }
    var switchPrompt: SwitchPrompt?

    enum SwitchPrompt: Identifiable {
        case dirty(Requirement, [String])
        case elsewhere(Requirement, String)
        var id: String {
            switch self {
            case .dirty(let r, _): return "dirty-" + r.id
            case .elsewhere(let r, _): return "elsewhere-" + r.id
            }
        }
    }

    func isCurrent(_ requirement: Requirement) -> Bool {
        !requirement.branchName.isEmpty && currentBranches[requirement.projectId] == requirement.branchName
    }

    func refreshHeads() async {
        let projects = self.projects.filter { !$0.archived }
        let heads = await Task.detached { () -> [Int: String] in
            let names = ConcurrentMap.run(projects) { Checkout.currentBranch($0.path) ?? "" }
            return Dictionary(uniqueKeysWithValues: zip(projects.map(\.id), names).filter { !$0.1.isEmpty })
        }.value
        currentBranches = heads
    }

    /// 卡片上的「切过去」：先检查，有修改或分支在别处就问一句，否则直接切。
    func switchBranch(_ requirement: Requirement, stash: Bool = false) async {
        guard let project = project(requirement.projectId), !requirement.branchName.isEmpty,
              switchingRequirementId == nil else { return }
        switchingRequirementId = requirement.id
        defer { switchingRequirementId = nil }
        let branch = requirement.branchName
        let checked = await Task.detached { Result { try Checkout.check(project, branch: branch) } }.value
        switch checked {
        case .failure(let error):
            show(error.localizedDescription, error: true); return
        case .success(.current):
            show("已经在 \(branch) 上了"); return
        case .success(.elsewhere(let path)):
            switchPrompt = .elsewhere(requirement, path); return
        case .success(.dirty(let files)) where !stash:
            switchPrompt = .dirty(requirement, files); return
        default: break
        }
        let result = await Task.detached { Result { try Checkout.run(project, branch: branch, stash: stash) } }.value
        switch result {
        case .success(let message): show(message)
        case .failure(let error): show(error.localizedDescription, error: true)
        }
        await refreshHeads()
    }

    // MARK: 需求编辑与上线

    var showingNewRequirement = false
    var refreshWorklog = UUID()

    // 报表和仓库的数据放在模型里，切页面回来不用重新生成
    var report: TaskReport.Report?
    var reportSelection: Set<Int> = []
    var reportBusy = ""
    var reportPeriod = ReportView.Period.week
    var reportStart = Equivalent.weekStart(Date())
    var reportEnd = Date()
    var reportProjectId = 0
    var reportFilter: ReportView.Filter?
    var reportOperation = UUID()
    var branches: [BranchInfo] = []
    var branchErrors: [String] = []
    var branchesLoading = false
    var branchesLoadedAt: Date?

    func loadBranches() async {
        guard let store, !branchesLoading else { return }
        branchesLoading = true
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "扫描分支")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let projects = self.projects
        let results = await Task.detached { () -> [(Project, Result<[BranchInfo], Error>)] in
            let all = ConcurrentMap.run(projects) { p in Result { try Branches.scan(store: store, project: p) } }
            return Array(zip(projects, all))
        }.value
        var items: [BranchInfo] = [], errors: [String] = []
        for (project, result) in results {
            switch result {
            case .success(let list): items += list
            case .failure(let error): errors.append("\(project.name)：\(error.localizedDescription)")
            }
        }
        branches = items
        branchErrors = errors
        branchesLoadedAt = Date()
        branchesLoading = false
        rebuildSuggestions()
    }
    /// 回到窗口时调用：各仓库检出的分支和上次扫描时不一样（在终端或 IDE 里切过分支），就重新扫描分支。
    /// 只读一次 worktree 列表，没变化时不重扫。
    func refreshBranchesIfHeadsChanged() async {
        guard !branches.isEmpty, !branchesLoading else { return }
        let projects = self.projects
        let known = Dictionary(grouping: branches.filter(\.checkedOut), by: \.projectId).mapValues { Set($0.map(\.name)) }
        let changed = await Task.detached { () -> Bool in
            let now = ConcurrentMap.run(projects) { p in Set(((try? Checkout.worktrees(p.path)) ?? []).compactMap(\.branch)) }
            return zip(projects, now).contains { project, heads in heads != (known[project.id] ?? []) }
        }.value
        if changed { await loadBranches() }
    }

    var pendingRelease: (requirement: Requirement, action: BranchAction)?
    var releasing = false
    struct CancelChoice: Identifiable {
        let requirement: Requirement
        let project: Project
        let branch: BranchInfo
        var id: String { requirement.id }
    }
    var cancelChoice: CancelChoice?
    private var preparingClose = false

    func requestClose(_ requirement: Requirement, as state: ClosedState) async {
        guard let store, !preparingClose else { return }
        preparingClose = true
        defer { preparingClose = false }
        if state == .cancelled, !requirement.branchName.isEmpty, let project = project(requirement.projectId) {
            do {
                if let branch = try await Task.detached(operation: {
                    try Branches.cancellationBranch(store: store, requirement: requirement, project: project)
                }).value {
                    cancelChoice = CancelChoice(requirement: requirement, project: project, branch: branch)
                    return
                }
            } catch {
                // 即使仓库离线，仍可取消需求；无法核实的分支留在原处。
                let reason = error.localizedDescription
                await perform("需求已取消；分支未处理：" + reason) { try $0.close(requirement, as: state) }
                return
            }
        }
        await perform("已标为" + state.rawValue) { try $0.close(requirement, as: state) }
    }

    func confirmCancel(_ choice: CancelChoice, scope: Branches.Scope?) async {
        guard let store else { return }
        do {
            let result = try await Task.detached {
                try store.close(choice.requirement, as: .cancelled)
                return scope.map { Branches.deleteAfterCancellation(store: store, project: choice.project, branch: choice.branch,
                                                                    scope: $0, requirementId: choice.id) }
            }.value
            await reloadRequirements()
            if scope != nil { await loadBranches() }
            show("需求已取消" + (result.map { "；" + $0.message } ?? ""), error: result?.ok == false)
        } catch { show(error.localizedDescription, error: true) }
        cancelChoice = nil
    }

    func openReleaseNote(for requirement: Requirement) async {
        guard let store else { return }
        do {
            openReleaseNoteId = try await Task.detached { try ReleaseNotes.open(store: store, requirement: requirement) }.value
        } catch { show(error.localizedDescription, error: true) }
    }

    var openReleaseNoteId: String?

    func project(_ id: Int) -> Project? { projects.first { $0.id == id } }

    /// 提测 = 合进测试分支；发布 = 合进生产分支。都要再确认一次。
    func target(of action: BranchAction, in project: Project) -> String {
        action == .submit ? project.testLine : project.prodLine
    }

    func confirmRelease(_ requirement: Requirement, _ action: BranchAction) {
        pendingRelease = (requirement, action)
    }

    func runRelease() async {
        guard let store, let pending = pendingRelease, let project = project(pending.requirement.projectId) else { return }
        releasing = true
        let target = target(of: pending.action, in: project)
        let source = pending.requirement.branchName
        // 以界面看到的提交为准：中途有新提交就停
        let result = await Task.detached { () -> Result<Release.Outcome, Error> in
            Result {
                let state = Workflow.state(project, branch: source, snapshot: try Workflow.snapshot(project))
                return try Release.run(store: store, project: project, source: source, target: target, expectedOid: state.oid)
            }
        }.value
        releasing = false
        pendingRelease = nil
        switch result {
        case .success(let outcome):
            show(outcome.warning.isEmpty ? "已合进 \(outcome.target) 并推送" : outcome.warning, error: !outcome.warning.isEmpty)
            if let note = outcome.releaseNoteId { openReleaseNoteId = note }
            await reloadRequirements()
            await refreshHeads()
        case .failure(let error):
            show(error.localizedDescription, error: true)
        }
    }

    func copyWorklog() {
        let text = Worklog.reportText(todayCommits)
        guard !text.isEmpty else { show("今天还没有提交"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        try? store?.setSetting("worklog_copied_date", todayKey)
        rebuildToday()
        show("报工内容已复制，\(todayCommits.count) 条提交")
    }

    /// 底部提示条。error 为 true 显示警告图标，多停一会儿，方便看清原因。
    func show(_ message: String, error: Bool = false) {
        toast = message
        toastIsError = error
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(error ? 4 : 2.5))
            if toast == message { toast = nil }
        }
    }

    // MARK: 定时扫描

    /// 工作日 09:30、13:30、16:00 各扫一次。不卡整分钟：过了某个时段还没扫就补一次，
    /// 电脑休眠、窗口在后台都不会漏。应用常驻菜单栏，关掉窗口也照样扫。
    static let slots = ["09:30", "13:30", "16:00"]

    /// 侧栏底部的一句话：下一次自动扫描在什么时候。
    var nextScanLabel: String {
        let now = Date()
        let today = Clock.dayKey(now)
        let c = Clock.calendar.dateComponents([.hour, .minute], from: now)
        let time = String(format: "%02d:%02d", c.hour!, c.minute!)
        if WorkCalendar.isWorkday(today), let slot = Self.slots.first(where: { $0 > time }) { return "下次自动扫描 \(slot)" }
        var day = Clock.addDays(today, 1)
        for _ in 0..<10 where !WorkCalendar.isWorkday(day) { day = Clock.addDays(day, 1) }
        let label = day == Clock.addDays(today, 1) ? "明天" : String(day.dropFirst(5))
        return "下次自动扫描 \(label) \(Self.slots[0])"
    }

    func startSchedule() {
        markPastSlotsDone()
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkSchedule() }
        }
    }

    private func currentSlotKey(_ now: Date = Date()) -> String? {
        let key = Clock.dayKey(now)
        guard WorkCalendar.isWorkday(key) else { return nil }
        let c = Clock.calendar.dateComponents([.hour, .minute], from: now)
        let time = String(format: "%02d:%02d", c.hour!, c.minute!)
        guard let slot = Self.slots.last(where: { $0 <= time }) else { return nil }
        return key + " " + slot
    }

    private func markPastSlotsDone() {
        if let slot = currentSlotKey() { completedSlots.insert(slot) }
    }

    private func checkSchedule() async {
        guard let slot = currentSlotKey(), !completedSlots.contains(slot), !refreshing else { return }
        completedSlots.insert(slot)
        await refresh()
    }
}

/// 一次刷新读到的全部数据，在后台线程里组装。
struct Snapshot: Sendable {
    let author: String
    let target: Double
    let projects: [Project]
    let summary: Equivalent.Summary
    let month: Worklog.Month
    let requirements: [Requirement]

    static func load(_ store: Store) throws -> Snapshot {
        let projects = try store.projects()
        let author = store.author
        let now = Date()
        var summary = Equivalent.Summary()
        var month = Worklog.Month(key: String(Clock.dayKey(now).prefix(7)))
        var requirements: [Requirement] = []
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        // 停用的项目也计入当量
        let allProjects = (try? store.projects(includeArchived: true)) ?? projects
        group.enter(); queue.async { summary = Equivalent.summary(projects: allProjects, author: author, now: now); group.leave() }
        group.enter(); queue.async { month = Worklog.month(month.key, projects: projects, author: author); group.leave() }
        var requirementError: Error?
        group.enter(); queue.async {
            do { requirements = try store.requirements(projects: projects) } catch { requirementError = error }
            group.leave()
        }
        group.wait()
        if let requirementError { throw requirementError }
        return Snapshot(author: author, target: store.target, projects: projects, summary: summary, month: month,
                        requirements: requirements)
    }
}

import SwiftUI
import AppKit

/// 仓库：按分类看分支，勾选后批量清理；删了能在回收站恢复；手动同步远端。
struct ReposView: View {
    @Environment(AppModel.self) private var model
    @State private var category: BranchCategory? = .cleanable
    @State private var query = ""
    @State private var projectId = 0
    @State private var selection: Set<String> = []
    // 风琴式：同一时间只展开一个项目，默认全部收起
    @State private var expanded: Int?
    @State private var detailId: String?
    @State private var confirming = false
    @State private var keeping = false
    @State private var keepReason = ""
    @State private var showingBin = false
    @State private var syncing = false
    // 筛选结果缓存：只在数据或筛选条件变化时重算，勾选、悬停不会触发全量过滤
    @State private var groups: [BranchGroup] = []
    @State private var counts: [BranchCategory: Int] = [:]
    @State private var cleanableTotal = 0

    struct BranchGroup: Identifiable {
        let project: Project
        let rows: [BranchInfo]
        let selectable: [String]
        var id: Int { project.id }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader("仓库", subtitle: "\(model.projects.count) 个项目 · \(model.branches.count) 个分支 · \(cleanableTotal) 个可清理"
                           + (model.branchesLoadedAt.map { " · \($0.formatted(date: .omitted, time: .shortened)) 扫描" } ?? "")) {
                    HStack(spacing: 10) {
                        Button { showingBin = true } label: { Label("回收站", systemImage: "trash") }
                            .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                        Button { Task { await sync() } } label: {
                            HStack(spacing: 6) {
                                if syncing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.triangle.2.circlepath") }
                                Text("同步远端")
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize().disabled(syncing)
                        .help("对所有项目跑 git fetch --prune，只更新本机的 origin/* 记录，不动工作区和本地分支")
                    }
                }
                filters
                list
            }
            .padding(.horizontal, 32).padding(.top, 34)
            .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let id = detailId, let branch = model.branches.first(where: { $0.id == id }) {
                BranchDetail(branch: branch) { detailId = nil }
                    .frame(width: 380)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) { if !selection.isEmpty { selectionBar.padding(.bottom, 22) } }
        .animation(.easeOut(duration: 0.2), value: detailId)
        .task {
            if let requested = model.requestedBranchCategory { category = requested; model.requestedBranchCategory = nil }
            if model.branches.isEmpty { await model.loadBranches() } else { await model.refreshBranchesIfHeadsChanged() }
            rebuild()
        }
        // 在终端或 IDE 里切了分支再回来，「正在用」跟着更新，不会删的时候才发现不能删
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshBranchesIfHeadsChanged() }
        }
        .onChange(of: model.branchesLoadedAt) { _, _ in rebuild() }
        .onChange(of: category) { _, _ in selection = []; rebuild() }
        .onChange(of: projectId) { _, _ in rebuild() }
        .onChange(of: query) { _, _ in rebuild() }
        .sheet(isPresented: $confirming) {
            DeleteBranchesSheet(branches: model.branches.filter { selection.contains($0.id) }) { done in
                selection.subtract(done)
            }
        }
        .sheet(isPresented: $showingBin) { RecoveryBinSheet() }
    }

    private func rebuild() {
        let all = model.branches
        let scoped = projectId == 0 ? all : all.filter { $0.projectId == projectId }
        var tally: [BranchCategory: Int] = [:]
        for branch in scoped { tally[branch.category, default: 0] += 1 }
        counts = tally
        cleanableTotal = all.reduce(0) { $0 + ($1.category == .cleanable ? 1 : 0) }
        let q = query.trimmingCharacters(in: .whitespaces)
        let rows = scoped.filter { branch in
            (category == nil || branch.category == category)
                && (q.isEmpty || branch.name.localizedCaseInsensitiveContains(q) || branch.purpose.localizedCaseInsensitiveContains(q)
                    || (branch.requirementTitle ?? "").localizedCaseInsensitiveContains(q))
        }
        let byProject = Dictionary(grouping: rows, by: \.projectId)
        groups = model.projects.compactMap { project in
            guard let items = byProject[project.id], !items.isEmpty else { return nil }
            return BranchGroup(project: project, rows: items, selectable: items.filter { $0.category.deletable }.map(\.id))
        }
        if let id = expanded, !groups.contains(where: { $0.id == id }) { expanded = nil }
        if !q.isEmpty || projectId != 0 { expanded = groups.first?.id }
        let visible = Set(rows.map(\.id))
        selection = selection.intersection(visible)
        if let id = detailId, !all.contains(where: { $0.id == id }) { detailId = nil }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(BranchCategory.allCases, id: \.self) { item in
                        Button { category = item } label: {
                            HStack(spacing: 6) { Text(item.rawValue); Text("\(counts[item] ?? 0)").monospacedDigit().opacity(0.75) }
                        }
                        .buttonStyle(ChipButtonStyle(selected: category == item))
                        .help(item.hint)
                    }
                    Button { category = nil } label: {
                        HStack(spacing: 6) { Text("全部"); Text("\(counts.values.reduce(0, +))").monospacedDigit().opacity(0.75) }
                    }
                    .buttonStyle(ChipButtonStyle(selected: category == nil))
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    TextField("搜索分支、用途或需求", text: $query).textFieldStyle(.plain).font(.system(size: 13.5))
                }
                .padding(.horizontal, 11).frame(height: 34)
                .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
                SelectField(options: [(0, "全部项目")] + model.projects.map { ($0.id, $0.name) }, selection: $projectId, height: 34, onSheet: true)
                    .frame(width: 200)
                if let category {
                    Text(category.hint).font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                Spacer()
            }
        }
    }

    @ViewBuilder private var list: some View {
        if model.branchesLoading && model.branches.isEmpty {
            EmptyNote(symbol: "hourglass", title: "正在扫描本机仓库…").card()
        } else if groups.isEmpty {
            EmptyNote(symbol: "checkmark.seal", title: category == .cleanable ? "没有可清理的分支" : "没有符合条件的分支",
                      detail: model.branchErrors.first).card()
        } else {
            ScrollViewReader { proxy in
            ScrollView {
                // 真正的懒加载：每一行都是 LazyVStack 的直接子项，只画屏幕上能看到的；分组标题滚动时吸顶
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if !model.branchErrors.isEmpty {
                        Label(model.branchErrors.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(Theme.urgent).padding(.bottom, 10)
                    }
                    ForEach(groups) { group in
                        Section {
                            if expanded == group.id {
                                ForEach(group.rows) { branch in
                                    BranchRow(branch: branch, selected: selection.contains(branch.id), current: detailId == branch.id,
                                              last: branch.id == group.rows.last?.id) {
                                        if selection.contains(branch.id) { selection.remove(branch.id) } else { selection.insert(branch.id) }
                                    } open: { detailId = branch.id }
                                }
                            }
                            Color.clear.frame(height: 14)
                        } header: {
                            groupHeader(group).id("group-\(group.id)")
                        }
                    }
                }
                .padding(.bottom, selection.isEmpty ? 30 : 100)
            }
            .onChange(of: expanded) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("group-\(id)", anchor: .top) }
            }
            }
        }
    }

    private func groupHeader(_ group: BranchGroup) -> some View {
        let open = expanded == group.id
        let allPicked = !group.selectable.isEmpty && group.selectable.allSatisfy { selection.contains($0) }
        return HStack(spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.2)) { expanded = open ? nil : group.id } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(group.project.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    CountPill(count: group.rows.count)
                    let picked = group.rows.filter { selection.contains($0.id) }.count
                    if picked > 0 {
                        Text("已选 \(picked)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.urgent)
                    }
                    if !open, let newest = group.rows.compactMap(\.modified).max() {
                        Text("最近一个 \(Clock.dayKey(newest))").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            let projectLinks = model.links(forProject: group.project.id)
            if projectLinks.count == 1, let single = projectLinks.first, !single.isDualEnv {
                Button { model.openURL(single.primaryUrl) } label: {
                    Label("打开网页", systemImage: "arrow.up.right")
                }
                .buttonStyle(QuietButtonStyle(color: Theme.ink2))
                .help(single.primaryUrl)
            } else if !projectLinks.isEmpty {
                Menu {
                    ForEach(projectLinks) { link in
                        if link.isDualEnv {
                            Button("\(link.title) · 测试") { model.openURL(link.url) }
                            Button("\(link.title) · 生产") { model.openURL(link.prodUrl) }
                        } else {
                            Button(link.title) { model.openURL(link.primaryUrl) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "safari").font(.system(size: 11.5))
                        Text("关联入口")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if !group.selectable.isEmpty {
                Button(allPicked ? "取消全选" : "全选这组 \(group.selectable.count) 个") {
                    if allPicked { selection.subtract(group.selectable) } else { selection.formUnion(group.selectable) }
                }
                .buttonStyle(QuietButtonStyle(color: Theme.accent))
            }
        }
        .padding(.horizontal, 18).frame(height: 50)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: open ? 0 : 16,
                                   bottomTrailingRadius: open ? 0 : 16, topTrailingRadius: 16, style: .continuous)
                .fill(Theme.sheet)
        )
        .overlay(alignment: .bottom) { if open { Rectangle().fill(Theme.ruleSoft).frame(height: 1) } }
        .background(Theme.paper)   // 吸顶时遮住下面滚过去的行
    }

    private var selectionBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selection.count) 个分支").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
            Button("取消选择") { selection = [] }.buttonStyle(QuietButtonStyle())
            Divider().frame(height: 22)
            // 不想删、又不想它一直出现在可清理里（比如远端存档）：标成保留
            Button { keepReason = "远端存档，先不删"; keeping = true } label: { Label("保留…", systemImage: "pin") }
                .buttonStyle(SecondaryButtonStyle()).fixedSize()
                .help("填个保留原因，这些分支以后归到「保留」，不再出现在可清理里")
                .popover(isPresented: $keeping, arrowEdge: .top) { keepPopover }
            Button { confirming = true } label: { Label("删除…", systemImage: "trash") }
                .buttonStyle(PrimaryButtonStyle(danger: true)).fixedSize()
        }
        .padding(.horizontal, 18).frame(height: 54)
        .background(Capsule().fill(Theme.sheet).shadow(color: .black.opacity(0.16), radius: 20, y: 8))
        .overlay(Capsule().strokeBorder(Color.black.opacity(0.06)))
    }

    private var keepPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("保留 \(selection.count) 个分支").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("以后归到「保留」，不会再出现在可清理里。想删的时候，在分支详情里把保留原因清空就行。")
                .font(.system(size: 12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            FormField("保留原因") { TextField("", text: $keepReason).fieldBox().onSubmit(keep) }
            HStack {
                Spacer()
                Button("取消") { keeping = false }.buttonStyle(SecondaryButtonStyle())
                Button("保留") { keep() }.buttonStyle(PrimaryButtonStyle())
                    .disabled(keepReason.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18).frame(width: 340)
    }

    private func keep() {
        let reason = keepReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store = model.store, !reason.isEmpty else { return }
        let chosen = model.branches.filter { selection.contains($0.id) }
        do {
            // 保留原用途备注，只写保留原因
            for branch in chosen {
                try Branches.saveNote(store: store, projectId: branch.projectId, branch: branch.name, purpose: branch.purpose, keepReason: reason)
            }
            keeping = false
            selection = []
            model.show("已保留 \(chosen.count) 个分支")
            Task { await model.loadBranches() }
        } catch { model.show(error.localizedDescription, error: true) }
    }

    private func sync() async {
        syncing = true
        let projects = model.projects
        let errors = await Task.detached { Branches.fetch(projects) }.value
        syncing = false
        model.show(errors.isEmpty ? "远端同步好了，正在重新扫描" : "有 \(errors.count) 个项目没同步成功：\(errors[0])", error: !errors.isEmpty)
        await model.loadBranches()
        await model.refresh()
    }
}

struct BranchRow: View {
    let branch: BranchInfo
    let selected: Bool
    let current: Bool
    var last = false
    let toggle: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if branch.category.deletable {
                Button(action: toggle) { CheckBox(on: selected) }.buttonStyle(.plain).frame(width: 22)
            } else {
                Circle().fill(color.opacity(0.8)).frame(width: 7, height: 7).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(branch.name).font(.system(size: 13.5, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink).lineLimit(1)
                    if hovering {
                        Button {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(branch.name, forType: .string)
                        } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("复制分支名")
                    }
                }
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 10)
            gates
            Text(branch.location).font(.system(size: 11.5)).foregroundStyle(Theme.ink3).frame(width: 74, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(branch.modified.map { Clock.dayKey($0) } ?? "—").font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.ink2)
                Text(branch.daysIdle.map { $0 == 0 ? "今天" : "\($0) 天前" } ?? "").font(.system(size: 11.5)).foregroundStyle((branch.daysIdle ?? 0) >= 60 ? Theme.amber : Theme.ink3)
            }
            .frame(width: 84, alignment: .trailing)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink3.opacity(hovering ? 1 : 0.35))
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(current ? Theme.mossSoft.opacity(0.6) : (hovering ? Theme.sunk.opacity(0.7) : .clear))
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.ruleSoft).frame(height: 1).padding(.leading, 52) } }
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: last ? 16 : 0,
                                   bottomTrailingRadius: last ? 16 : 0, topTrailingRadius: 0, style: .continuous)
                .fill(Theme.sheet)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
    }

    private var color: Color {
        switch branch.category {
        case .cleanable: return Theme.moss
        case .watching: return Theme.amber
        case .orphan: return Theme.amber
        case .active: return Theme.slate
        case .kept, .mainline: return Theme.ink3
        case .inUse: return Theme.accent
        }
    }

    private var subtitle: String {
        if let title = branch.requirementTitle { return "需求：" + title }
        if !branch.keepReason.isEmpty { return "保留：" + branch.keepReason }
        if !branch.purpose.isEmpty { return branch.purpose }
        return branch.subject
    }

    private var gates: some View {
        HStack(spacing: 4) {
            gate("测", branch.inTest, "测试分支")
            gate("产", branch.inProd, "生产分支")
        }
    }

    private func gate(_ mark: String, _ value: Bool?, _ label: String) -> some View {
        Text(value == nil ? "?" : mark)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(value == true ? .white : Theme.ink3)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(value == true ? Theme.moss : Theme.sunk))
            .help(value == nil ? "\(label)不存在，没法判断" : (value! ? "提交已经在\(label)里" : "还没进\(label)"))
    }
}

struct BranchDetail: View {
    @Environment(AppModel.self) private var model
    let branch: BranchInfo
    let close: () -> Void
    @State private var commits: [(sha: String, subject: String, author: String, date: String)] = []
    @State private var purpose = ""
    @State private var keepReason = ""
    @State private var deleting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(branch.projectName).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(IconButtonStyle(size: 28))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(branch.name).font(.system(size: 17, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text(branch.category.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 9).frame(height: 22).background(Theme.mossSoft, in: Capsule())
                        Text(branch.category.hint).font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(2)
                    }
                }
                VStack(spacing: 0) {
                    fact("位置", "\(branch.location) · \(branch.sync)")
                    Divider().overlay(Theme.ruleSoft)
                    fact("测试分支", branch.inTest == nil ? "不存在" : (branch.inTest! ? "已合进" : "没合进"))
                    Divider().overlay(Theme.ruleSoft)
                    fact("生产分支", branch.inProd == nil ? "不存在" : (branch.inProd! ? "已合进" : "没合进"))
                    Divider().overlay(Theme.ruleSoft)
                    fact("最后提交", (branch.modified.map { Clock.dayKey($0) } ?? "—") + (branch.daysIdle.map { "（\($0) 天前）" } ?? ""))
                    if let title = branch.requirementTitle {
                        Divider().overlay(Theme.ruleSoft)
                        fact("需求", title)
                    }
                }
                .padding(.horizontal, 14)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    Text("备注").font(.system(size: 15, weight: .semibold))
                    FormField("这个分支在做什么") { TextField("", text: $purpose, axis: .vertical).lineLimit(1...3).fieldBox() }
                    FormField("保留原因", hint: "填了以后不会被列为可清理") { TextField("", text: $keepReason).fieldBox() }
                    HStack {
                        Spacer()
                        Button("保存备注") { save() }.buttonStyle(SecondaryButtonStyle())
                            .disabled(purpose == branch.purpose && keepReason == branch.keepReason)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("最近提交").font(.system(size: 15, weight: .semibold))
                    if commits.isEmpty { Text("正在读取…").font(.system(size: 13)).foregroundStyle(Theme.ink3) }
                    ForEach(commits, id: \.sha) { commit in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(commit.subject).font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(2)
                            HStack(spacing: 8) {
                                Text(commit.author); Text(commit.date).monospacedDigit()
                                Text(String(commit.sha.prefix(8))).font(.system(size: 11, design: .monospaced))
                            }
                            .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(22)
        }
        .background(Theme.sheet)
        .overlay(alignment: .leading) { Rectangle().fill(Color.black.opacity(0.06)).frame(width: 1) }
        .task(id: branch.id + branch.tipOid) {
            purpose = branch.purpose; keepReason = branch.keepReason
            guard let project = model.project(branch.projectId) else { return }
            let target = branch
            commits = await Task.detached { (try? Branches.recentCommits(project: project, branch: target)) ?? [] }.value
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.ink3).frame(width: 66, alignment: .leading)
            Text(value).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink).textSelection(.enabled)
            Spacer()
        }
        .frame(minHeight: 40)
    }

    private func save() {
        guard let store = model.store else { return }
        do {
            try Branches.saveNote(store: store, projectId: branch.projectId, branch: branch.name, purpose: purpose, keepReason: keepReason)
            model.show("备注已保存")
            Task { await model.loadBranches() }
        } catch { model.show(error.localizedDescription, error: true) }
    }
}

/// 批量删除确认：说清楚删哪些、删到哪，输入数量确认。逐个删，逐个核对。
struct DeleteBranchesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let branches: [BranchInfo]
    let finished: (Set<String>) -> Void
    @State private var scope = Branches.Scope.local
    @State private var typed = ""
    @State private var running = false
    @State private var progress = 0
    @State private var results: [Branches.DeleteOutcome] = []

    var body: some View {
        if results.isEmpty {
            confirmation
        } else {
            BranchDeletionResult(results: results)
        }
    }

    private var confirmation: some View {
        let withRemote = branches.filter { $0.remoteOid != nil }.count
        let localOnly = branches.filter { $0.localOid != nil }.count
        return DialogFrame(symbol: "trash.fill", title: "删除 \(branches.count) 个分支", subtitle: "删之前每个都会重新核对一遍，都会留恢复点",
                    tint: Theme.urgent, soft: Theme.urgentSoft, width: 560) {
            VStack(alignment: .leading, spacing: 16) {
                Segmented(options: [(Branches.Scope.local, "只删本地（\(localOnly) 个有本地）"), (.all, "本地和远端（\(withRemote) 个有远端）")], selection: $scope)
                let watching = branches.filter { $0.category == .watching }.count
                if watching > 0 {
                    Label("其中 \(watching) 个刚上线还在观察期，确定线上没问题、不会再在原分支上修了再删", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
                Text(scope == .local ? "只删本机的分支，origin 上的不动。只有远端的分支会跳过。"
                                     : "同时删除 origin 上的同名分支。远端用提交租约删，服务器上的分支变了就拒绝。")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                let leftBehind = branches.filter { $0.localOid != nil && $0.remoteOid != nil }.count
                if scope == .local && leftBehind > 0 {
                    Label("其中 \(leftBehind) 个 origin 上也有，只删本地的话，删完它们还会留在列表里，显示成「仅远端」。要一起删就选「本地和远端」",
                          systemImage: "info.circle.fill")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(branches) { branch in
                            HStack {
                                Text(branch.name).font(.system(size: 12.5, design: .monospaced)).lineLimit(1)
                                Spacer()
                                if scope == .local && branch.localOid != nil && branch.remoteOid != nil {
                                    Text("远端会留下").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.amber)
                                } else if scope == .local && branch.localOid == nil {
                                    Text("只有远端，跳过").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.ink3)
                                }
                                Text(branch.projectName).font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(height: 150)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                FormField("输入 \(branches.count) 确认") { TextField("", text: $typed).fieldBox() }
                if running {
                    ProgressView(value: Double(progress), total: Double(branches.count))
                    Text("正在删除 \(progress)/\(branches.count)…").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                }
            }
            .padding(24)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).disabled(running).keyboardShortcut(.cancelAction)
            Button("删除") { Task { await run() } }
                .buttonStyle(PrimaryButtonStyle(danger: true, large: true))
                .disabled(running || typed.trimmingCharacters(in: .whitespaces) != String(branches.count))
        }
        .interactiveDismissDisabled(running)
    }

    private func run() async {
        guard let store = model.store else { return }
        running = true
        var outcomes: [Branches.DeleteOutcome] = []
        for branch in branches {
            guard let project = model.project(branch.projectId) else { continue }
            if scope == .local && branch.localOid == nil {
                outcomes.append(.init(project: project, name: branch.name, ok: false, message: "只有远端分支，选了只删本地，跳过"))
            } else {
                let chosen = scope
                outcomes.append(await Task.detached {
                    Branches.delete(store: store, project: project, name: branch.name, expectedLocal: branch.localOid,
                                    expectedRemote: branch.remoteOid, scope: chosen)
                }.value)
            }
            progress += 1
        }
        results = outcomes
        running = false
        finished(Set(outcomes.filter(\.ok).map(\.branchId)))
        await model.loadBranches()
    }
}

private struct BranchDeletionResult: View {
    @Environment(\.dismiss) private var dismiss
    let results: [Branches.DeleteOutcome]

    var body: some View {
        let failed = results.filter { !$0.ok }
        let kept = results.filter { $0.ok && $0.remoteLeft }
        let deleted = results.count - failed.count
        let title = failed.isEmpty ? "已删除 \(deleted) 个分支" : "已删除 \(deleted) 个分支，\(failed.count) 个未删除"
        DialogFrame(symbol: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    title: title, tint: failed.isEmpty ? Theme.moss : Theme.amber,
                    soft: failed.isEmpty ? Theme.mossSoft : Theme.amberSoft) {
            VStack(alignment: .leading, spacing: 16) {
                if !failed.isEmpty || !kept.isEmpty {
                    let details = VStack(alignment: .leading, spacing: 6) {
                        ForEach(failed, id: \.branchId) { result in
                            Text(result.project.name + " · " + result.name).font(.system(size: 12.5, design: .monospaced))
                            Text(result.message).foregroundStyle(Theme.urgent)
                        }
                        if !kept.isEmpty {
                            Text("以下 \(kept.count) 个分支只删除了本地版本，列表中仍会显示为「仅远端」。")
                            ForEach(kept, id: \.branchId) {
                                Text($0.project.name + " · " + $0.name).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.amber)
                            }
                            Text("如需删除 origin 上的同名分支，请重新勾选并选择「本地和远端」。")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    ViewThatFits(in: .vertical) {
                        details
                        ScrollView { details }.frame(height: 180)
                    }
                    .frame(maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if deleted > 0 {
                    Label("可在回收站中将已删除的分支恢复到本地。", systemImage: "arrow.uturn.backward.circle")
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        } footer: {
            Spacer()
            Button("完成") { dismiss() }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
        }
    }
}

/// 回收站：工作台删过的分支都留了恢复点，在这里重建本地分支。
struct RecoveryBinSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var items: [RecoveryItem] = []
    @State private var loading = true
    @State private var names: [String: String] = [:]

    var body: some View {
        DialogFrame(symbol: "trash", title: "回收站", subtitle: "恢复会重建本地分支；远端要恢复的话，建好后自己 push", width: 620) {
            Group {
                if loading {
                    EmptyNote(symbol: "hourglass", title: "正在读取恢复点…")
                } else if items.isEmpty {
                    EmptyNote(symbol: "trash", title: "回收站是空的")
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(items) { item in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        if item.branchName.isEmpty {
                                            TextField("旧版删的，没记名字，填一个", text: Binding(get: { names[item.id] ?? "" }, set: { names[item.id] = $0 }))
                                                .fieldBox(mono: true).frame(maxWidth: 280)
                                        } else {
                                            Text(item.branchName).font(.system(size: 13.5, weight: .medium, design: .monospaced))
                                        }
                                        Text("\(item.projectName) · \(item.subject)").font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
                                        Text("删于 \(item.deletedAt.prefix(16).replacingOccurrences(of: "T", with: " ")) · \(String(item.oid.prefix(8)))")
                                            .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.ink3)
                                    }
                                    Spacer()
                                    Button("恢复") { restore(item) }.buttonStyle(SecondaryButtonStyle())
                                        .disabled(item.branchName.isEmpty && (names[item.id] ?? "").isEmpty)
                                }
                                .padding(.vertical, 10)
                                Divider().overlay(Theme.ruleSoft)
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                }
            }
            .frame(height: 420)
        } footer: {
            Text("\(items.count) 个恢复点").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
            Spacer()
            Button("关闭") { dismiss() }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
        }
        .task { await load() }
    }

    private func load() async {
        guard let store = model.store else { return }
        let projects = model.projects
        items = await Task.detached { (try? Branches.recovery(store: store, projects: projects)) ?? [] }.value
        loading = false
    }

    private func restore(_ item: RecoveryItem) {
        guard let store = model.store, let project = model.project(item.projectId) else { return }
        let name = item.branchName.isEmpty ? (names[item.id] ?? "") : item.branchName
        do {
            try Branches.restore(store: store, project: project, item: item, as: name)
            model.show("已恢复本地分支 \(name)")
            Task { await load(); await model.loadBranches() }
        } catch { model.show(error.localizedDescription, error: true) }
    }
}

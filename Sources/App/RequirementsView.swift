import SwiftUI
import AppKit

struct RequirementsView: View {
    private enum BoardMode: Hashable { case open, shipped }

    private struct ShippedProjectGroup: Identifiable {
        let projectId: Int
        let projectName: String
        let items: [Requirement]
        var id: Int { projectId }
    }

    private struct ShippedMonthGroup: Identifiable {
        let monthKey: String
        let title: String
        let totalCount: Int
        let projects: [ShippedProjectGroup]
        var id: String { monthKey }
    }

    @Environment(AppModel.self) private var model
    @State private var mode: BoardMode = .open
    @State private var showClosed = false
    @State private var query = ""
    @State private var openProjectId = 0
    @State private var shippedProjectId = 0

    private let stages: [Stage] = [.todo, .developing, .testing]

    var body: some View {
        let today = Clock.dayKey()
        let recent = Clock.addDays(today, -45)...today
        let projects = Set(model.projects.map(\.id))
        let open = model.requirements.filter { $0.isOpen && projects.contains($0.projectId) }
        let groups = Dictionary(grouping: open, by: \.projectId)
        let activeProjects = model.projects.filter { groups[$0.id] != nil }
        let shipped = model.requirements.filter {
            $0.stage == .shipped && projects.contains($0.projectId) && recent.contains($0.effectiveReleaseDate)
        }
        let shippedByProject = Dictionary(grouping: shipped, by: \.projectId)
        let shippedProjects = model.projects.filter { shippedByProject[$0.id] != nil }
        let rows = open.filter(matchesOpenBoard).sorted { ($0.releaseDate, $0.id) < ($1.releaseDate, $1.id) }
        let columns = Dictionary(grouping: rows, by: \.stage)
        let shippedMatches = shipped.filter {
            (shippedProjectId == 0 || $0.projectId == shippedProjectId) && $0.matchesRequirementSearch(query)
        }.sorted {
            if $0.effectiveReleaseDate != $1.effectiveReleaseDate { return $0.effectiveReleaseDate > $1.effectiveReleaseDate }
            if $0.shippedAt != $1.shippedAt { return $0.shippedAt > $1.shippedAt }
            return $0.id < $1.id
        }
        let monthGroups = groupShippedByMonth(shippedMatches, today: today)
        GeometryReader { geometry in
            let inlineDetail = geometry.size.width >= 1040
            let listWidth = geometry.size.width - (inlineDetail && model.selectedRequirementId != nil ? 380 : 0)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    let late = open.filter { $0.releaseDate < today }.count
                    let subtitle = mode == .open
                        ? "进行中 \(open.count) 项" + (late > 0 ? " · 逾期 \(late) 项" : "")
                        : "最近 45 天上线 \(shipped.count) 项" + (shippedProjects.isEmpty ? "" : " · \(shippedProjects.count) 个项目")
                    if listWidth >= 740 {
                        PageHeader("需求", subtitle: subtitle) { toolbar() }
                    } else {
                        PageHeader("需求", subtitle: subtitle)
                        toolbar()
                    }
                    if listWidth >= 620 {
                        HStack(spacing: 10) {
                            modeSwitcher(openCount: open.count, shippedCount: shipped.count)
                            Rectangle().fill(Theme.rule).frame(width: 1, height: 18)
                            projectFilterRow(activeProjects: activeProjects, openGroups: groups,
                                             shippedProjects: shippedProjects, shippedGroups: shippedByProject,
                                             openCount: open.count, shippedCount: shipped.count, today: today)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            modeSwitcher(openCount: open.count, shippedCount: shipped.count)
                            projectFilterRow(activeProjects: activeProjects, openGroups: groups,
                                             shippedProjects: shippedProjects, shippedGroups: shippedByProject,
                                             openCount: open.count, shippedCount: shipped.count, today: today)
                        }
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if mode == .open {
                                let width = listWidth - 48
                                let roomy = width >= 748
                                let minimum = stages.reduce(CGFloat(28)) { $0 + (columns[$1] == nil ? 104 : 190) }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 14) {
                                        ForEach(stages, id: \.self) { stage in
                                            column(stage, list: columns[stage] ?? [], roomy: roomy)
                                        }
                                    }.frame(width: max(width, minimum), alignment: .leading)
                                }
                                if showClosed { closedList(projects: projects) }
                            } else {
                                shippedBoard(monthGroups, totalShipped: shipped.count)
                            }
                        }.padding(.bottom, 26)
                    }
                }
                .padding(.horizontal, 24).padding(.top, 34)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if inlineDetail { detail }
            }
            .overlay(alignment: .trailing) { if !inlineDetail { detail } }
        }
        .onAppear {
            if let selected = model.requirement(model.selectedRequirementId), selected.stage == .shipped {
                mode = .shipped
            }
        }
        .onChange(of: activeProjects.map(\.id)) { _, ids in
            if openProjectId != 0 && !ids.contains(openProjectId) { openProjectId = 0 }
        }
        .onChange(of: shippedProjects.map(\.id)) { _, ids in
            if shippedProjectId != 0 && !ids.contains(shippedProjectId) { shippedProjectId = 0 }
        }
        .animation(.easeOut(duration: 0.2), value: model.selectedRequirementId)
        // 在终端或 IDE 里切了分支，回到窗口时「当前」标记跟着更新
        .task { await model.refreshHeads() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshHeads() }
        }
        .alert(item: Binding(get: { model.switchPrompt }, set: { model.switchPrompt = $0 })) { prompt in
            switch prompt {
            case .dirty(let requirement, let files):
                let list = files.prefix(5).joined(separator: "\n") + (files.count > 5 ? "\n…还有 \(files.count - 5) 个" : "")
                return Alert(title: Text("工作区有 \(files.count) 个文件没提交"),
                             message: Text("先暂存（git stash）再切到 \(requirement.branchName)？之后用 git stash pop 拿回来。\n\n" + list),
                             primaryButton: .default(Text("暂存并切过去")) { Task { await model.switchBranch(requirement, stash: true) } },
                             secondaryButton: .cancel(Text("先不切")))
            case .elsewhere(let requirement, let path):
                return Alert(title: Text("\(requirement.branchName) 在另一个工作区里"),
                             message: Text("它已经在这个目录检出了，直接去那里开发：\n\(path)"),
                             primaryButton: .default(Text("在访达中打开")) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) },
                             secondaryButton: .cancel(Text("知道了")))
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let item = model.requirement(model.selectedRequirementId) {
            RequirementDetail(requirement: item)
                .id(item.id)
                .frame(width: 380)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private func matchesOpenBoard(_ item: Requirement) -> Bool {
        (openProjectId == 0 || openProjectId == item.projectId) && item.matchesRequirementSearch(query)
    }

    private func modeSwitcher(openCount: Int, shippedCount: Int) -> some View {
        HStack(spacing: 2) {
            modeButton(.open, title: "进行中", count: openCount, dot: nil)
            modeButton(.shipped, title: "已上线", count: shippedCount, dot: Theme.stageColor(.shipped))
        }
        .padding(3)
        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.ruleSoft))
        .fixedSize()
    }

    private func modeButton(_ target: BoardMode, title: String, count: Int, dot: Color?) -> some View {
        let selected = mode == target
        return Button {
            withAnimation(.easeOut(duration: 0.16)) { mode = target }
        } label: {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                Text("\(count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? Theme.ink2 : Theme.ink3)
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.sheet)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func projectFilterRow(activeProjects: [Project], openGroups: [Int: [Requirement]],
                                  shippedProjects: [Project], shippedGroups: [Int: [Requirement]],
                                  openCount: Int, shippedCount: Int, today: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if mode == .open {
                    projectChip(nil, count: openCount, overdue: false, selection: $openProjectId)
                    ForEach(activeProjects) { project in
                        let items = openGroups[project.id] ?? []
                        projectChip(project, count: items.count, overdue: items.contains { $0.releaseDate < today }, selection: $openProjectId)
                    }
                } else {
                    projectChip(nil, count: shippedCount, overdue: false, selection: $shippedProjectId)
                    ForEach(shippedProjects) { project in
                        let items = shippedGroups[project.id] ?? []
                        projectChip(project, count: items.count, overdue: false, selection: $shippedProjectId)
                    }
                }
            }
        }
    }

    private func projectChip(_ project: Project?, count: Int, overdue: Bool, selection: Binding<Int>) -> some View {
        let id = project?.id ?? 0
        return Button { selection.wrappedValue = id } label: {
            HStack(spacing: 6) {
                if project != nil { ProjectDot(id: id) }
                Text(project?.name ?? "全部")
                Text("\(count)").monospacedDigit()
                if overdue { Circle().fill(Theme.urgent).frame(width: 5, height: 5).accessibilityLabel("有逾期需求") }
            }
        }.buttonStyle(ChipButtonStyle(selected: selection.wrappedValue == id))
    }

    private func toolbar() -> some View {
        HStack(spacing: 8) {
            RequirementSearchField(query: $query).frame(minWidth: 140, idealWidth: 180, maxWidth: 220)
            Button { Task { await model.refreshRequirementBoard() } } label: {
                if model.refreshingRequirementBoard { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(IconButtonStyle(size: 34)).accessibilityLabel("刷新需求").help("刷新需求状态和当前分支")
            .disabled(model.refreshingRequirementBoard || model.refreshing || model.store == nil)
            if mode == .open {
                Button { withAnimation(.easeOut(duration: 0.16)) { showClosed.toggle() } } label: {
                    Image(systemName: showClosed ? "archivebox.fill" : "archivebox")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(showClosed ? .white : Theme.ink2)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(showClosed ? Theme.accent : Theme.sheet))
                        .overlay(Circle().strokeBorder(showClosed ? Color.clear : Theme.rule))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showClosed ? "隐藏已关闭" : "已关闭")
                .help(showClosed ? "隐藏已关闭需求" : "查看最近 \(Store.closedRetentionDays) 天已关闭的需求")
            }
            Button { model.showingNewRequirement = true } label: { Label("新建需求", systemImage: "plus") }
                .buttonStyle(PrimaryButtonStyle(large: true)).fixedSize()
        }
    }

    private func column(_ stage: Stage, list: [Requirement], roomy: Bool) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Theme.stageColor(stage)).frame(width: 8, height: 8)
                Text(stage.rawValue).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    .lineLimit(1).fixedSize()
                CountPill(count: list.count).fixedSize()
                Spacer()
            }
            .padding(.horizontal, 4).padding(.bottom, 2)
            ForEach(list) { requirement in
                RequirementCard(requirement: requirement, selected: requirement.id == model.selectedRequirementId, showsProjectName: openProjectId == 0)
                    .onTapGesture { model.selectedRequirementId = requirement.id }
            }
            if list.isEmpty {
                Text("空")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            }
        }
        // 地方够时三列等宽，空列不缩，不然有卡片的列会被撑得特别宽
        .frame(minWidth: roomy ? 220 : (list.isEmpty ? 84 : 170),
               maxWidth: !roomy && list.isEmpty ? 84 : .infinity, alignment: .topLeading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.025)))
    }

    private func closedList(projects: Set<Int>) -> some View {
        let items = model.requirements
            .filter { $0.stage == .closed && projects.contains($0.projectId) && matchesOpenBoard($0) }
            .sorted { ($0.closedAt, $0.updatedAt, $0.id) > ($1.closedAt, $1.updatedAt, $1.id) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader("已关闭", subtitle: "最近 \(Store.closedRetentionDays) 天手动关闭的需求，到期自动彻底删除")
            if items.isEmpty {
                Text("最近 \(Store.closedRetentionDays) 天没有已关闭的需求")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                    ForEach(items) { requirement in
                        RequirementCard(requirement: requirement, selected: requirement.id == model.selectedRequirementId, fillHeight: true, showsProjectName: openProjectId == 0)
                            .onTapGesture { model.selectedRequirementId = requirement.id }
                    }
                }
            }
        }
    }

    private func groupShippedByMonth(_ items: [Requirement], today: String) -> [ShippedMonthGroup] {
        let currentYear = String(today.prefix(4))
        let byMonth = Dictionary(grouping: items) { String($0.effectiveReleaseDate.prefix(7)) }
        let projectOrder = Dictionary(uniqueKeysWithValues: model.projects.enumerated().map { ($0.element.id, $0.offset) })
        return byMonth.keys.sorted(by: >).map { monthKey in
            let monthItems = byMonth[monthKey] ?? []
            let byProject = Dictionary(grouping: monthItems, by: \.projectId)
            let projectGroups = byProject.keys.sorted {
                (projectOrder[$0] ?? Int.max, $0) < (projectOrder[$1] ?? Int.max, $1)
            }.compactMap { pid -> ShippedProjectGroup? in
                guard let groupItems = byProject[pid], let first = groupItems.first else { return nil }
                return ShippedProjectGroup(projectId: pid, projectName: first.projectName, items: groupItems)
            }
            return ShippedMonthGroup(monthKey: monthKey, title: monthTitle(monthKey, currentYear: currentYear),
                                     totalCount: monthItems.count, projects: projectGroups)
        }
    }

    private func monthTitle(_ monthKey: String, currentYear: String) -> String {
        let parts = monthKey.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return monthKey }
        let year = String(parts[0])
        return year == currentYear ? "\(month) 月" : "\(year) 年 \(month) 月"
    }

    private func shippedBoard(_ monthGroups: [ShippedMonthGroup], totalShipped: Int) -> some View {
        let gridColumns = [GridItem(.adaptive(minimum: 230), spacing: 12)]
        return Group {
            if monthGroups.isEmpty {
                EmptyNote(symbol: "checkmark.circle",
                          title: totalShipped == 0 ? "最近 45 天没有上线的需求" : "没有匹配的已上线需求")
                    .padding(.top, 24)
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(monthGroups) { month in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Text(month.title)
                                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.ink)
                                CountPill(count: month.totalCount)
                                if shippedProjectId == 0 && month.projects.count > 1 {
                                    Text("\(month.projects.count) 个项目")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.ink3)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 4)

                            if shippedProjectId == 0 {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(month.projects) { project in
                                        VStack(alignment: .leading, spacing: 10) {
                                            HStack(spacing: 7) {
                                                ProjectDot(id: project.projectId)
                                                Text(project.projectName)
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(Theme.ink2)
                                                CountPill(count: project.items.count)
                                                Spacer()
                                                if month.projects.count > 1 {
                                                    Button("只看此项目") { shippedProjectId = project.projectId }
                                                        .buttonStyle(QuietButtonStyle(color: Theme.ink3))
                                                }
                                            }
                                            .padding(.horizontal, 2)
                                            LazyVGrid(columns: gridColumns, spacing: 12) {
                                                ForEach(project.items) { requirement in
                                                    ShippedRequirementCard(requirement: requirement,
                                                                           selected: requirement.id == model.selectedRequirementId)
                                                        .onTapGesture { model.selectedRequirementId = requirement.id }
                                                }
                                            }
                                        }
                                        .padding(12)
                                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.025)))
                                    }
                                }
                            } else {
                                LazyVGrid(columns: gridColumns, spacing: 12) {
                                    ForEach(month.projects.flatMap(\.items)) { requirement in
                                        ShippedRequirementCard(requirement: requirement,
                                                               selected: requirement.id == model.selectedRequirementId)
                                            .onTapGesture { model.selectedRequirementId = requirement.id }
                                    }
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.025)))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 卡片上的分支按钮：已经停在这个分支上显示「当前」，否则「切过去」；还没关联分支的显示「建分支」。
/// 卡片窄的时候只留图标（由卡片决定）。
struct BranchSwitchControl: View {
    @Environment(AppModel.self) private var model
    let requirement: Requirement
    var showText = true
    @State private var linking = false

    var body: some View {
        Group {
            if model.isCurrent(requirement) {
                chip("当前", "checkmark", Theme.moss, Theme.mossSoft, showText: showText)
                .help("工作区现在就在 \(requirement.branchName) 上")
            } else {
                Button {
                    if requirement.branchName.isEmpty { linking = true }
                    else { Task { await model.switchBranch(requirement) } }
                } label: {
                    let empty = requirement.branchName.isEmpty
                    SwitchChip(text: empty ? "建分支" : "切过去", symbol: empty ? "plus" : "arrow.triangle.branch",
                               busy: model.switchingRequirementId == requirement.id, showText: showText)
                }
                .buttonStyle(.plain)
                .help(requirement.branchName.isEmpty ? "建一个分支并切过去" : "切到 \(requirement.branchName)，直接开始写")
            }
        }
        .sheet(isPresented: $linking) { LinkBranchSheet(requirement: requirement, switchAfter: true) }
    }

    private func chip(_ text: String, _ symbol: String, _ tint: Color, _ soft: Color, showText: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            if showText { Text(text).font(.system(size: 12, weight: .semibold)) }
        }
        .foregroundStyle(tint).lineLimit(1).fixedSize()
        .padding(.horizontal, showText ? 8 : 6).frame(height: 24)
        .background(soft, in: Capsule())
    }
}

/// 「切过去」按钮的外观：平时是浅底灰字，鼠标移上去变成深色实心。
struct SwitchChip: View {
    let text: String
    let symbol: String
    let busy: Bool
    let showText: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if busy { ProgressView().controlSize(.mini).tint(hovering ? .white : Theme.ink2) }
            else { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
            if showText { Text(text).font(.system(size: 12, weight: .semibold)) }
        }
        .foregroundStyle(hovering ? .white : Theme.ink2).lineLimit(1).fixedSize()
        .padding(.horizontal, showText ? 9 : 6).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.accent : Theme.sunk))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(hovering ? Color.clear : Theme.rule))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct RequirementCard: View {
    @Environment(AppModel.self) private var model
    let requirement: Requirement
    let selected: Bool
    /// 放在网格里时撑满整行高度，同一行的卡片一样高。
    var fillHeight = false
    var showsProjectName = true
    @State private var hovering = false

    var body: some View {
        let days = Clock.daysBetween(Clock.dayKey(), requirement.releaseDate) ?? 0
        let overdue = requirement.isOpen && days < 0
        let soon = requirement.isOpen && !overdue && days <= 3
        VStack(alignment: .leading, spacing: 9) {
            if showsProjectName {
                HStack(spacing: 5) {
                    ProjectDot(id: requirement.projectId)
                    Text(requirement.projectName).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink2).lineLimit(1)
                }
            }
            Text(requirement.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            // 卡片窄（详情打开时）放不下就逐级让：先收按钮文字，再去日历图标，最后去「几天后」标签
            ViewThatFits(in: .horizontal) {
                footer(days: days, overdue: overdue, soon: soon, chipText: true, calendarIcon: true, showTag: true)
                footer(days: days, overdue: overdue, soon: soon, chipText: false, calendarIcon: true, showTag: true)
                footer(days: days, overdue: overdue, soon: soon, chipText: false, calendarIcon: false, showTag: true)
                footer(days: days, overdue: overdue, soon: soon, chipText: false, calendarIcon: false, showTag: false)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sheet)
                .shadow(color: .black.opacity(hovering || selected ? 0.09 : 0.04), radius: hovering || selected ? 10 : 3, y: hovering || selected ? 4 : 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? Theme.accent : Color.black.opacity(0.04), lineWidth: selected ? 1.5 : 1))
        .overlay(alignment: .leading) {
            if overdue { RoundedRectangle(cornerRadius: 2).fill(Theme.urgent).frame(width: 3).padding(.vertical, 12) }
        }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func footer(days: Int, overdue: Bool, soon: Bool, chipText: Bool, calendarIcon: Bool, showTag: Bool) -> some View {
        // 已上线的显示实际上线那天，没上线的显示计划上线日
        let shipped = requirement.stage == .shipped
        let date = String(requirement.effectiveReleaseDate.dropFirst(5)) + (shipped ? " 上线" : "")
        return HStack(spacing: 6) {
            Group {
                if calendarIcon {
                    Label(date, systemImage: shipped ? "checkmark.circle" : "calendar").labelStyle(.titleAndIcon)
                } else {
                    Text(date)
                }
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(overdue ? Theme.urgent : Theme.ink2)
            .lineLimit(1).fixedSize()
            if showTag && overdue {
                tag("逾期 \(-days) 天", Theme.urgent, Theme.urgentSoft)
            } else if showTag && soon {
                tag(days == 0 ? "今天上线" : "\(days) 天后", Theme.amber, Theme.amberSoft)
            }
            Spacer(minLength: 0)
            if requirement.isOpen && requirement.presence != .missing && requirement.presence != .unreadable {
                BranchSwitchControl(requirement: requirement, showText: chipText)
            }
            if requirement.isOpen && (requirement.presence == .missing || requirement.presence == .unreadable) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.urgent)
                    .help(requirement.stageReason)
            } else if !requirement.actions.isEmpty {
                Image(systemName: requirement.actions.contains(.release) ? "paperplane.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.stageColor(requirement.stage))
                    .help(requirement.actions.contains(.release) ? "可以发布" : "可以提测")
            }
        }
    }

    private func tag(_ text: String, _ tint: Color, _ soft: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).frame(height: 18).background(soft, in: Capsule())
    }
}

private enum TimelineEntry: Identifiable {
    case event(RequirementEvent, Date)
    case commit(RequirementCommit)

    var id: String {
        switch self {
        case let .event(event, _): return "event-" + String(event.id)
        case let .commit(commit): return commit.hash
        }
    }

    var date: Date {
        switch self {
        case let .event(_, date): return date
        case let .commit(commit): return commit.date
        }
    }
}

struct RequirementDetail: View {
    @Environment(AppModel.self) private var model
    let requirement: Requirement
    @State private var copiedBranch: UUID?
    @State private var hoveringCopy = false
    @State private var timeline: [TimelineEntry] = []
    @State private var expandedTimeline = false
    @State private var rescheduling = false
    @State private var newDate = Date()
    @State private var editing = false
    @State private var linking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    Text(requirement.projectName).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button { editing = true } label: { Image(systemName: "pencil") }.buttonStyle(IconButtonStyle(size: 28)).help("编辑需求")
                    Button { model.selectedRequirementId = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(size: 28)).help("关闭详情")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(requirement.title).font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        StageBadge(stage: requirement.stage)
                        if requirement.isOpen, let days = Clock.daysBetween(Clock.dayKey(), requirement.releaseDate), days < 0 {
                            Text("逾期 \(-days) 天").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.urgent)
                        }
                    }
                    Text(requirement.stageReason).font(.system(size: 13)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if requirement.isOpen, let project = model.project(requirement.projectId) {
                    if requirement.actions.contains(.submit) {
                        releaseBlock(.submit, "提测到 \(project.testLine)", "合进测试分支并推送")
                    } else if requirement.actions.contains(.release) {
                        releaseBlock(.release, "发布到 \(project.prodLine)", "合进生产分支并推送")
                    }
                }

                if requirement.stage == .shipped {
                    Button { Task { await model.openReleaseNote(for: requirement) } } label: {
                        Label("上线说明", systemImage: "doc.text").frame(maxWidth: .infinity)
                    }.buttonStyle(SecondaryButtonStyle(large: true))
                }
                linkedSiteBar
                fixBlock

                VStack(spacing: 0) {
                    factRow("calendar", requirement.shippedDay == nil ? "计划上线" : "实际上线", requirement.effectiveReleaseDate) {
                        if let day = requirement.shippedDay, day != requirement.releaseDate {
                            Text("原计划 " + requirement.releaseDate).font(.caption).foregroundStyle(Theme.ink3)
                        }
                        if requirement.isOpen {
                            Button("改期") {
                                if let planned = Clock.date(fromKey: requirement.releaseDate), WorkCalendar.canRelease(on: planned) {
                                    newDate = planned
                                } else {
                                    newDate = WorkCalendar.suggestedRelease(afterDays: 3)
                                }
                                rescheduling = true
                            }
                                .buttonStyle(QuietButtonStyle(color: Theme.accent))
                                .popover(isPresented: $rescheduling) {
                                    ReschedulePopover(requirement: requirement, date: $newDate) { rescheduling = false }
                                }
                        }
                    }
                    Divider().overlay(Theme.ruleSoft)
                    if requirement.branchName.isEmpty {
                        factRow("arrow.triangle.branch", "开发分支", "还没关联", valueColor: Theme.ink3) {
                            if requirement.isOpen {
                                Button("关联") { linking = true }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                            }
                        }
                    } else {
                        linkedBranch
                    }
                    if !requirement.closedState.isEmpty {
                        Divider().overlay(Theme.ruleSoft)
                        factRow("archivebox", "已关闭", "\(requirement.closedState) · \(requirement.closedAt.prefix(10))") {
                            Button("重新打开") { Task { await model.perform("已重新打开") { try $0.reopen(requirement) } } }
                                .buttonStyle(QuietButtonStyle(color: Theme.accent))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !requirement.description.isEmpty {
                    section("说明和验收标准") {
                        Text(requirement.description).font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                    }
                }
                if !requirement.branchExplanation.isEmpty {
                    section("分支说明") { Text(requirement.branchExplanation).font(.system(size: 14)).foregroundStyle(Theme.ink) }
                }
                section("变更记录") {
                    let visible = timeline.prefix(expandedTimeline ? timeline.count : 8)
                    if timeline.isEmpty {
                        Text("还没有记录").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(visible) { entry in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(spacing: 0) {
                                    switch entry {
                                    case .event:
                                        Circle().fill(entry.id == visible.first?.id ? Theme.accent : Theme.rule).frame(width: 8, height: 8)
                                    case .commit:
                                        Circle().strokeBorder(Theme.ink3).frame(width: 6, height: 6)
                                    }
                                    if entry.id != visible.last?.id { Rectangle().fill(Theme.rule).frame(width: 1) }
                                }.padding(.top, 5).frame(width: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    switch entry {
                                    case let .event(event, _):
                                        Text(event.summary)
                                        Text(event.createdAt.prefix(16).replacingOccurrences(of: "T", with: " "))
                                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                    case let .commit(commit):
                                        Text(commit.subject).lineLimit(2)
                                        HStack {
                                            Button(commit.shortHash) {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(commit.hash, forType: .string)
                                            }.buttonStyle(.plain).font(.caption.monospaced()).help("复制完整提交哈希")
                                            Text(Clock.stamp(commit.date).prefix(16).replacingOccurrences(of: "T", with: " "))
                                                .font(.caption.monospacedDigit())
                                        }.foregroundStyle(Theme.ink3)
                                    }
                                }.font(.system(size: 13)).foregroundStyle(Theme.ink).padding(.bottom, 12)
                            }
                        }
                        if timeline.count > 8 {
                            Button(expandedTimeline ? "收起" : "展开其余 \(timeline.count - 8) 条") { expandedTimeline.toggle() }
                                .buttonStyle(.link)
                        }
                    }
                }
                if requirement.isOpen {
                    Menu {
                        ForEach(ClosedState.allCases, id: \.self) { state in
                            Button("标为\(state.rawValue)") {
                                Task { await model.requestClose(requirement, as: state) }
                            }
                        }
                    } label: { Label("关闭需求", systemImage: "archivebox") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .foregroundStyle(Theme.ink2)
                        .help("Git 判断不出来的时候（squash、cherry-pick、分支删了）手动结束")
                }
            }
            .padding(22).padding(.top, 12)   // 顶部 28pt 是标题栏拖动区
        }
        .background(Theme.sheet)
        .overlay(alignment: .leading) { Rectangle().fill(Color.black.opacity(0.06)).frame(width: 1) }
        .shadow(color: .black.opacity(0.05), radius: 14, x: -4)
        .sheet(isPresented: $editing) { RequirementEditor(editing: requirement) }
        .sheet(isPresented: $linking) { LinkBranchSheet(requirement: requirement) }
        .onChange(of: requirement.id) { _, _ in copiedBranch = nil; hoveringCopy = false }
        .onChange(of: requirement.branchName) { _, _ in copiedBranch = nil }
        .task(id: [requirement.id, requirement.updatedAt, requirement.branchName, requirement.baseOid, requirement.shippedOid,
                   model.projects.first { $0.id == requirement.projectId }?.path ?? ""]) {
            let events = (try? model.store?.events(for: requirement.id)) ?? []
            let operations = events.map { TimelineEntry.event($0, Clock.parseISO($0.createdAt) ?? .distantPast) }
            timeline = operations
            guard let path = model.projects.first(where: { $0.id == requirement.projectId })?.path else { return }
            let commits = await Task.detached(priority: .utility) { [requirement] in
                (try? requirement.commits(in: path)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            timeline = (operations + commits.map(TimelineEntry.commit)).sorted { $0.date > $1.date }
        }
    }

    @ViewBuilder private var linkedSiteBar: some View {
        let projectLinks = model.links(forProject: requirement.projectId)
        if !projectLinks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(projectLinks) { link in
                    if link.isDualEnv {
                        HStack(spacing: 8) {
                            Text(link.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button { model.openURL(link.url) } label: {
                                Label("测试", systemImage: "arrow.up.right")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(LinkEnvStyle.testTint)
                                    .padding(.horizontal, 9).frame(height: 24)
                                    .background(LinkEnvStyle.testSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help(link.url)
                            Button { model.openURL(link.prodUrl) } label: {
                                Label("生产", systemImage: "arrow.up.right")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(LinkEnvStyle.prodTint)
                                    .padding(.horizontal, 9).frame(height: 24)
                                    .background(LinkEnvStyle.prodSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help(link.prodUrl)
                        }
                        .padding(.horizontal, 10).frame(height: 36)
                        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Button { model.openURL(link.primaryUrl) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: LinkIconCatalog.autoIcon(for: link))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(link.colorToken.palette.tint)
                                    .frame(width: 16)
                                Text(link.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Theme.ink3)
                            }
                            .padding(.horizontal, 10).frame(height: 34)
                            .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(link.primaryUrl)
                    }
                }
            }
        }
    }

    /// 上线封存和修复：原需求上能「继续修」、看到修复记录；修复记录上能回到原需求。
    @ViewBuilder private var fixBlock: some View {
        let fixes = model.requirements.filter { $0.parentId == requirement.id }.sorted { $0.createdAt > $1.createdAt }
        let parent = requirement.isFix ? model.requirement(requirement.parentId) : nil
        if let parent {
            linkRow("arrow.uturn.backward", "修复自", parent.title) { model.selectedRequirementId = parent.id }
        }
        if requirement.stage == .shipped, !requirement.shippedOid.isEmpty, !requirement.branchName.isEmpty, model.openFix(of: requirement) == nil {
            VStack(alignment: .leading, spacing: 8) {
                Button { model.fixingRequirement = requirement } label: {
                    Label("在这个分支上继续修", systemImage: "wrench.and.screwdriver").frame(maxWidth: .infinity)
                }
                .buttonStyle(requirement.reworkCommits > 0 ? AnyButtonStyle(PrimaryButtonStyle(large: true)) : AnyButtonStyle(SecondaryButtonStyle(large: true)))
                Text(requirement.reworkCommits > 0
                     ? "上线后分支上又有 \(requirement.reworkCommits) 个提交。记成修复，原需求还是按时上线"
                     : "线上有问题就点这里，改动记在修复上，原需求不会变成延期")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        if !fixes.isEmpty {
            section("修复记录") {
                VStack(spacing: 6) {
                    ForEach(fixes) { fix in
                        linkRow("wrench.and.screwdriver", fix.stage.rawValue, fix.title) { model.selectedRequirementId = fix.id }
                    }
                }
            }
        }
    }

    private func linkRow(_ symbol: String, _ label: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(width: 16)
                Text(label).font(.system(size: 13)).foregroundStyle(Theme.ink3).fixedSize()
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 14).frame(minHeight: 42)
            .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func releaseBlock(_ action: BranchAction, _ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.confirmRelease(requirement, action) } label: {
                Label(title, systemImage: action == .submit ? "arrow.up.circle.fill" : "paperplane.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(large: true))
            Text(note + "，点了会再确认一次").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity)
        }
    }

    private var linkedBranch: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                factLabel("arrow.triangle.branch", "开发分支")
                Spacer(minLength: 4)
                if requirement.isOpen {
                    Button("更换") { linking = true }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                }
            }
            HStack(alignment: .center, spacing: 8) {
                Text(requirement.branchName)
                    .font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(requirement.branchName, forType: .string) {
                        copiedBranch = UUID()
                        model.show("已复制分支名")
                    }
                } label: {
                    Image(systemName: copiedBranch == nil ? "doc.on.doc" : "checkmark")
                        .font(.system(size: 12))
                        .foregroundStyle(copiedBranch != nil ? Theme.moss : (hoveringCopy ? Theme.ink : Theme.ink3))
                        .frame(width: 24, height: 24)
                        .background(hoveringCopy ? Theme.sunk : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { hoveringCopy = $0 }
                .help("复制分支名").accessibilityLabel("复制分支名")
                .accessibilityValue(copiedBranch == nil ? "" : "已复制")
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
            .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ruleSoft))
        }
        .padding(.top, 10).padding(.bottom, 12)
        .task(id: copiedBranch) {
            guard copiedBranch != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1500)); copiedBranch = nil } catch {}
        }
    }

    @ViewBuilder private func factLabel(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(width: 16)
        Text(label).font(.system(size: 13)).foregroundStyle(Theme.ink3).frame(width: 60, alignment: .leading)
    }

    private func factRow<Trailing: View>(_ symbol: String, _ label: String, _ value: String, valueColor: Color = Theme.ink,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 10) {
            factLabel(symbol, label)
            Text(value).font(.system(size: 14, weight: .medium))
                .foregroundStyle(valueColor).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 4)
            trailing()
        }
        .frame(minHeight: 44)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            content()
        }
    }
}

private extension Requirement {
    func matchesRequirementSearch(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [title, branchName, projectName].contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

private struct ProjectDot: View {
    let id: Int
    private static let palette = [
        Color(red: 0.39, green: 0.56, blue: 0.70), Color(red: 0.46, green: 0.62, blue: 0.48),
        Color(red: 0.61, green: 0.52, blue: 0.69), Color(red: 0.37, green: 0.64, blue: 0.65),
        Color(red: 0.72, green: 0.60, blue: 0.41), Color(red: 0.51, green: 0.56, blue: 0.72),
        Color(red: 0.62, green: 0.64, blue: 0.42), Color(red: 0.65, green: 0.52, blue: 0.56)
    ]
    var body: some View {
        Circle().fill(Self.palette[Int(id.magnitude % UInt(Self.palette.count))])
            .frame(width: 6, height: 6).accessibilityHidden(true)
    }
}

private struct RequirementSearchField: View {
    @Binding var query: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
            TextField("搜索需求、分支或项目", text: $query).textFieldStyle(.plain)
        }
        .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 34)
        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.rule))
    }
}

private struct ShippedRequirementCard: View {
    let requirement: Requirement
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        let date = String(requirement.effectiveReleaseDate.dropFirst(5)) + " 上线"
        VStack(alignment: .leading, spacing: 8) {
            Text(requirement.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !requirement.branchName.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10))
                    Text(requirement.branchName)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Label(date, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.moss)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                if requirement.reworkCommits > 0 {
                    Text("有新提交")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Theme.amberSoft, in: Capsule())
                        .fixedSize()
                } else if requirement.isFix && !requirement.title.contains("修复") {
                    Text("修复")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Theme.sunk, in: Capsule())
                        .fixedSize()
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sheet)
                .shadow(color: .black.opacity(hovering || selected ? 0.09 : 0.04), radius: hovering || selected ? 10 : 3, y: hovering || selected ? 4 : 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? Theme.accent : Color.black.opacity(0.04), lineWidth: selected ? 1.5 : 1))
        .animation(.easeOut(duration: 0.15), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct CancelRequirementSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let choice: AppModel.CancelChoice
    @State private var remove = false
    @State private var scope = Branches.Scope.local
    @State private var busy = false

    var body: some View {
        let branch = choice.branch
        let protected = branch.checkedOut || branch.isMainline || branch.category == .kept
        DialogFrame(symbol: "archivebox", title: "取消需求", subtitle: choice.requirement.title) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("同时删除关联分支 " + branch.name, isOn: $remove).disabled(protected || busy)
                if protected {
                    Text(branch.checkedOut ? "当前有工作区正停在该分支，请先切到其他分支后再删。" : "该分支已受保护，将保留分支。")
                        .foregroundStyle(Theme.ink2)
                } else if remove {
                    if branch.localOid != nil && branch.remoteOid != nil {
                        Picker("删除范围", selection: $scope) {
                            Text("只删本地").tag(Branches.Scope.local)
                            Text("本地和远端").tag(Branches.Scope.all)
                        }.pickerStyle(.radioGroup)
                    } else { Text(branch.localOid == nil ? "将删除远端分支" : "只删除本地分支") }
                    if branch.inProd != true {
                        Label("分支含尚未确认合入生产的提交。删除后可在「仓库 → 回收站」恢复为本地分支。", systemImage: "archivebox")
                            .foregroundStyle(Theme.amber)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        } footer: {
            Spacer()
            Button("返回") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            Button(busy ? "正在处理…" : "确认取消需求") {
                busy = true
                Task { await model.confirmCancel(choice, scope: remove ? (branch.localOid == nil ? .all : scope) : nil) }
            }.buttonStyle(PrimaryButtonStyle(large: true)).disabled(busy)
        }.interactiveDismissDisabled(busy)
    }
}

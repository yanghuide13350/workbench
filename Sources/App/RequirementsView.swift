import SwiftUI
import AppKit

/// 需求看板：四列按阶段排，点卡片在右侧看详情。
struct RequirementsView: View {
    @Environment(AppModel.self) private var model
    @State private var showClosed = false
    @State private var query = ""
    @AppStorage("board.shippedExpanded") private var shippedExpanded = false
    @State private var boardWidth: CGFloat = 0

    private let active: [Stage] = [.todo, .developing, .testing]

    var body: some View {
        let open = model.requirements.filter(\.isOpen)
        let overdue = open.filter { (Clock.daysBetween(Clock.dayKey(), $0.releaseDate) ?? 0) < 0 }.count
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader("需求", subtitle: "进行中 \(open.count) 项" + (overdue > 0 ? " · 逾期 \(overdue) 项" : "")) {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                            TextField("搜索需求或分支", text: $query).textFieldStyle(.plain).font(.system(size: 13.5))
                        }
                        .padding(.horizontal, 11).frame(minWidth: 140, idealWidth: 200, maxWidth: 220).frame(height: 34)
                        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
                        // 已上线不常看：顶栏一个按钮，点开在看板下面列出来，不占看板的一列
                        Button { shippedExpanded.toggle() } label: {
                            HStack(spacing: 7) {
                                Circle().fill(Theme.stageColor(.shipped)).frame(width: 7, height: 7)
                                Text(shippedExpanded ? "收起已上线" : "已上线")
                                Text("\(items(.shipped).count)").monospacedDigit().foregroundStyle(Theme.ink3)
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                        .help("最近 45 天上线的需求")
                        Button { showClosed.toggle() } label: {
                            Label(showClosed ? "隐藏已关闭" : "已关闭", systemImage: "archivebox")
                        }
                        .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                        Button { model.showingNewRequirement = true } label: { Label("新建需求", systemImage: "plus") }
                            .buttonStyle(PrimaryButtonStyle(large: true)).fixedSize()
                            .help("新建需求（⌘N）")
                    }
                }
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 20) {
                        // 地方够：三列等宽。地方不够（详情打开、窗口窄）：空列缩成窄条，再不够才横向滚动
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(active, id: \.self) { stage in column(stage) }
                            }
                            .containerRelativeFrame(.horizontal) { width, _ in max(width, minimumBoardWidth) }
                        }
                        .background(GeometryReader { proxy in
                            Color.clear
                                .onAppear { boardWidth = proxy.size.width }
                                .onChange(of: proxy.size.width) { _, width in boardWidth = width }
                        })
                        if shippedExpanded { shippedList }
                        if showClosed { closedList }
                    }
                    .padding(.bottom, 30)
                }
            }
            .padding(.horizontal, 32).padding(.top, 34)
            .frame(minWidth: 640, maxWidth: .infinity)

            if let requirement = model.requirement(model.selectedRequirementId) {
                RequirementDetail(requirement: requirement)
                    .frame(width: 380)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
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

    /// 三列等宽、每列至少 240（含内边距）时需要的宽度。
    private var equalWidth: CGFloat { CGFloat(active.count) * 240 + CGFloat(active.count - 1) * 14 }

    /// 放得下三列等宽就等宽；放不下时空列缩成 104 的窄条，有卡片的列至少 190。
    private var roomy: Bool { boardWidth == 0 || boardWidth >= equalWidth }

    private var minimumBoardWidth: CGFloat {
        roomy ? equalWidth : active.reduce(CGFloat(0)) { $0 + (items($1).isEmpty ? 104 : 190) } + CGFloat(active.count - 1) * 14
    }

    private func matches(_ r: Requirement) -> Bool {
        query.isEmpty || r.title.localizedCaseInsensitiveContains(query) || r.branchName.localizedCaseInsensitiveContains(query)
            || r.projectName.localizedCaseInsensitiveContains(query)
    }

    private func items(_ stage: Stage) -> [Requirement] {
        let all = model.requirements.filter { $0.stage == stage && matches($0) }
        if stage == .shipped {
            // 已上线只看最近一个半月，太老的不占地方
            let cutoff = Clock.addDays(Clock.dayKey(), -45)
            return all.filter { $0.releaseDate >= cutoff }.sorted { $0.releaseDate > $1.releaseDate }
        }
        return all.sorted { $0.releaseDate < $1.releaseDate }
    }

    private func column(_ stage: Stage) -> some View {
        let list = items(stage)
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
                RequirementCard(requirement: requirement, selected: requirement.id == model.selectedRequirementId)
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

    private var shippedList: some View {
        let list = items(.shipped)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader("已上线", subtitle: "最近 45 天上线的需求。线上有问题，点开在原分支上继续修")
            if list.isEmpty {
                Text("最近 45 天没有上线的").font(.system(size: 13)).foregroundStyle(Theme.ink3)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(list) { requirement in
                    RequirementCard(requirement: requirement, selected: requirement.id == model.selectedRequirementId, fillHeight: true)
                        .onTapGesture { model.selectedRequirementId = requirement.id }
                }
            }
        }
    }

    private var closedList: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("已关闭", subtitle: "手动标为完成、搁置或取消的需求")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(model.requirements.filter { $0.stage == .closed && matches($0) }) { requirement in
                    RequirementCard(requirement: requirement, selected: requirement.id == model.selectedRequirementId, fillHeight: true)
                        .onTapGesture { model.selectedRequirementId = requirement.id }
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
    @State private var hovering = false

    var body: some View {
        let days = Clock.daysBetween(Clock.dayKey(), requirement.releaseDate) ?? 0
        let overdue = requirement.isOpen && days < 0
        let soon = requirement.isOpen && !overdue && days <= 3
        VStack(alignment: .leading, spacing: 9) {
            Text(requirement.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(requirement.projectName).font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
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
        let shipped = requirement.stage == .shipped && requirement.shippedAt.count >= 10
        let date = shipped ? String(requirement.shippedAt.prefix(10).dropFirst(5)) + " 上线" : String(requirement.releaseDate.dropFirst(5))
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

struct RequirementDetail: View {
    @Environment(AppModel.self) private var model
    let requirement: Requirement
    @State private var events: [RequirementEvent] = []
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

                fixBlock

                VStack(spacing: 0) {
                    factRow("calendar", "计划上线", requirement.releaseDate) {
                        if requirement.isOpen {
                            Button("改期") { newDate = Clock.date(fromKey: requirement.releaseDate) ?? Date(); rescheduling = true }
                                .buttonStyle(QuietButtonStyle(color: Theme.accent))
                                .popover(isPresented: $rescheduling) {
                                    ReschedulePopover(requirement: requirement, date: $newDate) { rescheduling = false }
                                }
                        }
                    }
                    Divider().overlay(Theme.ruleSoft)
                    factRow("arrow.triangle.branch", "开发分支", requirement.branchName.isEmpty ? "还没关联" : requirement.branchName,
                            mono: !requirement.branchName.isEmpty) {
                        if requirement.isOpen {
                            Button(requirement.branchName.isEmpty ? "关联" : "更换") { linking = true }
                                .buttonStyle(QuietButtonStyle(color: Theme.accent))
                        }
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
                    if events.isEmpty {
                        Text("还没有记录").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(spacing: 0) {
                                    Circle().fill(index == 0 ? Theme.accent : Theme.rule).frame(width: 8, height: 8).padding(.top, 5)
                                    if index < events.count - 1 { Rectangle().fill(Theme.rule).frame(width: 1) }
                                }
                                .frame(width: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.summary).font(.system(size: 13)).foregroundStyle(Theme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(event.createdAt.prefix(16).replacingOccurrences(of: "T", with: " "))
                                        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.ink3)
                                }
                                .padding(.bottom, 12)
                            }
                        }
                    }
                }
                if requirement.isOpen {
                    Menu {
                        ForEach(ClosedState.allCases, id: \.self) { state in
                            Button("标为\(state.rawValue)") {
                                Task { await model.perform("已标为\(state.rawValue)") { try $0.close(requirement, as: state) } }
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
        .task(id: requirement.updatedAt + requirement.id) {
            events = (try? model.store?.events(for: requirement.id)) ?? []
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

    private func factRow<Trailing: View>(_ symbol: String, _ label: String, _ value: String, mono: Bool = false,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(width: 16)
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.ink3).frame(width: 60, alignment: .leading)
            Text(value).font(mono ? .system(size: 12.5, design: .monospaced) : .system(size: 14, weight: .medium))
                .foregroundStyle(Theme.ink).lineLimit(2).textSelection(.enabled)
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

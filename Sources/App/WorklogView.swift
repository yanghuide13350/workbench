import SwiftUI

/// 报工：查某一天或一段时间里自己在所有项目的提交，按天、按项目整理好，复制进报工系统。
/// 不用每天报：攒一周再来选范围，一次复制；也可以只看某一天。
struct WorklogView: View {
    @Environment(AppModel.self) private var model
    @State private var month = String(Clock.dayKey().prefix(7))
    @State private var monthData: Worklog.Month?
    @State private var start = Clock.dayKey()
    @State private var end = Clock.dayKey()
    @State private var pickingEnd = false
    @State private var rangeData: Worklog.Month?
    @State private var loading = false
    @State private var text = ""
    @State private var edited = false

    @State private var searching = false
    @State private var query = ""
    @State private var locatedID: String?

    private var days: [String] {
        var list: [String] = [], day = start
        while day <= end && list.count < 62 { list.append(day); day = Clock.addDays(day, 1) }
        return list
    }
    private var commits: [Worklog.Commit] { rangeData?.commits ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader("报工", subtitle: "选好日期，所有项目里你的提交按天、按项目整理好，直接复制") {
                Button { searching = true } label: { Label("搜索报工", systemImage: "magnifyingglass") }
                    .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                    .keyboardShortcut("f", modifiers: .command)
                    .popover(isPresented: $searching, arrowEdge: .bottom) {
                        WorklogSearch(query: $query) { commit in
                            searching = false
                            if start != commit.day || end != commit.day {
                                select(commit.day, commit.day)
                            } else {
                                month = String(commit.day.prefix(7))
                            }
                            locatedID = commit.id
                        }
                    }
                Button { model.refreshWorklog = UUID() } label: { Label("重新读取", systemImage: "arrow.clockwise") }
                    .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
            }
            HStack(alignment: .top, spacing: 20) {
                picker.frame(width: 340)
                VStack(spacing: 20) {
                    commitList
                    output
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 28)
        .task(id: month + "\(model.refreshWorklog)") { await loadMonth() }
        .task(id: start + end + "\(model.refreshWorklog)") { await loadRange() }
    }

    // MARK: 左侧：快捷范围 + 月历

    private var picker: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("快速选择").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                let today = Clock.dayKey()
                let weekStart = Clock.dayKey(Equivalent.weekStart(Date()))
                FlowRow(spacing: 6) {
                    quick("今天", today, today)
                    quick("昨天", previousWorkday(today), previousWorkday(today))
                    quick("本周", weekStart, today)
                    quick("上周", Clock.addDays(weekStart, -7), Clock.addDays(weekStart, -1))
                    quick("最近 7 天", Clock.addDays(today, -6), today)
                }
            }
            Divider().overlay(Theme.ruleSoft)
            HStack {
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(IconButtonStyle(size: 28))
                Spacer()
                Text(monthTitle).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Spacer()
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(IconButtonStyle(size: 28))
                    .disabled(month >= String(Clock.dayKey().prefix(7)))
            }
            calendar
            VStack(alignment: .leading, spacing: 4) {
                Text(start == end ? Worklog.dayTitle(start) : "\(Worklog.dayTitle(start)) 至 \(Worklog.dayTitle(end))")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(pickingEnd ? "再点一天作为结束日" : "点一天看当天；按住 ⇧ 点另一天选一段时间")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3)
            }
        }
        .card()
    }

    private func quick(_ label: String, _ from: String, _ to: String) -> some View {
        let selected = start == from && end == to
        return Button(label) { select(from, to) }
            .buttonStyle(ChipButtonStyle(selected: selected))
    }

    private var monthTitle: String {
        let parts = month.split(separator: "-")
        return "\(parts[0])年\(Int(parts[1]) ?? 0)月"
    }

    private var calendar: some View {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        let count = WorkCalendar.daysInMonth(year: parts[0], month: parts[1])
        let first = Clock.date(fromKey: month + "-01")!
        let offset = (Clock.calendar.component(.weekday, from: first) + 5) % 7
        let slots: [Int?] = Array(repeating: nil, count: offset) + (1...count).map { $0 }
        let weeks = stride(from: 0, to: slots.count, by: 7).map { Array(slots[$0..<min($0 + 7, slots.count)]) }
        let today = Clock.dayKey()
        return Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity)
                }
            }
            ForEach(weeks.indices, id: \.self) { week in
                GridRow {
                    ForEach(0..<7, id: \.self) { column in
                        if column < weeks[week].count, let day = weeks[week][column] {
                            let key = String(format: "%@-%02d", month, day)
                            let count = monthData?.daily[key] ?? 0
                            let inRange = key >= start && key <= end
                            let future = key > today
                            Button { tap(key) } label: {
                                VStack(spacing: 1) {
                                    Text("\(day)").font(.system(size: 12.5, weight: inRange ? .semibold : .regular).monospacedDigit())
                                    Text(count > 0 ? "\(count)" : " ").font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(inRange ? .white.opacity(0.85) : Theme.moss)
                                }
                                .foregroundStyle(inRange ? .white : (future ? Theme.ink3.opacity(0.5) : (WorkCalendar.isWorkday(key) ? Theme.ink : Theme.urgent.opacity(0.75))))
                                .frame(maxWidth: .infinity).frame(height: 38)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(inRange ? Theme.accent : (count > 0 ? Theme.mossSoft : .clear)))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(key == today && !inRange ? Theme.accent : .clear, lineWidth: 1.5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(future)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: 38)
                        }
                    }
                }
            }
        }
    }

    private func tap(_ key: String) {
        if NSEvent.modifierFlags.contains(.shift) || pickingEnd {
            let anchor = pickingEnd ? start : start
            select(min(anchor, key), max(anchor, key))
            pickingEnd = false
        } else {
            select(key, key)
        }
    }

    private func select(_ from: String, _ to: String) {
        locatedID = nil
        start = from; end = to; edited = false
        if String(from.prefix(7)) != month && String(to.prefix(7)) != month { month = String(to.prefix(7)) }
    }

    private func shiftMonth(_ delta: Int) {
        guard let date = Clock.date(fromKey: month + "-01"), let next = Clock.calendar.date(byAdding: .month, value: delta, to: date) else { return }
        month = String(Clock.dayKey(next).prefix(7))
    }

    private func previousWorkday(_ day: String) -> String {
        var key = Clock.addDays(day, -1)
        for _ in 0..<10 where !WorkCalendar.isWorkday(key) { key = Clock.addDays(key, -1) }
        return key
    }

    // MARK: 右侧：提交列表 + 报工内容

    private var commitList: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("提交", subtitle: loading ? "正在读取…" : "\(commits.count) 次 · \(Set(commits.map(\.projectId)).count) 个项目 · \(Set(commits.map(\.day)).count) 天") {
                if !commits.isEmpty, let previous = previousCommitDay {
                    Button("上一个有提交的日子") { select(previous, previous) }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                }
            }
            if let errors = rangeData?.errors, !errors.isEmpty {
                Label(errors.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.urgent).lineLimit(2)
            }
            if commits.isEmpty && !loading {
                EmptyNote(symbol: "text.badge.checkmark", title: "这段时间没有你的提交",
                          detail: previousCommitDay.map { "上一次提交在 \(Worklog.dayTitle($0))" })
                if let previous = previousCommitDay {
                    Button("去看那天") { select(previous, previous) }.buttonStyle(SecondaryButtonStyle()).frame(maxWidth: .infinity)
                }
            } else {
                ScrollViewReader { proxy in
                    let target = commits.first { $0.id == locatedID && $0.day == start }?.id
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(days.reversed().filter { day in commits.contains { $0.day == day } }, id: \.self) { day in
                                DaySection(day: day, commits: commits.filter { $0.day == day }, showDate: start != end, locatedID: target)
                            }
                        }
                    }
                    .task(id: target) {
                        if let target { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private var previousCommitDay: String? {
        (monthData?.commits.map(\.day).filter { $0 < start }.max())
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("报工内容", subtitle: edited ? "改过了，切换日期会重新生成" : (start == end ? "按项目分组" : "按天分段，每天再按项目分组")) {
                Button { copy(text) } label: { Label("复制全部", systemImage: "doc.on.doc") }
                    .buttonStyle(PrimaryButtonStyle()).disabled(text.isEmpty)
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            TextEditor(text: Binding(get: { text }, set: { text = $0; edited = true }))
                .font(.system(size: 13.5)).lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 250)
        .card()
    }

    private func copy(_ value: String) {
        guard !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        if end == Clock.dayKey() || start == Clock.dayKey() { try? model.store?.setSetting("worklog_copied_date", Clock.dayKey()); model.rebuildToday() }
        model.show("已复制，可以粘贴到报工系统")
    }

    // MARK: 读取

    private func loadMonth() async {
        guard let store = model.store else { return }
        let key = month, projects = model.projects, author = store.author
        let data = await Task.detached { Worklog.month(key, projects: projects, author: author) }.value
        if key == month { monthData = data }
    }

    private func loadRange() async {
        guard let store = model.store else { return }
        loading = true
        let from = start, to = end, projects = model.projects, author = store.author
        let data = await Task.detached { Worklog.range(from: from, through: to, projects: projects, author: author) }.value
        guard from == start, to == end else { return }
        rangeData = data
        loading = false
        if !edited { text = from == to ? Worklog.reportText(data.commits) : Worklog.reportText(days: days, commits: data.commits) }
    }
}

/// 一天的提交：按项目分组，每条可单独复制。
struct DaySection: View {
    @Environment(AppModel.self) private var model
    let day: String
    let commits: [Worklog.Commit]
    let showDate: Bool
    var locatedID: String?

    var body: some View {
        let projects = commits.reduce(into: [String]()) { if !$0.contains($1.projectName) { $0.append($1.projectName) } }
        VStack(alignment: .leading, spacing: 10) {
            if showDate {
                HStack {
                    Text(Worklog.dayTitle(day)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    CountPill(count: commits.count)
                    Spacer()
                    Button("复制这天") { copy(Worklog.reportText(commits)) }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                }
            }
            ForEach(projects, id: \.self) { project in
                let items = commits.filter { $0.projectName == project }
                VStack(alignment: .leading, spacing: 0) {
                    Text(project).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                        .padding(.bottom, 6)
                    ForEach(items) { commit in
                        CommitLine(commit: commit) { copy("【\(commit.projectName)】\n\(commit.message)") }
                            .background(commit.id == locatedID ? Theme.mossSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .id(commit.id)
                    }
                }
                .padding(12)
                .background(Theme.sunk.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.show("已复制")
    }
}

struct CommitLine: View {
    let commit: Worklog.Commit
    let copy: () -> Void
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !commit.body.isEmpty {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                    }
                    Text(commit.subject).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if expanded && !commit.body.isEmpty {
                    Text(commit.body).font(.system(size: 12.5)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                        .padding(.leading, 15)
                }
                HStack(spacing: 8) {
                    Text(commit.committedAt.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                    Text(String(commit.sha.prefix(8))).font(.system(size: 11, design: .monospaced))
                }
                .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                .padding(.leading, commit.body.isEmpty ? 0 : 15)
            }
            Spacer(minLength: 8)
            Button(action: copy) { Image(systemName: "doc.on.doc") }
                .buttonStyle(IconButtonStyle(size: 26)).opacity(hovering ? 1 : 0.45).help("复制这条")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !commit.body.isEmpty { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } }
    }
}

/// 小胶囊按钮：选中时实心。
struct ChipButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? .white : Theme.ink2)
            .padding(.horizontal, 11).frame(height: 28)
            .background(Capsule().fill(selected ? Theme.accent : (configuration.isPressed ? Theme.rule : Theme.sunk)))
            .overlay(Capsule().strokeBorder(selected ? .clear : Theme.ruleSoft))
            .contentShape(Capsule())
    }
}

/// 自动换行的横排。
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing; line = max(line, size.height)
        }
        return CGSize(width: width == .infinity ? x : width, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}

private struct WorklogSearch: View {
    @Environment(AppModel.self) private var model
    @Binding var query: String
    let locate: (Worklog.Commit) -> Void
    @FocusState private var focused: Bool
    @State private var index: Worklog.SearchIndex?
    @State private var errors: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
                TextField("粘贴整条报工，或输入项目、关键词、提交号", text: $query, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                if !query.isEmpty {
                    Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("清空")
                }
            }
            .padding(10).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 9))
            if !errors.isEmpty {
                Text(errors.joined(separator: "；")).foregroundStyle(Theme.urgent).lineLimit(2)
                    .help(errors.joined(separator: "\n"))
            }
            if let index {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("搜索所有项目中你的历史提交，不受当前日期限制").foregroundStyle(Theme.ink2)
                } else {
                    results(index.matches(query))
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("正在读取历史提交…") }
            }
        }
        .padding(16).frame(width: 480)
        .onAppear { focused = true }
        .task {
            guard let store = model.store else { return }
            let projects = model.projects, author = store.author
            let data = await Task.detached(priority: .userInitiated) {
                let history = Worklog.history(projects: projects, author: author)
                return (Worklog.SearchIndex(history.commits), history.errors)
            }.value
            guard !Task.isCancelled else { return }
            index = data.0
            errors = data.1
        }
    }

    @ViewBuilder private func results(_ matches: [Worklog.Commit]) -> some View {
        if matches.isEmpty {
            Text("没有匹配的提交，试试只粘贴标题或正文片段").foregroundStyle(Theme.ink2)
        } else {
            Text("\(matches.count) 条提交 · 点击查看当天报工").foregroundStyle(Theme.ink2)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(matches) { commit in
                        Button { locate(commit) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(Worklog.dayTitle(commit.day)).bold().foregroundStyle(Theme.accent)
                                        Text(commit.projectName).lineLimit(1)
                                        Text(commit.sha.prefix(8)).monospaced()
                                    }.font(.system(size: 12)).foregroundStyle(Theme.ink2)
                                    Text(commit.subject).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Theme.ink3)
                            }
                            .padding(10).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: CGFloat(min(matches.count, 4)) * 78).id(query)
        }
    }
}

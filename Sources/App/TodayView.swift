import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                metrics
                TodoCard()
                if !model.suggestions.isEmpty { SuggestionCard() }
                MonthCalendar()
            }
            .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 40)
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(Today.hello(author: model.author) + " · " + Self.dateLabel())
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink3)
                Text(Today.status(pace: model.pace))
                    .font(Theme.headline).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 20)
            Button { model.showingNewRequirement = true } label: { Label("新建需求", systemImage: "plus") }
                .buttonStyle(SecondaryButtonStyle(large: true))
                .help("新建需求（⌘N）")
        }
    }

    static func dateLabel(_ date: Date = Date()) -> String {
        let c = Clock.calendar.dateComponents([.month, .day, .weekday], from: date)
        let names = ["日", "一", "二", "三", "四", "五", "六"]
        let key = Clock.dayKey(date)
        let day = WorkCalendar.day(key)
        let suffix = day.workday ? (day.label == "调休上班" ? " · 调休上班" : "") : " · \(day.label)"
        return "\(c.month!)月\(c.day!)日 周\(names[c.weekday! - 1])" + suffix
    }

    // 三张卡同一套行：标签 / 大数字 + 右侧图形 / 说明，行高一致；图形区一样大，窄窗口时图形让位给数字。
    private var metrics: some View {
        let pace = model.pace
        let average = pace?.average ?? 0
        let reached = pace.map { average >= $0.target } ?? false
        let copied = model.store?.setting("worklog_copied_date") == model.todayKey
        return HStack(alignment: .top, spacing: 18) {
            MetricCard(label: "日均当量", value: pace?.average.map(Today.number) ?? "—", unit: "/ 工作日",
                       caption: pace.map { "目标 \(Today.integer($0.target)) · 已算 \($0.elapsedWorkdays) 个工作日" } ?? "还没有数据",
                       size: 50, graphicWidth: 74) {
                TargetRing(ratio: pace.map { average / max(1, $0.target) }, tint: reached ? Theme.moss : Theme.accent)
            }
            MetricCard(label: "本月当量", value: model.summary.map { Today.integer(Double($0.month)) } ?? "—", unit: "当量",
                       caption: model.summary.map { "\(Today.integer(Double($0.monthLines))) 行 · \($0.monthCommits) 次提交" + (pace.map { " · 月底应到 \(Today.integer($0.monthTarget))" } ?? "") } ?? " ",
                       size: 42) {
                MonthBars(daily: model.summary?.daily ?? [:], target: model.target)
            }
            MetricCard(label: "今天", value: "\(model.todayCommits.count)", unit: "次提交",
                       caption: copied ? "报工已经复制过了" : (model.todayCommits.isEmpty ? "今天还没有提交" : "报工还没复制"),
                       size: 42) {
                CommitTimeline(times: model.todayCommits.map(\.committedAt))
            } accessory: {
                Button { model.copyWorklog() } label: { Label("复制报工", systemImage: "doc.on.doc") }
                    .buttonStyle(copied ? AnyButtonStyle(SecondaryButtonStyle()) : AnyButtonStyle(PrimaryButtonStyle()))
                    .disabled(model.todayCommits.isEmpty)
            }
        }
    }
}

/// 让按钮样式可以按条件切换。
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct MetricCard<Graphic: View, Accessory: View>: View {
    let label: String
    let value: String
    let unit: String
    let caption: String
    let size: CGFloat
    var graphicWidth: CGFloat = 120
    @ViewBuilder var graphic: () -> Graphic
    @ViewBuilder var accessory: () -> Accessory

    init(label: String, value: String, unit: String, caption: String, size: CGFloat, graphicWidth: CGFloat = 120,
         @ViewBuilder graphic: @escaping () -> Graphic,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.label = label; self.value = value; self.unit = unit; self.caption = caption; self.size = size
        self.graphicWidth = graphicWidth
        self.graphic = graphic; self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(Theme.label).foregroundStyle(Theme.ink2).frame(height: 20, alignment: .leading)
            let number = HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(Theme.number(size)).tracking(-size * 0.05).foregroundStyle(Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(unit).font(Theme.label).foregroundStyle(Theme.ink3).fixedSize()
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 12) {
                    number.fixedSize()
                    Spacer(minLength: 0)
                    graphic().frame(width: graphicWidth, height: 76)
                }
                number
            }
            .frame(height: 84, alignment: .bottomLeading)
            .padding(.top, 8)
            HStack {
                Text(caption).font(.system(size: 13)).foregroundStyle(Theme.ink3).lineLimit(1)
                Spacer(minLength: 8)
                accessory()
            }
            .frame(height: 30)
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// 日均对目标的圆环：满一圈 = 到线，超出的部分再叠一圈浅色。
struct TargetRing: View {
    let ratio: Double?
    let tint: Color
    var body: some View {
        let r = ratio ?? 0
        ZStack {
            Circle().stroke(Theme.sunk, lineWidth: 8)
            Circle().trim(from: 0, to: min(1, r)).stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if r > 1 {
                Circle().trim(from: 0, to: min(1, r - 1)).stroke(.white.opacity(0.35), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(ratio.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.ink)
                Text("目标").font(.system(size: 10)).foregroundStyle(Theme.ink3)
            }
        }
        .frame(width: 70, height: 70)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .help(ratio.map { "日均是目标的 \(Int(($0 * 100).rounded()))%" } ?? "")
    }
}

/// 本月每个工作日一根柱子：做过的按当量高低，还没到的留浅色底；虚线是每天的目标。
struct MonthBars: View {
    let daily: [String: Int]
    let target: Double
    var body: some View {
        let now = Date()
        let c = Clock.calendar.dateComponents([.year, .month, .day], from: now)
        let last = WorkCalendar.daysInMonth(year: c.year!, month: c.month!)
        let keys = (1...last).map { String(format: "%04d-%02d-%02d", c.year!, c.month!, $0) }
            .filter { WorkCalendar.isWorkday($0) || (daily[$0] ?? 0) > 0 }
        let today = Clock.dayKey(now)
        let peak = max(target * 1.4, Double(keys.compactMap { daily[$0] }.max() ?? 0))
        GeometryReader { geo in
            let gap: CGFloat = 2
            let width = max(2, (geo.size.width - gap * CGFloat(max(0, keys.count - 1))) / CGFloat(max(1, keys.count)))
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(keys, id: \.self) { key in
                        let value = Double(daily[key] ?? 0)
                        let future = key > today
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(future ? Theme.sunk : (value >= target ? Theme.moss : Theme.accent.opacity(key == today ? 1 : 0.55)))
                            .frame(width: width, height: future ? 4 : max(3, geo.size.height * value / peak))
                            .help(future ? key : "\(key) · 当量 \(Int(value))")
                    }
                }
                Path { p in
                    let y = geo.size.height * (1 - target / peak)
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
                .stroke(Theme.ink3.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}

/// 今天的提交落在一天里的什么时候：9 点到 19 点一条线，一次提交一个点。
struct CommitTimeline: View {
    let times: [Date]
    var body: some View {
        let start = 8.5, end = 19.5
        GeometryReader { geo in
            let y = geo.size.height - 22
            ZStack(alignment: .topLeading) {
                Capsule().fill(Theme.sunk).frame(width: geo.size.width, height: 4).offset(y: y - 2)
                ForEach([9, 12, 14, 18], id: \.self) { hour in
                    let x = geo.size.width * (Double(hour) - start) / (end - start)
                    Text("\(hour)").font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.ink3)
                        .fixedSize().position(x: x, y: y + 14)
                }
                ForEach(Array(times.enumerated()), id: \.offset) { _, time in
                    let c = Clock.calendar.dateComponents([.hour, .minute], from: time)
                    let h = min(end, max(start, Double(c.hour!) + Double(c.minute!) / 60))
                    Circle().fill(Theme.moss).overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .frame(width: 11, height: 11)
                        .position(x: geo.size.width * (h - start) / (end - start), y: y)
                }
            }
        }
    }
}

struct TodoCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader("待办", subtitle: model.todayItems.isEmpty ? nil : "\(model.todayItems.count) 件") {
                if model.urgentCount > 0 {
                    Text("\(model.todayItems.filter { $0.tone == .urgent }.count) 件要尽快处理")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.urgent)
                }
            }
            if model.todayItems.isEmpty {
                EmptyNote(symbol: model.refreshing ? "hourglass" : "checkmark.seal",
                          title: model.refreshing ? "正在核对需求和分支…" : "没有要处理的",
                          detail: model.refreshing ? nil : "今天可以安心写代码。")
            } else {
                VStack(spacing: 2) {
                    ForEach(model.todayItems) { item in TodoRow(item: item) }
                }
            }
        }
        .card()
    }
}

/// 助手看过了：待办以外、值得留意的几件事。每条可以跳过去处理，也可以交给助手接着查。
struct SuggestionCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AgentGlow(active: false, size: 22)
                Text("助手看过了").font(Theme.section).foregroundStyle(Theme.ink)
                Text("\(model.suggestions.count) 件").font(.system(size: 14)).foregroundStyle(Theme.ink3)
                Spacer()
                Text("扫描后自动检查，不用模型").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
            }
            VStack(spacing: 2) {
                ForEach(model.suggestions) { item in SuggestionRow(item: item) }
            }
        }
        .card()
    }
}

struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let item: Suggestions.Item
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(symbol: item.symbol, tint: AgentGlow.amber, soft: Theme.amberSoft, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(item.detail).font(.system(size: 13)).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            Spacer(minLength: 12)
            if let question = item.question {
                Button("问助手") { model.ask(question) }.buttonStyle(QuietButtonStyle(color: Theme.accent))
            }
            Button(item.actionLabel) { model.open(item) }.buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Theme.sunk : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.open(item) }
    }
}

struct TodoRow: View {
    @Environment(AppModel.self) private var model
    let item: Today.Item
    @State private var rescheduling = false
    @State private var newDate = Date()
    @State private var hovering = false

    private var tile: (String, Color, Color) {
        switch item.kind {
        case .overdue: return ("exclamationmark.triangle.fill", Theme.urgent, Theme.urgentSoft)
        case .dueSoon: return ("clock.fill", Theme.urgent, Theme.urgentSoft)
        case .submit: return ("arrow.up.circle.fill", Theme.slate, Theme.slateSoft)
        case .release: return ("paperplane.fill", Theme.amber, Theme.amberSoft)
        case .reminder: return ("bell.fill", Theme.ink2, Theme.sunk)
        case .worklog: return ("doc.text.fill", Theme.moss, Theme.mossSoft)
        case .unreadable: return ("questionmark.folder.fill", Theme.ink3, Theme.sunk)
        case .rework: return ("wrench.and.screwdriver.fill", Theme.slate, Theme.slateSoft)
        }
    }

    var body: some View {
        let requirement = model.requirement(item.requirementId)
        HStack(alignment: .center, spacing: 14) {
            IconTile(symbol: tile.0, tint: tile.1, soft: tile.2, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                HStack(spacing: 6) {
                    if let requirement { Text(requirement.projectName).foregroundStyle(Theme.ink3); Text("·").foregroundStyle(Theme.ink3) }
                    Text(item.detail).foregroundStyle(item.tone == .urgent ? Theme.urgent : Theme.ink2)
                }
                .font(.system(size: 13)).lineLimit(1)
            }
            Spacer(minLength: 12)
            actions(requirement)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Theme.sunk : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { open() }
    }

    @ViewBuilder private func actions(_ requirement: Requirement?) -> some View {
        HStack(spacing: 6) {
            switch item.kind {
            case .overdue, .dueSoon:
                if let requirement {
                    Button("改期") { newDate = WorkCalendar.suggestedRelease(afterDays: 3); rescheduling = true }
                        .buttonStyle(QuietButtonStyle())
                        .popover(isPresented: $rescheduling, arrowEdge: .bottom) {
                            ReschedulePopover(requirement: requirement, date: $newDate) { rescheduling = false }
                        }
                    Menu {
                        ForEach(ClosedState.allCases, id: \.self) { state in
                            Button("标为\(state.rawValue)") {
                                Task { await model.requestClose(requirement, as: state) }
                            }
                        }
                    } label: { Text("关闭") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .buttonStyle(SecondaryButtonStyle())
                    if requirement.actions.contains(.release) {
                        Button("发布") { model.confirmRelease(requirement, .release) }.buttonStyle(PrimaryButtonStyle())
                    } else if requirement.actions.contains(.submit) {
                        Button("提测") { model.confirmRelease(requirement, .submit) }.buttonStyle(PrimaryButtonStyle())
                    }
                }
            case .reminder:
                if let requirement {
                    Button("知道了") { Task { await model.perform("提醒已处理") { try $0.acknowledgeReminder(requirement) } } }
                        .buttonStyle(SecondaryButtonStyle())
                }
            case .worklog:
                Button("复制报工") { model.copyWorklog() }.buttonStyle(PrimaryButtonStyle())
            case .submit:
                if let requirement { Button("提测") { model.confirmRelease(requirement, .submit) }.buttonStyle(PrimaryButtonStyle()) }
            case .release:
                if let requirement { Button("发布") { model.confirmRelease(requirement, .release) }.buttonStyle(PrimaryButtonStyle()) }
            case .unreadable:
                Button("查看") { open() }.buttonStyle(SecondaryButtonStyle())
            case .rework:
                if let requirement { Button("记为修复") { model.fixingRequirement = requirement }.buttonStyle(PrimaryButtonStyle()) }
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3.opacity(hovering ? 1 : 0.4))
                .padding(.leading, 4)
        }
    }

    private func open() {
        guard let id = item.requirementId else { model.page = .worklog; return }
        model.selectedRequirementId = id
        model.page = .requirements
    }
}

struct ReschedulePopover: View {
    @Environment(AppModel.self) private var model
    let requirement: Requirement
    @Binding var date: Date
    let done: () -> Void
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("改到哪天上线").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("原来是 \(requirement.releaseDate)，改成 \(Clock.dayKey(date))").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
            }
            ReleaseCalendar(date: date) { date = $0 }
            HStack(spacing: 6) {
                ForEach([1, 3, 7, 14], id: \.self) { days in
                    let key = Clock.addDays(Clock.dayKey(), days)
                    Button("+\(days) 天") { date = Clock.date(fromKey: key) ?? date }
                        .buttonStyle(ChipButtonStyle(selected: Clock.dayKey(date) == key))
                        .disabled(Clock.date(fromKey: key).map(WorkCalendar.canRelease(on:)) != true)
                }
            }
            .frame(maxWidth: .infinity)
            Divider().overlay(Theme.ruleSoft)
            HStack(spacing: 8) {
                Spacer()
                Button("取消", action: done).buttonStyle(SecondaryButtonStyle()).fixedSize()
                Button("保存") {
                    let key = Clock.dayKey(date)
                    saving = true
                    Task {
                        let saved = await model.perform("已改到 \(key)") { try $0.reschedule(requirement, to: key) }
                        saving = false
                        if saved { done() }
                    }
                }
                .buttonStyle(PrimaryButtonStyle()).fixedSize()
                .keyboardShortcut(.defaultAction)
                .disabled(!WorkCalendar.canRelease(on: date) || Clock.dayKey(date) == requirement.releaseDate)
            }
        }
        .disabled(saving)
        .padding(18)
        .frame(width: 300)
        .background(Theme.sheet)
        .preferredColorScheme(.light)
    }
}

/// 一个格子里同时有当量和提交数，上线日用小标签标出来。悬停显示当天明细。
struct MonthCalendar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let now = Date()
        let c = Clock.calendar.dateComponents([.year, .month, .day], from: now)
        let year = c.year!, month = c.month!, today = c.day!
        let count = WorkCalendar.daysInMonth(year: year, month: month)
        let first = Clock.calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        let offset = (Clock.calendar.component(.weekday, from: first) + 5) % 7
        let daily = model.summary?.daily ?? [:]
        // 提交数、行数按平台口径（含合并提交），和当量对得上
        let commits = model.summary?.dailyCommits ?? [:]
        let lines = model.summary?.dailyLines ?? [:]
        let releases = Dictionary(grouping: model.requirements.filter { $0.stage != .closed }, by: \.effectiveReleaseDate)
        let slots: [Int?] = Array(repeating: nil, count: offset) + (1...count).map { $0 }
        let weeks = stride(from: 0, to: slots.count, by: 7).map { Array(slots[$0..<min($0 + 7, slots.count)]) }

        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("本月日历", subtitle: "\(year)年\(month)月") { legend }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                        Text("周" + name).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(name == "六" || name == "日" ? Theme.urgent.opacity(0.7) : Theme.ink3)
                            .frame(maxWidth: .infinity)
                    }
                }
                ForEach(weeks.indices, id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { column in
                            if column < weeks[week].count, let day = weeks[week][column] {
                                let key = String(format: "%04d-%02d-%02d", year, month, day)
                                DayCell(day: day, key: key, isToday: day == today, isFuture: day > today,
                                        value: daily[key] ?? 0, commits: commits[key] ?? 0, lines: lines[key] ?? 0,
                                        releases: releases[key] ?? [])
                            } else {
                                Color.clear.frame(maxWidth: .infinity).frame(height: 76)
                            }
                        }
                    }
                }
            }
        }
        .card()
    }

    private var legend: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                ForEach([0.15, 0.4, 0.75], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3).fill(Theme.moss.opacity(level)).frame(width: 12, height: 12)
                }
                Text("当量").font(.system(size: 12)).foregroundStyle(Theme.ink3)
            }
            ForEach([Stage.developing, .testing, .shipped], id: \.self) { stage in
                HStack(spacing: 5) {
                    Circle().fill(Theme.stageColor(stage)).frame(width: 7, height: 7)
                    Text(stage.rawValue).font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
            }
        }
    }
}

struct DayCell: View {
    @Environment(AppModel.self) private var model
    let day: Int, key: String, isToday: Bool, isFuture: Bool
    let value: Int, commits: Int, lines: Int
    let releases: [Requirement]
    @State private var hovering = false

    var body: some View {
        let schedule = WorkCalendar.day(key)
        // 400 以内浅，超过以后逐渐加深（和网页版的热度规则一致）
        let heat = value <= 0 ? 0 : (value <= 400 ? Double(value) / 400 * 0.3 : min(1, 0.3 + Double(value - 400) / 1200 * 0.7))
        let strong = heat > 0.45
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("\(day)")
                    .font(.system(size: 12, weight: isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(strong ? .white.opacity(0.85) : (schedule.workday ? Theme.ink3 : Theme.urgent.opacity(0.75)))
                if isToday {
                    Text("今天").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Theme.accent, in: Capsule())
                }
                Spacer(minLength: 0)
                if !releases.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(releases.prefix(3)) { r in Circle().fill(Theme.stageColor(r.stage)).frame(width: 6, height: 6) }
                    }
                    .padding(.horizontal, 5).frame(height: 14)
                    .background(Capsule().fill(Theme.sheet.opacity(0.9)))
                }
            }
            Spacer(minLength: 0)
            if isFuture {
                Text(schedule.workday ? " " : schedule.label.replacingOccurrences(of: "假期", with: ""))
                    .font(.system(size: 11)).foregroundStyle(Theme.urgent.opacity(0.55))
            } else {
                Text(value == 0 ? "0" : Today.integer(Double(value)))
                    .font(Theme.number(19)).tracking(-0.8)
                    .foregroundStyle(strong ? .white : (value == 0 ? Theme.ink3.opacity(0.7) : Theme.ink))
                Text(commits > 0 ? "\(commits) 次提交" : " ")
                    .font(.system(size: 11)).foregroundStyle(strong ? .white.opacity(0.75) : Theme.ink3)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 76)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill(schedule, heat)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(isToday ? Theme.accent : (hovering ? Theme.rule : Color.black.opacity(0.03)), lineWidth: isToday ? 2 : 1))
        .scaleEffect(hovering && !releases.isEmpty ? 1.02 : 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(tooltip(schedule))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if let first = releases.first { model.selectedRequirementId = first.id; model.page = .requirements }
        }
    }

    private func fill(_ schedule: WorkCalendar.Day, _ heat: Double) -> Color {
        if isFuture { return schedule.workday ? Theme.sunk.opacity(0.6) : Theme.urgentSoft.opacity(0.45) }
        if !schedule.workday { return value > 0 ? Theme.urgent.opacity(0.12 + heat * 0.5) : Theme.urgentSoft.opacity(0.7) }
        if value <= 0 { return Theme.sunk }
        return Theme.moss.opacity(0.1 + heat * 0.75)
    }

    private func tooltip(_ schedule: WorkCalendar.Day) -> String {
        var rows = ["\(key) · \(schedule.label)"]
        if !isFuture { rows.append("当量 \(value) · 代码 \(lines) 行 · 提交 \(commits) 次") }
        rows += releases.map { $0.stage == .shipped ? "已上线：\($0.title)" : "计划上线：\($0.title)（\($0.stage.rawValue)）" }
        return rows.joined(separator: "\n")
    }
}

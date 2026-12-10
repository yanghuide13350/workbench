import SwiftUI

/// 报表：任意一段时间（三天、一周、十天、一个月）按 Git 提交统计需求交付，
/// 可以让 AI 整理标题，勾选后复制八列到 Excel。
struct ReportView: View {
    @Environment(AppModel.self) private var model
    struct Filter: Equatable {
        let start: String
        let end: String
        let projectId: Int
    }

    private var filter: Filter {
        Filter(start: Clock.dayKey(model.reportStart), end: Clock.dayKey(model.reportEnd), projectId: model.reportProjectId)
    }

    @State private var detail: TaskReport.Row?

    enum Period: String, CaseIterable { case week = "本周", lastWeek = "上周", month = "本月", lastMonth = "上月", custom = "自定义" }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("报表", subtitle: "按 Git 提交统计这段时间做了哪些需求，复制八列到 Excel") {
                Button { Task { await generate() } } label: {
                    HStack(spacing: 6) {
                        if model.reportBusy == "generate" { ProgressView().controlSize(.small).tint(.white) }
                        Text(model.report == nil ? "生成报表" : "重新生成")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(large: true)).fixedSize()
                .disabled(!model.reportBusy.isEmpty)
            }
            controls
            table
        }
        .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 28)
        .task(id: filter) {
            if model.reportFilter != filter || (model.report == nil && model.reportBusy.isEmpty) {
                await generate()
            }
        }
        .sheet(item: $detail) { row in ReportDetailSheet(row: row) }
    }

    private var controls: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Segmented(options: Period.allCases.map { ($0, $0.rawValue) }, selection: Binding(
                    get: { model.reportPeriod }, set: { model.reportPeriod = $0; applyPeriod() }))
                    .frame(maxWidth: 360)
                Spacer()
                SelectField(options: [(0, "全部项目")] + model.projects.map { ($0.id, $0.name) }, selection: $model.reportProjectId)
                    .frame(maxWidth: 200)
            }
            HStack(spacing: 8) {
                DateField(date: Binding(get: { model.reportStart }, set: { model.reportStart = $0; model.reportPeriod = matchingPeriod() })).frame(maxWidth: 200)
                Text("至").foregroundStyle(Theme.ink3)
                DateField(date: Binding(get: { model.reportEnd }, set: { model.reportEnd = $0; model.reportPeriod = matchingPeriod() })).frame(maxWidth: 200)
                Text("\((Clock.daysBetween(filter.start, filter.end) ?? 0) + 1) 天")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink3)
            }
        }
        .card(padding: 16)
    }

    private var table: some View {
        let report = model.reportFilter == filter ? model.report : nil
        let rows = report?.rows ?? []
        let selected = rows.filter { model.reportSelection.contains($0.id) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let report {
                    Text("\(report.start) 至 \(report.end) · \(rows.count) 项 · \(rows.reduce(0) { $0 + $1.commits.count }) 条提交")
                        .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2)
                    if !report.aiError.isEmpty {
                        Label(report.aiError, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.amber).lineLimit(1)
                    } else if report.aiStatus == "success" {
                        Label("AI 已整理，记得复核", systemImage: "sparkles").font(.system(size: 12)).foregroundStyle(Theme.moss)
                    }
                } else {
                    Text(model.reportBusy == "generate" ? "正在读取 Git 提交…" : "选好时间范围后生成").font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Button { Task { await refine() } } label: {
                    HStack(spacing: 6) {
                        if model.reportBusy == "ai" { ProgressView().controlSize(.small) } else { Image(systemName: "sparkles") }
                        Text(model.reportBusy == "ai" ? "正在整理…" : (selected.isEmpty || selected.count == rows.count ? "AI 整理标题" : "AI 整理 \(selected.count) 项"))
                    }
                }
                .buttonStyle(SecondaryButtonStyle()).disabled(selected.isEmpty || !model.reportBusy.isEmpty)
                .help("把勾选的行整理成「【模块】做了什么」的标题，再提炼几条要点；有关联需求的以需求标题为准。只发提交说明和源码路径，不发源码内容")
                Button { copy(selected) } label: { Label(selected.isEmpty ? "复制到 Excel" : "复制 \(selected.count) 项到 Excel", systemImage: "doc.on.doc") }
                    .buttonStyle(PrimaryButtonStyle()).disabled(selected.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider().overlay(Theme.ruleSoft)
            if let errors = report?.errors, !errors.isEmpty {
                Label(errors.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.urgent).padding(.horizontal, 20).padding(.vertical, 8)
            }
            header
            if rows.isEmpty {
                EmptyNote(symbol: "tablecells", title: model.reportBusy == "generate" ? "正在生成…" : "这段时间没有可统计的提交",
                          detail: model.reportBusy == "generate" ? nil : "只统计你本人、改了 src 下业务代码、不是合并的提交")
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            ReportRowView(row: row, selected: model.reportSelection.contains(row.id)) {
                                if model.reportSelection.contains(row.id) { model.reportSelection.remove(row.id) } else { model.reportSelection.insert(row.id) }
                            } open: { detail = row } restore: {
                                guard let index = model.report?.rows.firstIndex(where: { $0.id == row.id }) else { return }
                                let parts = TaskReport.restore(row)
                                model.report!.rows.replaceSubrange(index...index, with: parts)
                                if model.reportSelection.contains(row.id) { model.reportSelection.formUnion(parts.map(\.id)) }
                            }
                            Divider().overlay(Theme.ruleSoft).padding(.leading, 56)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.sheet)
            .shadow(color: .black.opacity(0.055), radius: 18, y: 10))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var header: some View {
        let rows = model.report?.rows ?? []
        let all = !rows.isEmpty && rows.allSatisfy { model.reportSelection.contains($0.id) }
        return HStack(spacing: 14) {
            Button {
                model.reportSelection = all ? [] : Set(rows.map(\.id))
            } label: { CheckBox(on: all, partial: !all && !model.reportSelection.isEmpty) }
                .buttonStyle(.plain).frame(width: 22)
            Text("需求 / 项目").frame(maxWidth: .infinity, alignment: .leading)
            Text("状态").frame(width: 76, alignment: .leading)
            Text("提交时间").frame(width: 150, alignment: .leading)
            Text("代码分支").frame(width: 200, alignment: .leading)
            Text("提交").frame(width: 60, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
        .padding(.horizontal, 20).frame(height: 36)
        .background(Theme.sunk.opacity(0.6))
    }

    // MARK: 范围

    private func applyPeriod() {
        let today = Date()
        let weekStart = Equivalent.weekStart(today)
        let monthStart = Equivalent.monthStart(today)
        switch model.reportPeriod {
        case .week: model.reportStart = weekStart; model.reportEnd = today
        case .lastWeek: model.reportStart = Clock.calendar.date(byAdding: .day, value: -7, to: weekStart)!; model.reportEnd = Clock.calendar.date(byAdding: .day, value: -1, to: weekStart)!
        case .month: model.reportStart = monthStart; model.reportEnd = today
        case .lastMonth:
            model.reportStart = Clock.calendar.date(byAdding: .month, value: -1, to: monthStart)!
            model.reportEnd = Clock.calendar.date(byAdding: .day, value: -1, to: monthStart)!
        case .custom: break
        }
    }

    private func matchingPeriod() -> Period {
        for candidate in [Period.week, .lastWeek, .month, .lastMonth] {
            var s = Date(), e = Date()
            let today = Date(), weekStart = Equivalent.weekStart(today), monthStart = Equivalent.monthStart(today)
            switch candidate {
            case .week: s = weekStart; e = today
            case .lastWeek: s = Clock.calendar.date(byAdding: .day, value: -7, to: weekStart)!; e = Clock.calendar.date(byAdding: .day, value: -1, to: weekStart)!
            case .month: s = monthStart; e = today
            case .lastMonth: s = Clock.calendar.date(byAdding: .month, value: -1, to: monthStart)!; e = Clock.calendar.date(byAdding: .day, value: -1, to: monthStart)!
            case .custom: break
            }
            if Clock.dayKey(s) == Clock.dayKey(model.reportStart) && Clock.dayKey(e) == Clock.dayKey(model.reportEnd) { return candidate }
        }
        return .custom
    }

    // MARK: 操作

    private func generate() async {
        guard let store = model.store else { return }
        let requested = filter, operation = UUID()
        model.reportOperation = operation
        model.reportFilter = requested
        model.report = nil
        model.reportSelection = []
        guard requested.start <= requested.end else {
            model.reportBusy = ""
            model.show("结束日期不能早于开始日期", error: true)
            return
        }
        model.reportBusy = "generate"
        let project = requested.projectId == 0 ? nil : requested.projectId
        let result = await Task.detached { Result { try TaskReport.generate(store: store, start: requested.start, end: requested.end, projectId: project) } }.value
        guard model.reportOperation == operation else { return }
        model.reportBusy = ""
        guard filter == requested else { return }
        switch result {
        case .success(let report):
            model.report = report
            model.reportSelection = Set(report.rows.map(\.id))
        case .failure(let error):
            model.show(error.localizedDescription, error: true)
        }
    }

    private func refine() async {
        guard let store = model.store, let report = model.report else { return }
        let operation = model.reportOperation
        model.reportBusy = "ai"
        let ids = model.reportSelection
        let refined = await Task.detached { TaskReport.refine(report, config: AI.load(store), ids: ids) }.value
        guard model.reportOperation == operation else { return }
        model.reportBusy = ""
        guard model.reportFilter == filter else { return }
        // 等待期间重新生成过就不覆盖
        guard model.report?.start == report.start, model.report?.end == report.end, model.report?.rows.count == report.rows.count else { return }
        model.report = refined
        // 合并掉的行不再存在：勾选只保留还在的行
        model.reportSelection.formIntersection(Set(refined.rows.map(\.id)))
        model.show(refined.aiStatus == "success" ? "整理好了，复核一下；不满意的行可以还原" : (refined.aiStatus == "skipped" ? "先勾选要整理的行" : refined.aiError),
                   error: refined.aiStatus == "fallback")
    }

    private func copy(_ rows: [TaskReport.Row]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TaskReport.tsv(rows), forType: .string)
        model.show("已复制 \(rows.count) 项（不含表头），直接粘贴到 Excel")
    }
}

struct CheckBox: View {
    let on: Bool
    var partial = false
    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(on || partial ? Theme.accent : Theme.sheet)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(on || partial ? .clear : Theme.ink3.opacity(0.5), lineWidth: 1.2))
            .overlay(Image(systemName: partial ? "minus" : "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white).opacity(on || partial ? 1 : 0))
            .frame(width: 18, height: 18)
    }
}

struct ReportRowView: View {
    let row: TaskReport.Row
    let selected: Bool
    let toggle: () -> Void
    let open: () -> Void
    var restore: () -> Void = {}
    @State private var hovering = false

    private var statusColor: (Color, Color) {
        switch row.cells[5] {
        case "已上线": return (Theme.moss, Theme.mossSoft)
        case "测试中": return (Theme.amber, Theme.amberSoft)
        case "开发中": return (Theme.slate, Theme.slateSoft)
        default: return (Theme.ink3, Theme.sunk)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button(action: toggle) { CheckBox(on: selected) }.buttonStyle(.plain).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.cells[1]).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if !row.points.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(row.points, id: \.self) { point in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Circle().fill(Theme.ink3).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                Text(point)
                            }
                        }
                    }
                    .font(.system(size: 12.5)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Text(row.cells[0])
                    Text("·")
                    Text(row.titleSource).foregroundStyle(row.titleSource.contains("请复核") || row.titleSource.contains("待") ? Theme.amber : Theme.ink3)
                    if !row.originalTitle.isEmpty {
                        Text("·")
                        Text((row.mergedFrom.isEmpty ? "原标题：" : "原来是：") + row.originalTitle).lineLimit(1).truncationMode(.tail).help(row.originalTitle)
                        Button(row.mergedFrom.isEmpty ? "还原" : "拆开", action: restore).buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.cells[5]).font(.system(size: 12, weight: .semibold)).foregroundStyle(statusColor.0)
                .padding(.horizontal, 8).frame(height: 22).background(statusColor.1, in: Capsule())
                .frame(width: 76, alignment: .leading)
            Text(row.cells[3] == row.cells[4] ? row.cells[3] : "\(row.cells[3].dropFirst(5)) → \(row.cells[4].dropFirst(5))")
                .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.ink2)
                .frame(width: 150, alignment: .leading)
            Text(row.cells[6]).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink2)
                .lineLimit(2).truncationMode(.middle).frame(width: 200, alignment: .leading)
            Button(action: open) {
                HStack(spacing: 3) { Text("\(row.commits.count)"); Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)) }
            }
            .buttonStyle(QuietButtonStyle(color: Theme.accent)).frame(width: 60, alignment: .trailing)
            .help("看提交明细和统计依据")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(hovering ? Theme.sunk.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: open)
    }
}

struct ReportDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let row: TaskReport.Row

    var body: some View {
        DialogFrame(symbol: "list.bullet.rectangle", title: row.cells[1], subtitle: "\(row.cells[0]) · \(row.cells[6]) · \(row.cells[5])", width: 620) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(row.evidence).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    ForEach(row.commits, id: \.sha) { commit in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(commit.subject).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink).textSelection(.enabled)
                            if !commit.body.isEmpty {
                                Text(commit.body).font(.system(size: 12.5)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                            }
                            HStack(spacing: 8) {
                                Text(commit.date)
                                Text(String(commit.sha.prefix(10))).font(.system(size: 11.5, design: .monospaced))
                                Text("\(commit.sourceFiles.count) 个源码文件")
                            }
                            .font(.system(size: 12)).foregroundStyle(Theme.ink3)
                        }
                        .padding(.vertical, 6)
                        Divider().overlay(Theme.ruleSoft)
                    }
                }
                .padding(24)
            }
            .frame(height: 440)
        } footer: {
            Spacer()
            Button("关闭") { dismiss() }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
        }
    }
}

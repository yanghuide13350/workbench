import SwiftUI
import AppKit

struct ReplyBody: View {
    typealias Block = ReplyBlocks.Block
    let blocks: [Block]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                render(blocks[index])
                    .padding(.top, index == 0 ? 0 : gap(blocks[index - 1], blocks[index]))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func gap(_ previous: Block, _ next: Block) -> CGFloat {
        switch (previous, next) {
        case (.heading, _), (.requirement, _): return 9
        case (_, .heading), (_, .requirement): return 22
        case (.bullet, .bullet), (.numbered, .numbered): return 8
        case (_, .details): return 10
        default: return 14
        }
    }

    @ViewBuilder private func render(_ block: Block) -> some View {
        switch block {
        case .heading(let text, let level):
            Text(MarkdownText.inline(text))
                .font(.system(size: level <= 2 ? 17 : 15.5, weight: .semibold))
                .foregroundStyle(Theme.ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text): prose(text)
        case .bullet(let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Circle().fill(Theme.ink3).frame(width: 4, height: 4)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                prose(text)
            }.padding(.leading, CGFloat(depth) * 14 + 3)
        case .numbered(let number, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(number).font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.brand).frame(minWidth: 16, alignment: .trailing)
                prose(text)
            }.padding(.leading, CGFloat(depth) * 14)
        case .quote(let text):
            prose(text, color: Theme.ink2).padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Theme.rule).frame(width: 3) }
        case .code(let code, let language):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(language.isEmpty ? "代码" : language).lineLimit(1)
                    Spacer()
                    ReplyCopy(text: code)
                }.font(.caption).foregroundStyle(Theme.ink2)
                ScrollView(.horizontal) {
                    Text(verbatim: code).font(.system(size: 12.5, design: .monospaced))
                        .lineSpacing(4).foregroundStyle(Theme.ink).fixedSize()
                }.scrollIndicators(.automatic)
            }.padding(11).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10))
        case .table(let rows):
            if (rows.first?.count ?? 0) > 3 {
                ScrollView(.horizontal) { table(rows).frame(width: CGFloat(rows[0].count) * 126) }
                    .scrollIndicators(.automatic)
            } else { table(rows) }
        case .details(let title, let children):
            DisclosureGroup {
                ReplyBody(blocks: children).padding(.top, 8)
            } label: {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
            }.tint(Theme.ink2)
        case .requirement(let title, let id):
            ReplyRequirement(title: title, id: id)
        case .rule: Divider()
        }
    }

    private func prose(_ text: String, color: Color = Color(hex: 0x36383B)) -> some View {
        Text(MarkdownText.inline(text)).font(.system(size: 14)).foregroundStyle(color)
            .lineSpacing(6).fixedSize(horizontal: false, vertical: true)
    }

    private func table(_ rows: [[String]]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                if i > 0 { Divider() }
                HStack(alignment: .top, spacing: 10) {
                    ForEach(rows[i].indices, id: \.self) { j in
                        Text(MarkdownText.inline(rows[i][j]))
                            .font(.system(size: 13, weight: i == 0 ? .semibold : .regular))
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(9).background(i == 0 ? Theme.sunk : Theme.sheet)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.rule))
    }
}

private struct ReplyCopy: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
        }.buttonStyle(.plain).task(id: copied) {
            if copied {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }
}

/// 只认匹配本机编号和标题的需求。所有操作由用户点击，提测仍经过原确认弹窗。
private struct ReplyRequirement: View {
    @Environment(AppModel.self) private var model
    let title: String
    let id: String
    @State private var branch: BranchInfo?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: title).font(.system(size: 15.5, weight: .semibold))
                .lineSpacing(3).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            if let item = model.requirement(id), item.title == title {
                HStack(spacing: 8) {
                    StageBadge(stage: item.stage).help("当前工作台状态")
                    Text(item.projectName).lineLimit(1).help(item.projectName)
                    if !item.effectiveReleaseDate.isEmpty {
                        Text(item.effectiveReleaseDate).monospacedDigit().fixedSize()
                            .help(item.shippedDay == nil ? "计划上线" : "实际上线")
                    }
                }.font(.system(size: 12)).foregroundStyle(Theme.ink2)
                HStack(spacing: 16) {
                    Button("查看需求") {
                        model.selectedRequirementId = item.id
                        model.page = .requirements
                        model.agent.showing = false
                    }
                    if !item.branchName.isEmpty {
                        Button(loading ? "加载中…" : "查看分支") {
                            Task { await openBranch(item) }
                        }.disabled(loading).help(item.branchName)
                    }
                    if item.isOpen, item.actions.contains(.submit), let project = model.project(item.projectId) {
                        Button("提测…") { model.confirmRelease(item, .submit) }
                            .help("核对分支并确认是否提测到 " + project.testLine)
                            .disabled(model.agent.running || model.releasing || model.pendingRelease != nil)
                    }
                }.font(.system(size: 13, weight: .medium)).buttonStyle(.plain).foregroundStyle(Theme.brand)
            }
        }.sheet(item: $branch) { selected in
            VStack(spacing: 0) {
                BranchDetail(branch: selected) { branch = nil }
                HStack {
                    Text("分支名")
                    Spacer()
                    ReplyCopy(text: selected.name)
                }.padding(14).background(Theme.sunk)
            }.frame(width: 420, height: 540)
        }
    }

    private func openBranch(_ item: Requirement) async {
        loading = true
        defer { loading = false }
        if model.branchesLoading { model.show("正在扫描分支，请稍后再试"); return }
        if model.branchesLoadedAt == nil { await model.loadBranches() }
        else { await model.refreshBranchesIfHeadsChanged() }
        branch = model.branches.first { $0.projectId == item.projectId && $0.name == item.branchName }
        if branch == nil { model.show("当前仓库中未找到该分支", error: true) }
    }
}

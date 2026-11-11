import SwiftUI

/// 弹窗外框：标题区 + 内容 + 底部按钮栏，所有弹窗共用，保证节奏一致。
struct DialogFrame<Content: View, Footer: View>: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var tint: Color = Theme.accent
    var soft: Color = Theme.sunk
    var width: CGFloat = 560
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                IconTile(symbol: symbol, tint: tint, soft: soft, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.ink3).lineLimit(2)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 18)
            Divider().overlay(Theme.ruleSoft)
            content()
            Divider().overlay(Theme.ruleSoft)
            HStack(spacing: 10) { footer() }
                .padding(.horizontal, 24).padding(.vertical, 14)
                .background(Theme.sunk.opacity(0.6))
        }
        .frame(width: width)
        .background(Theme.sheet)
        .scrollIndicators(.never)
        .preferredColorScheme(.light)
    }
}

/// 新建 / 编辑需求。新建时默认顺手建分支，分支名自己填或让 AI 起，不预填。
struct RequirementEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let editing: Requirement?

    @State private var title = ""
    @State private var projectId = 0
    @State private var releaseDate = Clock.date(fromKey: Clock.addDays(Clock.dayKey(), 7)) ?? Date()
    @State private var description = ""
    @State private var explanation = ""
    @State private var linkMode = LinkMode.new
    @State private var branchName = ""
    @State private var baseBranch = ""
    @State private var existingBranch = ""
    @State private var branches: [String] = []
    @State private var loadingBranches = false
    @State private var saving = false
    @State private var error: String?
    @State private var aiBusy = false
    @State private var aiNote: String?

    enum LinkMode: String, CaseIterable { case new = "建新分支", existing = "用已有分支", none = "先不关联" }

    var body: some View {
        DialogFrame(symbol: editing == nil ? "plus" : "pencil", title: editing == nil ? "新建需求" : "编辑需求",
                    subtitle: editing == nil ? "填好上线日期，保存时可以顺手把开发分支建了" : editing?.title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    FormField("需求标题") {
                        TextField("", text: $title, prompt: Text("例如：文件批量导出").foregroundStyle(Theme.ink3)).fieldBox()
                    }
                    HStack(alignment: .top, spacing: 14) {
                        FormField("所属项目", hint: editing?.branchName.isEmpty == false ? "已经关联分支，不能换项目" : nil) {
                            Picker("", selection: $projectId) {
                                ForEach(model.projects) { Text($0.name).tag($0.id) }
                            }
                            .labelsHidden().buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
                            .controlBox()
                            .disabled(editing?.branchName.isEmpty == false)
                        }
                        FormField("计划上线") {
                            DatePicker("", selection: $releaseDate, displayedComponents: .date)
                                .labelsHidden().datePickerStyle(.stepperField)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .controlBox()
                        }
                        .frame(width: 160)
                    }
                    FormField("说明和验收标准") {
                        TextField("", text: $description, prompt: Text("要解决什么问题？做完应该是什么样？").foregroundStyle(Theme.ink3), axis: .vertical)
                            .lineLimit(3...8).fieldBox()
                    }
                    if editing == nil { branchSection }
                    FormField("分支说明", hint: "选填，写这个分支具体做哪些事，发版说明会用到") {
                        TextField("", text: $explanation, axis: .vertical).lineLimit(1...4).fieldBox()
                    }
                }
                .padding(24)
            }
            .frame(height: editing == nil ? 520 : 400)
        } footer: {
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.urgent).lineLimit(2)
            }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button {
                save()
            } label: {
                HStack(spacing: 6) {
                    if saving { ProgressView().controlSize(.small).tint(.white) }
                    Text(editing == nil ? "保存需求" : "保存修改")
                }
            }
            .buttonStyle(PrimaryButtonStyle(large: true))
            .keyboardShortcut(.defaultAction)
            .disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty || projectId == 0)
        }
        .onAppear(perform: load)
        .onChange(of: projectId) { _, _ in loadBranches() }
    }

    private var branchSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("开发分支").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                if loadingBranches { ProgressView().controlSize(.mini) }
                Spacer()
            }
            Segmented(options: LinkMode.allCases.map { ($0, $0.rawValue) }, selection: $linkMode)
            switch linkMode {
            case .new:
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("分支名").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                            Spacer()
                            AIBranchButton(busy: aiBusy) { suggest() }
                        }
                        .frame(height: Theme.formLabelHeight)
                        TextField("", text: $branchName, prompt: Text("比如 feature/export-excel").foregroundStyle(Theme.ink3)).fieldBox(mono: true)
                        if let aiNote { Text(aiNote).font(.system(size: 12)).foregroundStyle(aiNote.hasPrefix("AI") ? Theme.moss : Theme.urgent) }
                    }
                    FormField("从哪个分支建") {
                        Picker("", selection: $baseBranch) { ForEach(branches, id: \.self) { Text($0).tag($0) } }
                            .labelsHidden().buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
                            .controlBox()
                    }
                    .frame(width: 170)
                }
                Label("只在本机建分支，不切换你的工作区，也不推送", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3)
            case .existing:
                BranchPicker(branches: branches.filter { !(model.project(projectId)?.mainlines.contains($0) ?? false) },
                             selection: $existingBranch)
            case .none:
                Label("之后可以在需求详情里再关联", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3)
            }
        }
        .padding(16)
        .background(Theme.sunk.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ruleSoft))
    }

    private func suggest() {
        guard let store = model.store, let project = model.project(projectId) else { return }
        let title = title, description = description, explanation = explanation
        aiBusy = true; aiNote = nil
        Task {
            let result = await Task.detached { Result { try AI.suggestBranch(store: store, project: project, title: title, description: description, explanation: explanation) } }.value
            aiBusy = false
            switch result {
            case .success(let name): branchName = name; aiNote = "AI 起的名字，可以再改"
            case .failure(let failure): aiNote = failure.localizedDescription
            }
        }
    }

    private func load() {
        if let r = editing {
            title = r.title; projectId = r.projectId; description = r.description; explanation = r.branchExplanation
            releaseDate = Clock.date(fromKey: r.releaseDate) ?? releaseDate
        } else {
            projectId = model.projects.first?.id ?? 0
        }
        loadBranches()
    }

    private func loadBranches() {
        guard editing == nil, let store = model.store, let project = model.project(projectId) else { return }
        loadingBranches = true
        Task {
            let names = await Task.detached { (try? store.branchNames(project)) ?? [] }.value
            branches = names
            baseBranch = names.contains(project.baseBranch) ? project.baseBranch : (names.first ?? "")
            existingBranch = ""
            loadingBranches = false
        }
    }

    private func save() {
        guard let store = model.store else { return }
        let draft = RequirementDraft(id: editing?.id, projectId: projectId, title: title, description: description,
                                     releaseDate: Clock.dayKey(releaseDate), startDate: editing?.startDate ?? "", branchExplanation: explanation)
        if editing == nil, linkMode == .existing, existingBranch.isEmpty { error = "选一个已有分支，或者改成先不关联"; return }
        if editing == nil, linkMode == .new, branchName.trimmingCharacters(in: .whitespaces).isEmpty {
            error = "填个分支名，或者点「AI 起名」"; return
        }
        let link: BranchLink = editing != nil ? .none : {
            switch linkMode {
            case .new: return .new(name: branchName, base: baseBranch)
            case .existing: return .existing(existingBranch)
            case .none: return .none
            }
        }()
        saving = true; error = nil
        Task {
            let result = await Task.detached { Result { try store.saveRequirement(draft, link: link) } }.value
            saving = false
            switch result {
            case .success(let saved):
                model.selectedRequirementId = saved.id
                model.page = .requirements
                model.show(saved.warning ?? (editing == nil ? "需求已保存" : "已保存修改"), error: saved.warning != nil)
                await model.reloadRequirements()
                dismiss()
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

/// 可搜索的分支列表：几百个分支时靠打字筛。
struct BranchPicker: View {
    let branches: [String]
    @Binding var selection: String
    @State private var query = ""

    var body: some View {
        let shown = Array(branches.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }.prefix(200))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                TextField("", text: $query, prompt: Text("搜索 \(branches.count) 个分支").foregroundStyle(Theme.ink3)).textFieldStyle(.plain)
            }
            .fieldBox()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(shown, id: \.self) { name in
                        Button { selection = name } label: {
                            HStack {
                                Text(name).font(.system(size: 12.5, design: .monospaced)).lineLimit(1)
                                    .foregroundStyle(selection == name ? .white : Theme.ink)
                                Spacer()
                                if selection == name { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                            }
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selection == name ? Theme.accent : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if shown.isEmpty {
                        Text("没有匹配的分支").font(.system(size: 12.5)).foregroundStyle(Theme.ink3).padding(10)
                    }
                }
                .padding(4)
            }
            .frame(height: 170)
            .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
        }
    }
}

/// 给需求补一个分支，或者换一个。
struct LinkBranchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let requirement: Requirement
    /// 从卡片上的「建分支」打开：保存后顺手切过去。
    var switchAfter = false
    @State private var mode = RequirementEditor.LinkMode.new
    @State private var branches: [String] = []
    @State private var name = ""
    @State private var base = ""
    @State private var existing = ""
    @State private var error: String?
    @State private var aiBusy = false

    var body: some View {
        DialogFrame(symbol: "arrow.triangle.branch", title: requirement.branchName.isEmpty ? "关联分支" : "更换分支",
                    subtitle: requirement.title, width: 520) {
            VStack(alignment: .leading, spacing: 16) {
                if !requirement.branchName.isEmpty {
                    Label("现在关联的是 \(requirement.branchName)。换了以后原来的记进变更记录，Git 分支不会删。", systemImage: "info.circle")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Segmented(options: [(RequirementEditor.LinkMode.new, "建新分支"), (.existing, "用已有分支")], selection: $mode)
                if mode == .new {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("分支名").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                            Spacer()
                            AIBranchButton(busy: aiBusy) { suggest() }
                        }
                        .frame(height: Theme.formLabelHeight)
                        TextField("", text: $name, prompt: Text("比如 feature/export-excel").foregroundStyle(Theme.ink3)).fieldBox(mono: true)
                    }
                    FormField("从哪个分支建") {
                        Picker("", selection: $base) { ForEach(branches, id: \.self) { Text($0).tag($0) } }
                            .labelsHidden().buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading).controlBox()
                    }
                } else {
                    BranchPicker(branches: branches.filter { !(model.project(requirement.projectId)?.mainlines.contains($0) ?? false) },
                                 selection: $existing)
                }
            }
            .padding(24)
        } footer: {
            if !requirement.branchName.isEmpty {
                Button("解除关联") { apply(.none) }.buttonStyle(QuietButtonStyle(color: Theme.urgent))
            }
            if let error { Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.urgent).lineLimit(2) }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button(switchAfter ? "建好并切过去" : "保存") { apply(mode == .new ? .new(name: name, base: base) : .existing(existing)) }
                .buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
                .disabled(mode == .existing ? existing.isEmpty : name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .task {
            guard let store = model.store, let project = model.project(requirement.projectId) else { return }
            branches = await Task.detached { (try? store.branchNames(project)) ?? [] }.value
            base = branches.contains(project.baseBranch) ? project.baseBranch : (branches.first ?? "")
        }
    }

    private func suggest() {
        guard let store = model.store, let project = model.project(requirement.projectId) else { return }
        let r = requirement
        aiBusy = true; error = nil
        Task {
            let result = await Task.detached { Result { try AI.suggestBranch(store: store, project: project, title: r.title, description: r.description, explanation: r.branchExplanation) } }.value
            aiBusy = false
            switch result {
            case .success(let suggested): name = suggested
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private func apply(_ link: BranchLink) {
        guard let store = model.store else { return }
        let id = requirement.id, expected: String? = requirement.branchName.isEmpty ? nil : requirement.branchName
        Task {
            let result = await Task.detached { Result { try store.linkBranch(requirementId: id, link, replacing: expected) } }.value
            switch result {
            case .success:
                model.show("分支关联已更新")
                await model.reloadRequirements()
                dismiss()
                if switchAfter, let updated = model.requirement(id) { await model.switchBranch(updated) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}

/// 已上线的需求要在原分支上继续修：记一笔修复，原需求保持按时上线，修复有自己的上线日期。
struct FixSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let parent: Requirement
    @State private var title = ""
    @State private var releaseDate = Clock.date(fromKey: Clock.addDays(Clock.dayKey(), 3)) ?? Date()
    @State private var switchAfter = true
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        DialogFrame(symbol: "wrench.and.screwdriver", title: "在原分支上继续修", subtitle: parent.title,
                    tint: Theme.slate, soft: Theme.slateSoft, width: 520) {
            VStack(alignment: .leading, spacing: 16) {
                Label("原需求按 \(parent.shippedAt.prefix(10)) 上线算，不会变成延期。这次的改动记在修复上，有自己的上线日期。",
                      systemImage: "info.circle")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    FormField("修复标题") {
                        TextField("", text: $title).fieldBox()
                    }
                    FormField("计划上线") {
                        DatePicker("", selection: $releaseDate, displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.stepperField)
                            .frame(maxWidth: .infinity, alignment: .leading).controlBox()
                    }
                    .frame(width: 160)
                }
                FormField("分支") {
                    Text(parent.branchName).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink2)
                        .lineLimit(1).truncationMode(.middle)
                }
                if parent.presence == .present {
                    Toggle("建好后切到这个分支", isOn: $switchAfter).toggleStyle(.checkbox).font(.system(size: 13))
                }
            }
            .padding(24)
        } footer: {
            if let error { Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.urgent).lineLimit(2) }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button("记一笔修复") { save() }
                .buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.defaultAction)
                .disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { title = "【修复】" + parent.title }
    }

    private func save() {
        guard let store = model.store else { return }
        let parent = parent, title = title, date = Clock.dayKey(releaseDate), switchAfter = switchAfter && parent.presence == .present
        saving = true; error = nil
        Task {
            let result = await Task.detached { Result { try store.createFix(of: parent, title: title, releaseDate: date) } }.value
            saving = false
            switch result {
            case .success(let id):
                model.show("已记一笔修复")
                await model.reloadRequirements()
                model.selectedRequirementId = id
                model.page = .requirements
                dismiss()
                if switchAfter, let fix = model.requirement(id) { await model.switchBranch(fix) }
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

/// 提测 / 发布前的确认：把要做的事一条条写清楚。
struct ReleaseConfirmSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let pending = model.pendingRelease, let project = model.project(pending.requirement.projectId) {
            let target = model.target(of: pending.action, in: project)
            let isRelease = pending.action == .release
            DialogFrame(symbol: isRelease ? "paperplane.fill" : "arrow.up.circle.fill",
                        title: isRelease ? "发布到生产分支 \(target)" : "提测到 \(target)",
                        subtitle: pending.requirement.title,
                        tint: isRelease ? Theme.amber : Theme.slate, soft: isRelease ? Theme.amberSoft : Theme.slateSoft,
                        width: 520) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        branchChip(pending.requirement.branchName)
                        Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
                        branchChip("origin/" + target, strong: true)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        step(1, "拉取 origin/\(target) 的最新提交")
                        step(2, "在临时工作区里把分支合进去")
                        step(3, "推送到 origin/\(target)，成功后更新本地 \(target)")
                        if isRelease { step(4, "自动存一份发版说明，之后可以改") }
                    }
                    Label("不切换你的工作区，不跑仓库的 hooks。有冲突、分支中途有新提交，都会停下来，不推送。你正停在目标分支上也没关系，推完会帮你快进。",
                          systemImage: "lock.shield")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if isRelease {
                        Label("进了生产分支只代表代码合进去了，实际部署还要另外确认。", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.amber)
                    }
                }
                .padding(24)
            } footer: {
                if model.releasing {
                    ProgressView().controlSize(.small)
                    Text("正在合并和推送…").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                }
                Spacer()
                Button("取消") { model.pendingRelease = nil }
                    .buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction).disabled(model.releasing)
                Button("合进 \(target) 并推送") { Task { await model.runRelease() } }
                    .buttonStyle(PrimaryButtonStyle(danger: isRelease, large: true))
                    .keyboardShortcut(.defaultAction).disabled(model.releasing)
            }
            .interactiveDismissDisabled(model.releasing)
        }
    }

    private func branchChip(_ name: String, strong: Bool = false) -> some View {
        Text(name).font(.system(size: 12.5, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(strong ? .white : Theme.ink)
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(strong ? Theme.accent : Theme.sunk))
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(Theme.ink2)
                .frame(width: 24, height: 24).background(Circle().fill(Theme.sunk))
                .overlay(Circle().strokeBorder(Theme.rule))
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.ink)
        }
    }
}

/// 发版说明：发布成功后自动弹出，可改可复制。
/// 发版说明：发给产品看的。刚发布完打开时，配了 AI 就按生产分支和需求分支的代码差异自动写一份；
/// 可以直接改，关掉或复制时自动保存，没有单独的保存按钮。
struct ReleaseNoteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let noteId: String
    @State private var note: ReleaseNotes.Note?
    @State private var content = ""
    @State private var error: String?
    @State private var generating = false
    @State private var aiReady = false
    @State private var source = "按需求标题生成"

    var body: some View {
        DialogFrame(symbol: "doc.text.fill", title: "发版说明",
                    subtitle: note.map { "\($0.projectName) · 仓库 \($0.repositoryName) · \($0.branchName)" },
                    tint: Theme.moss, soft: Theme.mossSoft, width: 580) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    TextEditor(text: $content)
                        .font(.system(size: 14)).lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                        .padding(12)
                        .disabled(generating)
                        .opacity(generating ? 0.35 : 1)
                    if generating {
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("AI 正在对比生产分支和需求分支的代码…")
                                .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                        }
                    }
                }
                .frame(height: 260)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
                Text("\(source)，可以直接改，改动会自动保存。复制时会带上仓库名。")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3)
                if let error { Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.urgent).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(24)
        } footer: {
            Button {
                persist()
                let text = (note.map { "仓库：\($0.repositoryName)\n" } ?? "") + content
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                model.show("发版说明已复制")
            } label: { Label("复制", systemImage: "doc.on.doc") }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .disabled(generating || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button { generate() } label: {
                Label(source.hasPrefix("AI") ? "重新生成" : "AI 生成", systemImage: "sparkles")
            }
            .buttonStyle(SecondaryButtonStyle(large: true))
            .disabled(generating || !aiReady)
            .help(aiReady ? "把需求、提交说明和代码差异发给设置里配置的 AI，写一份给产品看的说明" : "先在设置里配好 AI")
            Spacer()
            Button("完成") { persist(); dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
        }
        .task {
            load()
            aiReady = model.store.map { AI.load($0).isReady } ?? false
            // 刚生成、还没人改过的才自动让 AI 写，免得覆盖手改的内容
            if aiReady, note?.revision == 0 { generate() }
        }
        .onDisappear { persist() }
    }

    private func load() {
        guard let store = model.store else { return }
        note = (try? ReleaseNotes.notes(store: store))?.first { $0.id == noteId }
        content = note?.content ?? ""
        if (note?.revision ?? 0) > 0 { source = "上次保存的内容" }
    }

    /// 内容有变化就存，没变化或空的不动。
    private func persist() {
        guard let store = model.store, let note, !generating else { return }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != note.content.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        do {
            try ReleaseNotes.save(store: store, id: note.id, revision: note.revision, content: content)
            self.note = (try? ReleaseNotes.notes(store: store))?.first { $0.id == noteId }
        } catch { self.error = error.localizedDescription }
    }

    private func generate() {
        guard let store = model.store else { return }
        persist()
        generating = true; error = nil
        let id = noteId
        Task {
            let result = await Task.detached { Result { try ReleaseNotes.generate(store: store, id: id) } }.value
            generating = false
            switch result {
            case .success(let text):
                note = (try? ReleaseNotes.notes(store: store))?.first { $0.id == noteId }
                content = text
                source = "AI 根据代码差异写的"
            case .failure(let failure):
                error = "AI 没写成：\(failure.localizedDescription)"
            }
        }
    }
}

/// AI 起分支名的小按钮。
struct AIBranchButton: View {
    let busy: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                Text(busy ? "正在想…" : "AI 起名")
            }
        }
        .buttonStyle(QuietButtonStyle(color: Theme.accent))
        .disabled(busy)
        .help("根据需求标题和说明，让 AI 拟一个英文分支名（只发标题和说明）")
    }
}

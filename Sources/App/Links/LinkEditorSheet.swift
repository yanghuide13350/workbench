import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct LinkEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let editing: QuickLink?
    let defaultGroup: String

    @State private var tab = 0
    @State private var title = ""
    @State private var groupName = ""
    @State private var dualEnv = false
    @State private var url = ""
    @State private var prodUrl = ""
    @State private var note = ""
    @State private var color = LinkColorToken.blue.rawValue
    @State private var icon = ""
    @State private var customIcon = ""
    @State private var projectIds: Set<Int> = []
    @State private var pinned = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var importingIcon = false
    @State private var placement: LinkPlacement?
    @State private var arranging = false
    @State private var arrangementTask: Task<Void, Never>?


    var body: some View {
        let groupOptions = Array(Set(model.linkGroups + [groupName].filter { !$0.isEmpty })).sorted { a, b in
            let ia = model.linkGroups.firstIndex(of: a) ?? Int.max
            let ib = model.linkGroups.firstIndex(of: b) ?? Int.max
            return (ia, a) < (ib, b)
        }
        DialogFrame(symbol: editing == nil ? "plus" : "pencil",
                    title: editing == nil ? "新建网址" : "编辑网址",
                    width: 560) {
            VStack(spacing: 16) {
                Segmented(options: [(0, "基本信息"), (1, "图标与配色"), (2, "更多设置")], selection: $tab)
                    .padding(.horizontal, 24)
                ScrollView {
                    Group {
                        switch tab {
                        case 1: appearanceFields
                        case 2: extraFields
                        default: basicFields(groupOptions)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 4)
                }
                .id(tab)
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: tab == 0 && dualEnv ? 448 : 370)
            }
            .padding(.vertical, 18)
            .disabled(arranging)
        } footer: {
            if let editing {
                Button("删除", role: .destructive) { confirmDelete = true }
                    .buttonStyle(QuietButtonStyle(color: Theme.urgent))
                    .confirmationDialog("删除「\(editing.title)」？", isPresented: $confirmDelete) {
                        Button("删除", role: .destructive) {
                            do {
                                try model.store?.deleteLink(editing.id)
                                model.reloadLinks()
                                model.show("已删除「\(editing.title)」")
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                        Button("取消", role: .cancel) {}
                    }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.urgent).lineLimit(2)
            }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button(editing == nil ? "添加" : "保存") { save() }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .keyboardShortcut(.defaultAction)
                .disabled(arranging)
        }
        .onDisappear { arrangementTask?.cancel() }
        .onChange(of: dualEnv) { placement = nil }
        .onChange(of: groupName) { _, newGroup in
            if placement?.group != newGroup { placement = nil }
        }
        .onAppear {
            if let editing {
                title = editing.title
                groupName = editing.groupName
                dualEnv = editing.isDualEnv
                // 兼容历史上只有 prodUrl 的记录：回显到主输入框避免保存时清空
                url = editing.url.isEmpty ? editing.prodUrl : editing.url
                prodUrl = editing.isDualEnv ? editing.prodUrl : ""
                note = editing.note
                color = editing.colorToken.rawValue
                icon = editing.icon
                customIcon = editing.customIcon
                projectIds = Set(editing.projectIds)
                pinned = editing.pinned
            } else {
                groupName = defaultGroup
                color = LinkColorToken.defaultColor(for: defaultGroup, isRepo: defaultGroup.contains("仓库")).rawValue
            }
        }
    }

    private func basicFields(_ groupOptions: [String]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 14) {
                FormField("名称") {
                    TextField("", text: $title, prompt: Text("例如：云控制台").foregroundStyle(Theme.ink3)).fieldBox()
                }
                FormField("分组") {
                    SelectField(options: groupOptions.map { ($0, $0) }, selection: $groupName, placeholder: "选择分组")
                }
                .frame(width: 160)
            }

            FormField("网址类型") {
                Segmented(options: [(false, "单个网址"), (true, "测试和生产")], selection: $dualEnv)
            }

            if dualEnv {
                FormField("测试环境网址") {
                    TextField("", text: $url, prompt: Text("https://test.example.com").foregroundStyle(Theme.ink3)).fieldBox(mono: true)
                }
                FormField("生产环境网址") {
                    TextField("", text: $prodUrl, prompt: Text("https://prod.example.com").foregroundStyle(Theme.ink3)).fieldBox(mono: true)
                }
            } else {
                FormField("网址") {
                    TextField("", text: $url, prompt: Text("https://example.com").foregroundStyle(Theme.ink3)).fieldBox(mono: true)
                }
            }

            if editing == nil { placementRow }

            HStack(spacing: 10) {
                previewIcon
                Button("更换图标") { tab = 1 }.buttonStyle(.link)
                Spacer()
                Toggle("置顶到菜单栏", isOn: $pinned).toggleStyle(.switch).controlSize(.small)
            }
        }
    }

    private var extraFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField("备注（选填）") {
                TextField("", text: $note, prompt: Text("例如：前端主站、报工入口").foregroundStyle(Theme.ink3)).fieldBox()
            }

            if !model.projects.isEmpty {
                FormField("关联项目（选填）", hint: "关联后可在对应项目的「需求详情」和「仓库」页直接打开") {
                    FlowProjectPicker(projects: model.projects, selected: $projectIds)
                }
            }

        }
    }

    private var appearanceFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField("配色") {
                HStack(spacing: 10) {
                    ForEach(LinkColorToken.allCases, id: \.self) { token in
                        let selected = color == token.rawValue
                        Button { color = token.rawValue } label: {
                            Circle()
                                .fill(token.palette.tint)
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(.white, lineWidth: selected ? 2.5 : 0).padding(2))
                                .overlay(Circle().strokeBorder(selected ? token.palette.tint : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help(token.label)
                    }
                }
            }

            FormField("图标", hint: "自动模式优先使用网站图标，失败时仅向 Bitwarden 发送域名。仓库和报工系统默认使用业务图标。") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        previewIcon
                        Button { pickCustomIcon() } label: {
                            if importingIcon {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(customIcon.isEmpty ? "上传图标…" : "更换图标…", systemImage: "photo.badge.plus")
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(importingIcon)
                        if !customIcon.isEmpty {
                            Button("移除") { customIcon = "" }
                                .buttonStyle(QuietButtonStyle(color: Theme.urgent))
                        }
                        Spacer()
                        Text("PNG / SVG / ICNS")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 8) {
                        Button {
                            icon = ""
                            customIcon = ""
                        } label: {
                            Text("自动")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(icon.isEmpty && customIcon.isEmpty ? .white : Theme.ink2)
                                .padding(.horizontal, 6)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(icon.isEmpty && customIcon.isEmpty ? Theme.accent : Theme.sunk))
                        }
                        .buttonStyle(.plain)
                        ForEach(LinkIconCatalog.choices, id: \.self) { symbol in
                            let selected = icon == symbol && customIcon.isEmpty
                            Button {
                                icon = symbol
                                customIcon = ""
                            } label: {
                                Image(systemName: symbol)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(selected ? .white : Theme.ink2)
                                    .frame(width: 30, height: 30)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.accent : Theme.sunk))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

        }
    }

    private var previewIcon: some View {
        let link = QuickLink(row: ["title": .text(title), "group_name": .text(groupName),
                                   "url": .text(url), "prod_url": .text(dualEnv ? prodUrl : ""),
                                   "icon": .text(icon), "custom_icon": .text(customIcon), "color": .text(color)])
        return LinkBadge(link: link, size: 34, allowFetch: false)
    }

    private func pickCustomIcon() {
        guard let store = model.store else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.png, .icns, .jpeg, .svg]
        if let webp = UTType(filenameExtension: "webp") { types.append(webp) }
        panel.allowedContentTypes = types
        panel.message = "选择自定义图标（PNG / SVG / ICNS / JPG / WEBP，不超过 2 MB）"
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }
        importingIcon = true
        error = nil
        let dir = store.linkIconsDirectory
        Task {
            do {
                let filename = try await CustomIconStore.shared.importIcon(from: fileURL, directory: dir)
                customIcon = filename
            } catch {
                self.error = error.localizedDescription
            }
            importingIcon = false
        }
    }

    private var placementRow: some View {
        let candidates = model.links.filter { $0.groupName == groupName && $0.isDualEnv == dualEnv }
        let anchor = candidates.first { $0.id == placement?.anchor }
        return FormField("放置位置") {
            HStack(spacing: 10) {
                Menu {
                    Button("同类入口末尾") { placement = nil }
                    ForEach(candidates) { link in
                        Menu(link.title) {
                            Button("放在前面") { placement = LinkPlacement(group: groupName, anchor: link.id, after: false) }
                            Button("放在后面") { placement = LinkPlacement(group: groupName, anchor: link.id, after: true) }
                        }
                    }
                } label: {
                    Text(anchor.map { "「\($0.title)」" + (placement?.after == true ? "后面" : "前面") } ?? "同类入口末尾")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 12).frame(height: 38)
                .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.rule))
                Button(arranging ? "安排中…" : "AI 安排") { arrange() }
                    .buttonStyle(SecondaryButtonStyle(large: true)).fixedSize()
                    .help("根据名称、域名和现有入口推荐分组与位置")
            }
        }
    }

    private func arrange() {
        guard let store = model.store, !arranging else { return }
        let config = AI.load(store)
        guard config.isReady else { error = "请先在设置中配置 AI"; return }
        let addresses = dualEnv ? [url, prodUrl] : [url]
        let hosts = addresses.compactMap { QuickLink.normalizedURL($0).flatMap { URL(string: $0)?.host } }
        guard hosts.count == addresses.count else { error = "请先填好有效网址"; return }
        let links = model.links, groups = model.linkGroups, name = title
        arranging = true
        error = nil
        arrangementTask = Task {
            defer { arranging = false }
            do {
                let suggestion = try await Task.detached {
                    try NavigationTools.suggest(config: config, title: name, hosts: hosts, links: links, groups: groups)
                }.value
                guard !Task.isCancelled else { return }
                let proposed = try suggestion.placement(links: model.links, groups: model.linkGroups, dual: dualEnv)
                groupName = proposed.group
                placement = proposed
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    title = String(suggestion.title.prefix(80))
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let store = model.store else { return }
        if dualEnv {
            if url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                prodUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                error = "双环境模式需要同时填写测试和生产环境网址"
                return
            }
        }
        let draft = QuickLinkDraft(
            id: editing?.id,
            title: title,
            groupName: groupName,
            url: url,
            prodUrl: dualEnv ? prodUrl : "",
            note: note,
            icon: icon,
            customIcon: customIcon,
            color: color,
            projectIds: Array(projectIds).sorted(),
            pinned: pinned
        )
        do {
            try store.saveLink(draft, placement: placement)
            model.reloadLinks()
            model.show(editing == nil ? "已添加「\(title.trimmingCharacters(in: .whitespacesAndNewlines))」" : "已保存修改")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct FlowProjectPicker: View {
    let projects: [Project]
    @Binding var selected: Set<Int>

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(projects) { project in
                let isSelected = selected.contains(project.id)
                Button {
                    if isSelected { selected.remove(project.id) }
                    else { selected.insert(project.id) }
                } label: {
                    HStack(spacing: 5) {
                        if isSelected {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        }
                        Text(project.name)
                    }
                }
                .buttonStyle(ChipButtonStyle(selected: isSelected))
            }
        }
    }
}

import SwiftUI
import AppKit

struct LinksView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("links.viewStyle") private var viewStyleRaw = ViewStyle.hybrid.rawValue
    private var layout = NavigationLayout()
    @State private var showingLayout = false
    @State private var gridWidth: CGFloat = 0
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var pendingDelete: [QuickLink] = []
    @AppStorage(FaviconCache.autoFetchKey) private var autoFetchFavicon = true
    @FocusState private var searchFocused: Bool

    @State private var query = ""
    @State private var selectedFilter = Filter.all
    @State private var editingLink: QuickLink?
    @State private var creatingLinkGroup: String?
    @State private var showingImport = false
    @State private var initialImportSource: ImportLinksSheet.Source = .file
    @State private var managingGroups = false
    @State private var hoveredGroup: String?

    @State private var drag = LinkDragState()

    enum ViewStyle: String, CaseIterable {
        case hybrid = "hybrid"
        case cards = "cards"
    }

    private enum Filter: Hashable {
        case all
        case pinned
        case group(String)
    }

    private var viewStyle: ViewStyle {
        ViewStyle(rawValue: viewStyleRaw) ?? .hybrid
    }

    private var canReorder: Bool {
        !selecting && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedFilter != .pinned
    }

    var body: some View {
        let allLinks = model.links
        let pinnedCount = allLinks.filter(\.pinned).count
        let groups = model.linkGroups
        let filtered = allLinks.filter { link in
            guard link.matches(query) else { return false }
            switch selectedFilter {
            case .all: return true
            case .pinned: return link.pinned
            case .group(let name): return link.groupName == name
            }
        }
        let grouped = Dictionary(grouping: filtered, by: \.groupName).mapValues { items in
            viewStyle == .hybrid ? items.filter(\.isDualEnv) + items.filter { !$0.isDualEnv } : items
        }
        let visibleGroups = groups.filter { !(grouped[$0] ?? []).isEmpty }
        let extraGroups = grouped.keys.filter { !groups.contains($0) }.sorted()
        let orderedGroups = visibleGroups + extraGroups
        let displayedLinks = orderedGroups.flatMap { grouped[$0] ?? [] }

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader("导航") {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
                            TextField("搜索网址…", text: $query)
                                .textFieldStyle(.plain)
                                .focused($searchFocused)
                                .onSubmit { handleSearchSubmit(displayedLinks) }
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .frame(minWidth: 160, idealWidth: 220, maxWidth: 260)
                        .frame(height: 34)
                        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.rule))

                        // ⌘F 聚焦搜索框
                        Button("") { searchFocused = true }
                            .keyboardShortcut("f", modifiers: [.command])
                            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)

                        Button {
                            if case .group(let name) = selectedFilter {
                                creatingLinkGroup = name
                            } else {
                                creatingLinkGroup = groups.first ?? "业务系统"
                            }
                        } label: {
                            Label("新建", systemImage: "plus")
                        }
                        .buttonStyle(PrimaryButtonStyle(large: true))
                        .fixedSize()

                        moreMenu
                    }
                }

                if !allLinks.isEmpty {
                    HStack {
                        filterBar(allLinks: allLinks, groups: groups, pinnedCount: pinnedCount)
                        layoutButton
                        Button(selecting ? "完成" : "批量管理") {
                            selected.removeAll()
                            selecting.toggle()
                        }.buttonStyle(SecondaryButtonStyle()).fixedSize()
                    }
                    if selecting { selectionBar(displayedLinks) }
                }

                if allLinks.isEmpty {
                    emptyGuide
                } else if orderedGroups.isEmpty {
                    EmptyNote(symbol: "magnifyingglass", title: "没有匹配的网址", detail: "试试搜「云控制台 生产」或换个关键词")
                        .padding(.top, 36)
                } else {
                    LazyVStack(alignment: .leading, spacing: layout.spacing) {
                        ForEach(orderedGroups, id: \.self) { groupName in
                            groupSection(groupName, items: grouped[groupName] ?? [])
                        }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .background(LinkScrollProbe(drag: drag))
            .padding(.horizontal, 36)
            .padding(.top, 34)
            .padding(.bottom, 44)
            .frame(maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .modifier(LinkReordering(drag: drag, enabled: canReorder, hybrid: viewStyle == .hybrid))
        .onChange(of: displayedLinks.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .alert(pendingDelete.count == 1 ? "删除「\(pendingDelete.first?.title ?? "")」？" : "删除这 \(pendingDelete.count) 个网址？",
               isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }),
               presenting: pendingDelete) { entries in
            Button("删除", role: .destructive) { perform(entries, group: nil) }
            Button("取消", role: .cancel) {}
        } message: { entries in
            Text(entries.prefix(5).map(\.title).joined(separator: "、") + (entries.count > 5 ? " 等" : "") + " 将从导航移除，无法撤销。")
        }
        .onChange(of: autoFetchFavicon) { _, enabled in
            if !enabled { FaviconCache.shared.cancelPending() }
        }
        .onChange(of: groups) { _, latest in
            if case .group(let name) = selectedFilter, !latest.contains(name) {
                selectedFilter = .all
            }
        }
        .onChange(of: pinnedCount) { _, count in
            if selectedFilter == .pinned && count == 0 {
                selectedFilter = .all
            }
        }
        .sheet(item: $editingLink) { link in
            LinkEditorSheet(editing: link, defaultGroup: link.groupName)
        }
        .sheet(isPresented: Binding(get: { creatingLinkGroup != nil }, set: { if !$0 { creatingLinkGroup = nil } })) {
            LinkEditorSheet(editing: nil, defaultGroup: creatingLinkGroup ?? (groups.first ?? "常用工具"))
        }
        .sheet(isPresented: $showingImport) {
            ImportLinksSheet(initialSource: initialImportSource)
        }
        .sheet(isPresented: $managingGroups) {
            ManageLinkGroupsSheet()
        }
    }

    private var layoutButton: some View {
        Button { showingLayout.toggle() } label: {
            Label("布局", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(SecondaryButtonStyle()).fixedSize()
        .popover(isPresented: $showingLayout, arrowEdge: .bottom) {
            NavigationLayoutPanel(style: $viewStyleRaw, width: gridWidth)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                initialImportSource = .file
                showingImport = true
            } label: {
                Label("导入网址…", systemImage: "square.and.arrow.down")
            }
            Button {
                managingGroups = true
            } label: {
                Label("管理分组…", systemImage: "folder.badge.gearshape")
            }
            Divider()
            Toggle("自动抓取网站图标", isOn: $autoFetchFavicon)
                .help("优先使用网站图标，失败时仅将域名发送给 Bitwarden 图标服务")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.ink2)
                .frame(width: 34, height: 34)
                .background(Theme.sheet, in: Circle())
                .overlay(Circle().strokeBorder(Theme.rule))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 34, height: 34)
        .help("导入网址、管理分组、自动抓取网站图标")
    }

    private func handleSearchSubmit(_ displayedLinks: [QuickLink]) {
        guard !selecting, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let first = displayedLinks.first else { return }
        if displayedLinks.count > 1 {
            model.show("匹配到多个入口，请继续输入或点选要打开的网址")
            return
        }
        if let targetURL = first.preferredURL(forSearch: query) {
            model.openURL(targetURL)
        } else {
            model.show("「\(first.title)」有测试和生产两个环境，请直接点选对应按钮")
        }
    }

    private func filterBar(allLinks: [QuickLink], groups: [String], pinnedCount: Int) -> some View {
        let counts = Dictionary(grouping: allLinks, by: \.groupName).mapValues(\.count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip("全部", count: allLinks.count, filter: .all)
                if pinnedCount > 0 {
                    filterChip("常用", count: pinnedCount, symbol: "pin.fill", filter: .pinned)
                }
                ForEach(groups, id: \.self) { name in
                    if let count = counts[name], count > 0 {
                        filterChip(name, count: count, filter: .group(name))
                    }
                }
            }
        }
    }

    private func filterChip(_ title: String, count: Int, symbol: String? = nil, filter: Filter) -> some View {
        Button { selectedFilter = filter } label: {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5))
                }
                Text(title)
                Text("\(count)").monospacedDigit()
            }
        }
        .buttonStyle(ChipButtonStyle(selected: selectedFilter == filter))
    }

    private var emptyGuide: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                IconTile(symbol: "safari", tint: Theme.accent, soft: Color(hex: 0xE6EBF3), size: 52)
                Text("还没有添加工作网址")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("支持导入 Infinity 备份或浏览器书签，也可以直接从本地项目提取仓库地址。\n同分组下成对的「测试 / 生产」网址会自动合并成一张双环境卡片。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                guideCard(
                    symbol: "square.and.arrow.down",
                    title: "导入备份或书签",
                    detail: "支持 .infinity / .json 备份、浏览器书签 HTML 或粘贴文本",
                    tint: LinkEnvStyle.testTint,
                    soft: LinkEnvStyle.testSoft
                ) {
                    initialImportSource = .file
                    showingImport = true
                }
                guideCard(
                    symbol: "chevron.left.forwardslash.chevron.right",
                    title: "提取本地项目仓库",
                    detail: "自动读取已添加项目的 git origin 地址并关联项目",
                    tint: Theme.accent,
                    soft: Color(hex: 0xE6EBF3)
                ) {
                    initialImportSource = .projects
                    showingImport = true
                }
                guideCard(
                    symbol: "plus.circle",
                    title: "手动添加网址",
                    detail: "创建单地址入口，或填写测试 + 生产双环境卡片",
                    tint: Theme.moss,
                    soft: Theme.mossSoft
                ) {
                    creatingLinkGroup = model.linkGroups.first ?? "业务系统"
                }
            }
        }
        .padding(28)
        .card(padding: 28, radius: 18)
    }

    private func guideCard(symbol: String, title: String, detail: String, tint: Color, soft: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                IconTile(symbol: symbol, tint: tint, soft: soft, size: 36)
                Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ruleSoft))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func groupSection(_ name: String, items: [QuickLink]) -> some View {
        let isHoveredHeader = hoveredGroup == name
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                CountPill(count: items.count)
                if drag.destination?.group == name && drag.destination?.anchor == nil {
                    Text("松开放到组末尾")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                }
                Rectangle()
                    .fill(Theme.rule)
                    .frame(height: 1)
                if isHoveredHeader {
                    Button {
                        creatingLinkGroup = name
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                            Text("添加")
                        }
                    }
                    .buttonStyle(QuietButtonStyle(color: Theme.ink2))
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 2)
            .frame(height: 28)
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.12)) {
                    if inside { hoveredGroup = name } else if hoveredGroup == name { hoveredGroup = nil }
                }
            }

            if viewStyle == .hybrid {
                hybridGroupGrid(name, items: items)
            } else {
                cardGroupGrid(items: items)
            }
        }
        .contentShape(Rectangle())
        .linkDragFrame(.group(name))
        .overlay {
            if let target = drag.destination, target.group == name && target.anchor == nil {
                RoundedRectangle(cornerRadius: 12).stroke(Theme.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .padding(-5).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func hybridGroupGrid(_ groupName: String, items: [QuickLink]) -> some View {
        let dualItems = items.filter(\.isDualEnv)
        let singleItems = items.filter { !$0.isDualEnv }

        if !dualItems.isEmpty {
            let count = layout.count(layout.cards, width: gridWidth, minimum: 112)
            let dualColumns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: count)
            LazyVGrid(columns: dualColumns, spacing: 10) {
                ForEach(dualItems) { link in
                    DualEnvWorkbenchCard(
                        narrow: (gridWidth + 10) / CGFloat(count) < 214,
                        link: link,
                        open: { if !drag.suppressOpen { model.openURL($0) } },
                        togglePin: { togglePin(link) },
                        edit: { editingLink = link },
                        copy: copyURL,
                        move: { perform([link], group: $0) },
                        delete: { pendingDelete = [link] }
                    )
                    .modifier(LinkSelection(link: link, enabled: selecting, selected: $selected))
                    .linkDragTile(link, drag: drag)
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.85), value: dualItems.map(\.id))
        }

        if !singleItems.isEmpty {
            let count = layout.count(layout.icons, width: gridWidth, minimum: max(64, layout.size + 14))
            let iconColumns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10, alignment: .top), count: count)
            LazyVGrid(columns: iconColumns, alignment: .leading, spacing: 8) {
                ForEach(singleItems) { link in
                    LaunchpadIconTile(
                        link: link,
                        open: { if !drag.suppressOpen { model.openURL($0) } },
                        togglePin: { togglePin(link) },
                        edit: { editingLink = link },
                        copy: copyURL,
                        move: { perform([link], group: $0) },
                        delete: { pendingDelete = [link] }
                    )
                    .modifier(LinkSelection(link: link, enabled: selecting, selected: $selected))
                    .linkDragTile(link, drag: drag)
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.85), value: singleItems.map(\.id))
        }
    }

    private func cardGroupGrid(items: [QuickLink]) -> some View {
        let count = layout.count(layout.cards, width: gridWidth, minimum: 168)
        let cols = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: count)
        return LazyVGrid(columns: cols, spacing: 10) {
            ForEach(items) { link in
                LinkCard(
                    link: link,
                    compact: (gridWidth + 10) / CGFloat(count) < 234,
                    open: { if !drag.suppressOpen { model.openURL($0) } },
                    togglePin: { togglePin(link) },
                    edit: { editingLink = link },
                    copy: copyURL,
                    move: { perform([link], group: $0) },
                    delete: { pendingDelete = [link] }
                )
                .modifier(LinkSelection(link: link, enabled: selecting, selected: $selected))
                .linkDragTile(link, drag: drag)
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.85), value: items.map(\.id))
    }

    private func copyURL(_ url: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        model.show("已复制链接")
    }

    private func togglePin(_ link: QuickLink) {
        guard let store = model.store else { return }
        do {
            try store.setLinkPinned(link.id, pinned: !link.pinned)
            model.reloadLinks()
            model.show(link.pinned ? "已从菜单栏浮窗取消置顶" : "已置顶到菜单栏浮窗")
        } catch {
            model.show(error.localizedDescription, error: true)
        }
    }

    private func selectionBar(_ displayed: [QuickLink]) -> some View {
        let entries = displayed.filter { selected.contains($0.id) }
        let all = entries.count == displayed.count
        return HStack(spacing: 14) {
            Button(all ? "取消全选" : "全选当前结果") {
                selected = all ? [] : Set(displayed.map(\.id))
            }.disabled(displayed.isEmpty)
            Text("已选 \(entries.count) 项").foregroundStyle(.secondary)
            Spacer()
            Menu("移动到分组") {
                ForEach(model.linkGroups, id: \.self) { name in
                    Button(name) { perform(entries, group: name) }
                        .disabled(entries.allSatisfy { $0.groupName == name })
                }
            }.fixedSize().disabled(entries.isEmpty)
            Button("批量删除…", role: .destructive) { pendingDelete = entries }
                .disabled(entries.isEmpty)
        }.padding(10).background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10))
    }

    private func perform(_ entries: [QuickLink], group: String?) {
        guard let store = model.store, !entries.isEmpty else { return }
        do {
            if let group { try store.moveLinks(entries, to: group) }
            else { try store.deleteLinks(entries) }
            selected.removeAll()
            selecting = false
            model.reloadLinks()
            if case .group(let name) = selectedFilter, !model.links.contains(where: { $0.groupName == name }) {
                selectedFilter = .all
            }
            model.show(group.map { "已移至「\($0)」" } ?? "已删除 \(entries.count) 个网址")
        } catch {
            model.reloadLinks()
            model.show(error.localizedDescription, error: true)
        }
    }
}

private struct LinkSelection: ViewModifier {
    let link: QuickLink
    let enabled: Bool
    @Binding var selected: Set<String>

    func body(content: Content) -> some View {
        let checked = selected.contains(link.id)
        content.allowsHitTesting(!enabled)
            .overlay {
                if enabled {
                    Button {
                        if checked { selected.remove(link.id) } else { selected.insert(link.id) }
                    } label: {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Theme.accent.opacity(checked ? 0.08 : 0.001))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(checked ? Theme.accent : Theme.rule))
                            .overlay(alignment: .topLeading) {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 17)).foregroundStyle(checked ? Theme.accent : Theme.ink3)
                                    .background(Theme.sheet, in: Circle()).padding(3)
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(link.title)
                    .accessibilityValue(checked ? "已选" : "未选")
                }
            }
    }
}

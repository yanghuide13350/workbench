import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ImportLinksSheet: View {
    enum Source: String, CaseIterable {
        case file = "导入文件"
        case projects = "本地项目"
        case text = "粘贴文本"
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialSource: Source

    @State private var source: Source = .file
    @State private var rawCandidates: [ImportCandidate] = []
    @State private var previewCandidates: [ImportCandidate] = []
    @State private var mergePairs = true
    @State private var pastedText = ""
    @State private var sourceLabel = ""
    @State private var loadingProjects = false
    @State private var projectLoadTask: Task<Void, Never>?
    @State private var error: String?

    /// 记住用户手动改过的勾选状态和分组（按规范化 URL 组合做键），切换「自动合并」时不丢失修改。
    @State private var userSelectionOverrides: [String: Bool] = [:]
    @State private var userGroupOverrides: [String: String] = [:]

    var body: some View {
        let selectedCount = previewCandidates.filter(\.selected).count
        DialogFrame(symbol: "square.and.arrow.down",
                    title: "导入工作网址",
                    subtitle: "导入前可以预览、勾选、调整分组，同分组内成对的「测试 / 生产」自动合并",
                    width: 680) {
            VStack(alignment: .leading, spacing: 14) {
                Segmented(options: Source.allCases.map { ($0, $0.rawValue) }, selection: $source)

                sourceInput

                if loadingProjects {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在读取本地项目的 Git 远端地址…")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 180)
                    .background(Theme.sunk.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else if !rawCandidates.isEmpty {
                    HStack(spacing: 12) {
                        Toggle("自动合并同分组内「测试 / 生产」为双环境卡片", isOn: $mergePairs)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 13))
                        Spacer()
                        Button("全选") { setAllSelected(true) }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                        Button("全不选") { setAllSelected(false) }.buttonStyle(QuietButtonStyle(color: Theme.ink2))
                    }

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach($previewCandidates) { $item in
                                importRow($item)
                                Divider().overlay(Theme.ruleSoft)
                            }
                        }
                        .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ruleSoft))
                    }
                    .frame(minHeight: 200, maxHeight: 300)
                } else {
                    EmptyNote(symbol: "tray.and.arrow.down",
                              title: source == .file ? "选择备份或书签文件" : (source == .projects ? "没有提取到远端仓库地址" : "粘贴后点「解析预览」"),
                              detail: source == .file ? "支持 Infinity 导出的 .infinity / .json 文件，以及 Chrome/Safari 导出的书签 .html" : nil)
                        .frame(height: 180)
                        .background(Theme.sunk.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(20)
            .background(Theme.paper)
        } footer: {
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.urgent).lineLimit(1)
            } else {
                Text(previewCandidates.isEmpty ? "共 0 条" : "已选 \(selectedCount) / \(previewCandidates.count) 条")
                    .font(.caption).foregroundStyle(Theme.ink2)
            }
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
            Button("导入 \(selectedCount) 条") { commitImport() }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .disabled(selectedCount == 0 || loadingProjects)
        }
        .onAppear {
            source = initialSource
            if source == .projects { loadFromProjects() }
        }
        .onChange(of: source) { _, next in
            projectLoadTask?.cancel()
            projectLoadTask = nil
            loadingProjects = false
            error = nil
            userSelectionOverrides = [:]
            userGroupOverrides = [:]
            if next == .projects {
                loadFromProjects()
            } else {
                rawCandidates = []
                previewCandidates = []
                if next == .file { sourceLabel = "" }
            }
        }
        .onDisappear {
            projectLoadTask?.cancel()
            projectLoadTask = nil
        }
        .onChange(of: mergePairs) { _, _ in
            captureOverrides()
            rebuildPreview()
        }
    }

    @ViewBuilder private var sourceInput: some View {
        switch source {
        case .file:
            HStack(spacing: 12) {
                Button { pickFile() } label: {
                    Label("选择文件…", systemImage: "doc.badge.plus")
                }
                .buttonStyle(SecondaryButtonStyle(large: true))
                Text(sourceLabel.isEmpty ? "支持 .infinity、.json、.html 书签文件" : sourceLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(sourceLabel.isEmpty ? Theme.ink3 : Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(12)
            .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ruleSoft))
        case .projects:
            HStack {
                Text("已从纵览台现有 \(model.projects.count) 个项目中读取 Git origin 远程地址并自动关联项目")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                Spacer()
                Button("重新读取") { loadFromProjects() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(loadingProjects)
            }
            .padding(12)
            .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ruleSoft))
        case .text:
            VStack(alignment: .trailing, spacing: 8) {
                TextEditor(text: $pastedText)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(height: 86)
                    .padding(6)
                    .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.rule))
                HStack {
                    Text("每行一条，支持「名称 网址」、「[名称](网址)」或纯网址")
                        .font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button("解析预览") { parsePastedText() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func importRow(_ item: Binding<ImportCandidate>) -> some View {
        let value = item.wrappedValue
        let groupChoices = Array(Set(model.linkGroups + [value.groupName])).sorted()
        let selectedBinding = Binding<Bool>(
            get: { item.wrappedValue.selected },
            set: { newValue in
                item.wrappedValue.confirmedTarget = newValue ? value.conflictTarget : nil
                item.wrappedValue.selected = newValue
                for url in [value.url, value.prodUrl] where !url.isEmpty {
                    userSelectionOverrides[url] = newValue
                }
            }
        )
        return HStack(spacing: 10) {
            Toggle("", isOn: selectedBinding)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(value.isDuplicate)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(value.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if value.isSupplement {
                        Text("补充环境")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(LinkEnvStyle.testTint)
                            .padding(.horizontal, 6).frame(height: 17)
                            .background(LinkEnvStyle.testSoft, in: Capsule())
                    } else if value.isDualEnv {
                        Text("测试 + 生产")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(LinkEnvStyle.testTint)
                            .padding(.horizontal, 6).frame(height: 17)
                            .background(LinkEnvStyle.testSoft, in: Capsule())
                    }
                    if value.isDuplicate {
                        Text("已存在")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.amber)
                            .padding(.horizontal, 6).frame(height: 17)
                            .background(Theme.amberSoft, in: Capsule())
                    }
                }
                if let target = value.conflictTarget {
                    Text("名称或分组不一致，勾选后将补充到「\(target.groupName) / \(target.title)」")
                        .font(.caption).foregroundStyle(Theme.urgent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(value.isDualEnv ? "\(value.url)  ·  \(value.prodUrl)" : value.primaryUrl)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(groupChoices, id: \.self) { g in
                    Button(g) {
                        item.wrappedValue.groupName = g
                        for url in [value.url, value.prodUrl] where !url.isEmpty {
                            userGroupOverrides[url] = g
                        }
                    }
                }
            } label: {
                Text(value.groupName)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .disabled(value.isDuplicate || value.isSupplement)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.json, .html]
        if let inf = UTType(filenameExtension: "infinity") { types.append(inf) }
        panel.allowedContentTypes = types
        panel.message = "选择 Infinity 备份（.infinity / .json）或浏览器书签（.html）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let ext = url.pathExtension.lowercased()
            let parsed: [ImportCandidate]
            if ext == "html" || ext == "htm" {
                let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                parsed = LinkImporter.parseBookmarksHTML(html)
            } else {
                let jsonItems = LinkImporter.parseInfinity(data)
                if !jsonItems.isEmpty {
                    parsed = jsonItems
                } else {
                    let html = String(data: data, encoding: .utf8) ?? ""
                    parsed = LinkImporter.parseBookmarksHTML(html)
                }
            }
            sourceLabel = url.lastPathComponent
            userSelectionOverrides = [:]
            userGroupOverrides = [:]
            rawCandidates = parsed
            error = parsed.isEmpty ? "没能从文件里识别出 http/https 网址" : nil
            rebuildPreview()
        } catch {
            self.error = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private func loadFromProjects() {
        projectLoadTask?.cancel()
        let projects = model.projects
        loadingProjects = true
        error = nil
        projectLoadTask = Task {
            let parsed = await Task.detached(priority: .userInitiated) {
                LinkImporter.fromProjects(projects)
            }.value
            guard !Task.isCancelled, source == .projects else { return }
            userSelectionOverrides = [:]
            userGroupOverrides = [:]
            rawCandidates = parsed
            error = parsed.isEmpty ? "当前项目里没有读取到有效的 git origin 地址" : nil
            rebuildPreview()
            loadingProjects = false
        }
    }

    private func parsePastedText() {
        let parsed = LinkImporter.parseText(pastedText)
        userSelectionOverrides = [:]
        userGroupOverrides = [:]
        rawCandidates = parsed
        error = parsed.isEmpty ? "没有识别出有效网址，请检查格式" : nil
        rebuildPreview()
    }

    private func captureOverrides() {
        for item in previewCandidates {
            for url in [item.url, item.prodUrl] where !url.isEmpty {
                userSelectionOverrides[url] = item.selected
                userGroupOverrides[url] = item.groupName
            }
        }
    }

    private func rebuildPreview() {
        var blockedURLs = Set<String>()
        if mergePairs {
            // 若用户手动把某对条目的勾选状态或分组改成了不一致，则禁止自动合并以保留用户决策
            let testPairs = LinkImporter.mergeEnvironmentPairs(rawCandidates)
            for merged in testPairs where merged.isDualEnv {
                let s1 = userSelectionOverrides[merged.url]
                let s2 = userSelectionOverrides[merged.prodUrl]
                let g1 = userGroupOverrides[merged.url]
                let g2 = userGroupOverrides[merged.prodUrl]
                if (s1 != nil || s2 != nil) && s1 != s2 {
                    blockedURLs.insert(merged.url)
                    blockedURLs.insert(merged.prodUrl)
                } else if (g1 != nil || g2 != nil) && g1 != g2 {
                    blockedURLs.insert(merged.url)
                    blockedURLs.insert(merged.prodUrl)
                }
            }
        }

        let merged = mergePairs ? LinkImporter.mergeEnvironmentPairs(rawCandidates, blockedURLs: blockedURLs) : rawCandidates
        var marked = LinkImporter.markDuplicates(merged, existing: model.links)
        for index in marked.indices {
            let urls = [marked[index].url, marked[index].prodUrl].filter { !$0.isEmpty }
            if !marked[index].isDuplicate && marked[index].conflictTarget == nil {
                let selOverrides = urls.compactMap { userSelectionOverrides[$0] }
                if let first = selOverrides.first, selOverrides.allSatisfy({ $0 == first }) {
                    marked[index].selected = first
                }
            }
            let grpOverrides = urls.compactMap { userGroupOverrides[$0] }
            if let first = grpOverrides.first, grpOverrides.allSatisfy({ $0 == first }) {
                marked[index].groupName = first
            }
        }
        previewCandidates = marked
    }

    private func setAllSelected(_ flag: Bool) {
        for index in previewCandidates.indices {
            if flag && previewCandidates[index].conflictTarget != nil { continue }
            previewCandidates[index].confirmedTarget = nil
            let newVal = flag && !previewCandidates[index].isDuplicate
            previewCandidates[index].selected = newVal
            for url in [previewCandidates[index].url, previewCandidates[index].prodUrl] where !url.isEmpty {
                userSelectionOverrides[url] = newVal
            }
        }
    }

    private func commitImport() {
        guard let store = model.store else { return }
        do {
            let count = try store.importLinks(previewCandidates)
            model.reloadLinks()
            model.show("已导入 \(count) 个网址")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

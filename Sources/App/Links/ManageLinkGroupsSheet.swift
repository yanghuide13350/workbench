import SwiftUI

struct ManageLinkGroupsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [String] = []
    @State private var newGroupName = ""
    @State private var renaming: String?
    @State private var renameDraft = ""
    @State private var error: String?

    var body: some View {
        let counts = Dictionary(grouping: model.links, by: \.groupName).mapValues(\.count)
        DialogFrame(symbol: "folder.badge.gearshape", title: "管理分组", subtitle: "调整分组顺序、新增或重命名分组", width: 480) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TextField("", text: $newGroupName, prompt: Text("新分组名称").foregroundStyle(Theme.ink3)).fieldBox()
                    Button("添加") { addGroup() }
                        .buttonStyle(PrimaryButtonStyle(large: true))
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                VStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element) { index, name in
                        if index > 0 { Divider().overlay(Theme.ruleSoft) }
                        HStack(spacing: 10) {
                            VStack(spacing: 1) {
                                Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                                    .buttonStyle(.plain).disabled(index == 0)
                                Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                                    .buttonStyle(.plain).disabled(index == groups.count - 1)
                            }
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Theme.ink3)

                            if renaming == name {
                                TextField("", text: $renameDraft)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13.5))
                                    .padding(.horizontal, 8).frame(height: 28)
                                    .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 6))
                                    .onSubmit { commitRename(from: name) }
                                Button("保存") { commitRename(from: name) }.buttonStyle(QuietButtonStyle(color: Theme.accent))
                                Button("取消") { renaming = nil }.buttonStyle(QuietButtonStyle(color: Theme.ink3))
                            } else {
                                Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                                CountPill(count: counts[name] ?? 0)
                                Spacer()
                                Button {
                                    renaming = name
                                    renameDraft = name
                                } label: { Image(systemName: "pencil") }
                                .buttonStyle(QuietButtonStyle(color: Theme.ink2))
                                .help("重命名")
                                if groups.count > 1 {
                                    Button { remove(name) } label: { Image(systemName: "trash") }
                                        .buttonStyle(QuietButtonStyle(color: Theme.urgent))
                                        .help("删除分组（组内网址会移至第一个分组）")
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                }
                .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ruleSoft))
            }
            .padding(20)
            .background(Theme.paper)
        } footer: {
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.urgent).lineLimit(1)
            }
            Spacer()
            Button("完成") { dismiss() }.buttonStyle(PrimaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
        }
        .onAppear { groups = model.linkGroups }
    }

    private func addGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let store = model.store else { return }
        guard !groups.contains(name) else { error = "已有同名分组「\(name)」"; return }
        do {
            groups.append(name)
            try store.saveLinkGroups(groups)
            newGroupName = ""
            error = nil
            model.reloadLinks()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func commitRename(from oldName: String) {
        guard let store = model.store else { return }
        do {
            try store.renameLinkGroup(from: oldName, to: renameDraft)
            renaming = nil
            error = nil
            model.reloadLinks()
            groups = model.linkGroups
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func move(_ index: Int, by delta: Int) {
        guard groups.indices.contains(index + delta), let store = model.store else { return }
        groups.swapAt(index, index + delta)
        do {
            try store.saveLinkGroups(groups)
            model.reloadLinks()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ name: String) {
        guard let store = model.store, let fallback = groups.first(where: { $0 != name }) else { return }
        do {
            try store.deleteLinkGroup(name, moveTo: fallback)
            error = nil
            model.reloadLinks()
            groups = model.linkGroups
        } catch {
            self.error = error.localizedDescription
        }
    }
}

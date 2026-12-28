import SwiftUI
import AppKit

// MARK: 方案 C · 双环境工作台卡片

struct DualEnvWorkbenchCard: View {
    let narrow: Bool
    let link: QuickLink
    let open: (String) -> Void
    let togglePin: () -> Void
    let edit: () -> Void
    let copy: (String) -> Void
    let move: (String) -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: narrow ? 5 : 8) {
                LinkBadge(link: link, size: narrow ? 24 : 32, prominent: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.title)
                        .font(.system(size: narrow ? 12 : 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                    if !narrow && !link.note.isEmpty {
                        Text(link.note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if !hovering {
                    if link.pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Theme.amber)
                    }
                } else if narrow {
                    Menu {
                        LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 20, height: 22)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20)
                } else {
                    LinkActionButtons(link: link, hovering: hovering, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
                }
            }
            .help(link.title + (link.note.isEmpty ? "" : " · " + link.note))

            HStack(spacing: 8) {
                CleanEnvButton(label: "测试", tint: LinkEnvStyle.testTint, soft: LinkEnvStyle.testSoft, compact: true) {
                    open(link.url)
                }
                .help("测试环境：\(link.url)")

                CleanEnvButton(label: "生产", tint: LinkEnvStyle.prodTint, soft: LinkEnvStyle.prodSoft, compact: true) {
                    open(link.prodUrl)
                }
                .help("生产环境：\(link.prodUrl)")
            }
        }
        .padding(narrow ? 7 : 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.sheet)
                .shadow(color: .black.opacity(hovering ? 0.055 : 0.025), radius: hovering ? 8 : 3, y: hovering ? 3 : 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(hovering ? Theme.rule : Color.black.opacity(0.05), lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete) }
    }
}

// MARK: 方案 C · 启动台大图标（无独立白卡片，悬停柔和底色与微缩放）

struct LaunchpadIconTile: View {
    var layout = NavigationLayout()
    let link: QuickLink
    let open: (String) -> Void
    let togglePin: () -> Void
    let edit: () -> Void
    let copy: (String) -> Void
    let move: (String) -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    LinkBadge(link: link, size: layout.size, prominent: true, cornerRatio: layout.radius / 100, showsShadow: layout.shadow)
                        .opacity(layout.opacity / 100)
                        .scaleEffect(hovering ? 1.05 : 1.0)
                    if link.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 17, height: 17)
                            .background(Theme.amber, in: Circle())
                            .overlay(Circle().strokeBorder(Theme.paper, lineWidth: 1.5))
                            .offset(x: 5, y: -5)
                    }
                }
                .padding(.top, 4)
                if layout.names {
                    Text(link.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 16, alignment: .top)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture { open(link.primaryUrl) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(link.primaryUrl) }
            .accessibilityLabel(link.title)
            .help(link.title + " · " + link.primaryUrl)

            if hovering {
                Menu {
                    LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 22, height: 22)
                        .background(Theme.sheet.opacity(0.95), in: Circle())
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22, height: 22)
                .padding(4)
                .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(hovering ? Color.black.opacity(0.045) : .clear)
        )
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete) }
    }
}

// MARK: 备选 · 紧凑卡片视图

struct LinkCard: View {
    let link: QuickLink
    var compact: Bool = false
    let open: (String) -> Void
    let togglePin: () -> Void
    let edit: () -> Void
    let copy: (String) -> Void
    let move: (String) -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        Group {
            if link.isDualEnv {
                dualEnvBody
            } else {
                singleBody
            }
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, minHeight: link.isDualEnv ? (compact ? 94 : 98) : (compact ? 58 : 62), maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Theme.sheet)
                .shadow(color: .black.opacity(hovering ? 0.08 : 0.035), radius: hovering ? 10 : 3, y: hovering ? 4 : 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(hovering ? Theme.rule : Color.black.opacity(0.045), lineWidth: 1)
        )
        .offset(y: hovering ? -1 : 0)
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete) }
    }

    private var singleBody: some View {
        HStack(alignment: .center, spacing: compact ? 8 : 10) {
            HStack(alignment: .center, spacing: compact ? 8 : 10) {
                LinkBadge(link: link, size: compact ? 32 : 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.title)
                        .font(.system(size: compact ? 13 : 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if !link.note.isEmpty && !compact {
                        Text(link.note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
            }
            .contentShape(Rectangle())
            .onTapGesture { open(link.primaryUrl) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(link.primaryUrl) }
            .help(link.primaryUrl)

            if hovering || link.pinned {
                LinkActionButtons(link: link, hovering: hovering, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
            } else {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.ink3.opacity(0.6))
                    .padding(.trailing, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var dualEnvBody: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(alignment: .center, spacing: compact ? 7 : 10) {
                LinkBadge(link: link, size: compact ? 32 : 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.title)
                        .font(.system(size: compact ? 13 : 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if !link.note.isEmpty && !compact {
                        Text(link.note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                LinkActionButtons(link: link, hovering: hovering, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
            }

            Spacer(minLength: 0)

            HStack(spacing: compact ? 6 : 8) {
                CleanEnvButton(label: compact ? "测" : "测试", tint: LinkEnvStyle.testTint, soft: LinkEnvStyle.testSoft, compact: compact) {
                    open(link.url)
                }
                .help("测试环境：\(link.url)")

                CleanEnvButton(label: compact ? "产" : "生产", tint: LinkEnvStyle.prodTint, soft: LinkEnvStyle.prodSoft, compact: compact) {
                    open(link.prodUrl)
                }
                .help("生产环境：\(link.prodUrl)")
            }
        }
    }
}

// MARK: 共享操作控件与环境按钮

private struct LinkActionButtons: View {
    let link: QuickLink
    let hovering: Bool
    let open: (String) -> Void
    let togglePin: () -> Void
    let edit: () -> Void
    let copy: (String) -> Void
    let move: (String) -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 1) {
            Button(action: togglePin) {
                Image(systemName: link.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(link.pinned ? Theme.amber : Theme.ink3)
                    .frame(width: 22, height: 22)
                    .background(hovering || link.pinned ? Theme.sunk : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(link.pinned || hovering ? 1 : 0)
            .help(link.pinned ? "取消置顶" : "置顶到菜单栏浮窗")

            Menu {
                LinkContextMenu(link: link, open: open, togglePin: togglePin, edit: edit, copy: copy, move: move, delete: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22, height: 22)
            .opacity(hovering ? 1 : 0)
        }
    }
}

private struct LinkContextMenu: View {
    @Environment(AppModel.self) private var model
    let link: QuickLink
    let open: (String) -> Void
    let togglePin: () -> Void
    let edit: () -> Void
    let copy: (String) -> Void
    let move: (String) -> Void
    let delete: () -> Void

    var body: some View {
        if link.isDualEnv {
            Button("打开测试环境") { open(link.url) }
            Button("打开生产环境") { open(link.prodUrl) }
            Divider()
            Button("复制测试链接") { copy(link.url) }
            Button("复制生产链接") { copy(link.prodUrl) }
        } else {
            Button("在浏览器中打开") { open(link.primaryUrl) }
            Button("复制链接") { copy(link.primaryUrl) }
        }
        Divider()
        Button(link.pinned ? "取消置顶" : "置顶到菜单栏浮窗") { togglePin() }
        Menu("移动到分组") {
            ForEach(model.linkGroups, id: \.self) { name in
                Button { move(name) } label: {
                    if name == link.groupName { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }.disabled(name == link.groupName)
            }
        }
        Button("编辑") { edit() }
        Divider()
        Button("删除网址…", role: .destructive) { delete() }
    }
}

private struct CleanEnvButton: View {
    let label: String
    let tint: Color
    let soft: Color
    var compact: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(hovering ? .white : tint)
                .frame(maxWidth: .infinity)
                .frame(height: compact ? 25 : 29)
                .background(RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous).fill(hovering ? tint : soft))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

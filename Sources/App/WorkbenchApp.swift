import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 关掉窗口不退出：菜单栏常驻，定时扫描照常跑。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private var doubleClickMonitor: Any?

    /// 标题栏藏起来以后，窗口顶部 28 点照样能双击缩放：只旁听双击，不拦任何点击，按钮照常能点。
    func applicationDidFinishLaunching(_ notification: Notification) {
        doubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2, let window = event.window, window.styleMask.contains(.titled),
                  let content = window.contentView,
                  event.locationInWindow.y >= content.bounds.height - 28 else { return event }
            // 双击落在按钮上就不缩放
            if let hit = content.hitTest(event.locationInWindow), hit is NSControl { return event }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": window.miniaturize(nil)
            case "None": break
            default: window.zoom(nil)
            }
            return event
        }
    }
}

@main
struct WorkbenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("纵览台", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 620)
                .task {
                    await model.refresh()
                    model.startSchedule()
                    await SnapshotRunner.run(model)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 840)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { model.page = .settings }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button("新建需求") { model.showingNewRequirement = true }.keyboardShortcut("n")
            }
            CommandMenu("纵览台") {
                Button("重新扫描") { Task { await model.refresh() } }.keyboardShortcut("r")
                Button("复制今天的报工") { model.copyWorklog() }.keyboardShortcut("c", modifiers: [.command, .shift])
                Button(model.agent.showing ? "关闭助手" : "打开助手") { model.agent.toggle(model.store) }.keyboardShortcut("j")
                Divider()
                ForEach(Array(Page.allCases.filter { $0 != .settings }.enumerated()), id: \.element) { index, page in
                    Button(page.rawValue) { model.page = page }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
            }
        }

        MenuBarExtra {
            MenuBarPanel().environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

    }
}

struct MenuBarLabel: View {
    let model: AppModel
    var body: some View {
        let average = model.pace?.average.map { Today.number($0) } ?? "—"
        HStack(spacing: 3) {
            // 菜单栏只放日均，不带待办数和感叹号
            Image(systemName: "chart.line.uptrend.xyaxis")
            Text(average).monospacedDigit()
        }
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.headline).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            if !model.todayItems.isEmpty {
                Divider()
                ForEach(model.todayItems.prefix(6)) { item in
                    Button {
                        model.selectedRequirementId = item.requirementId
                        model.page = item.requirementId == nil ? .worklog : .requirements
                        openMain()
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(item.tone == .urgent ? Theme.urgent : item.tone == .action ? Theme.info : .secondary)
                                .frame(width: 7, height: 7).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(item.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !model.pinnedLinks.isEmpty {
                let pinned = model.pinnedLinks
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("常用网址 · \(pinned.count)", systemImage: "pin.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("全部") {
                            model.page = .links
                            openMain()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.accent)
                    }
                    let grid = LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        ForEach(pinned) { link in
                            menuLinkTile(link)
                        }
                    }
                    if pinned.count > 6 {
                        ScrollView(.vertical, showsIndicators: true) {
                            grid.padding(.trailing, 2)
                        }
                        .frame(maxHeight: 168)
                    } else {
                        grid
                    }
                }
            }
            Divider()
            HStack {
                Button("打开纵览台") { openMain() }
                Button("复制报工") { model.copyWorklog() }.disabled(model.todayCommits.isEmpty)
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.refreshing).help("重新扫描")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("退出纵览台")
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func menuLinkTile(_ link: QuickLink) -> some View {
        let palette = link.colorToken.palette
        return Group {
            if link.isDualEnv {
                HStack(spacing: 4) {
                    Circle().fill(palette.tint).frame(width: 6, height: 6)
                    Text(link.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button("测") { model.openURL(link.url) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LinkEnvStyle.testTint)
                        .padding(.horizontal, 5).frame(height: 18)
                        .background(LinkEnvStyle.testSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .help("测试环境：\(link.url)")
                    Button("产") { model.openURL(link.prodUrl) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LinkEnvStyle.prodTint)
                        .padding(.horizontal, 5).frame(height: 18)
                        .background(LinkEnvStyle.prodSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .help("生产环境：\(link.prodUrl)")
                }
                .padding(.horizontal, 8).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
            } else {
                Button { model.openURL(link.primaryUrl) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(palette.tint).frame(width: 6, height: 6)
                        Text(link.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(link.primaryUrl)
            }
        }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}


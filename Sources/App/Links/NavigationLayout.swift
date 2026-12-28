import SwiftUI

struct NavigationLayout: DynamicProperty {
    @AppStorage("links.dualColumns") var cards = 5
    @AppStorage("links.iconColumns") var icons = 8
    @AppStorage("links.iconSize") var size = 52.0
    @AppStorage("links.iconRadius") var radius = 28.0
    @AppStorage("links.iconOpacity") var opacity = 100.0
    @AppStorage("links.iconNames") var names = true
    @AppStorage("links.iconShadow") var shadow = true
    @AppStorage("links.groupSpacing") var spacing = 18.0

    func reset() {
        cards = 5
        icons = 8
        size = 52
        radius = 28
        opacity = 100
        names = true
        shadow = true
        spacing = 18
    }

    // 缩窄窗口时仅临时减少列数，保留用户设定。
    func count(_ requested: Int, width: CGFloat, minimum: CGFloat) -> Int {
        guard width > 0 else { return max(1, requested) }
        return max(1, min(requested, Int((width + 10) / (minimum + 10))))
    }
}

struct NavigationLayoutPanel: View {
    @Binding var style: String
    var width: CGFloat
    var layout = NavigationLayout()
    private var mixed: Bool { style == LinksView.ViewStyle.hybrid.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("导航布局").font(.headline)
                Spacer()
                Button("恢复默认") {
                    style = LinksView.ViewStyle.hybrid.rawValue
                    layout.reset()
                }.buttonStyle(.link)
            }
            Segmented(options: [("hybrid", "卡片和图标"), ("cards", "全部卡片")], selection: $style)
            columns(mixed ? "业务系统 · 双环境卡片" : "所有卡片", selection: layout.$cards,
                    options: [3, 4, 5, 6], range: 2...6, minimum: mixed ? 112 : 168)
            if mixed {
                Divider()
                columns("单网址图标", selection: layout.$icons, options: [6, 8, 10, 12],
                        range: 3...12, minimum: max(64, layout.size + 14))
                slider("图标大小", layout.$size, 32...72, " pt")
                slider("图标圆角", layout.$radius, 0...50, "%")
                slider("不透明度", layout.$opacity, 30...100, "%")
                HStack {
                    Toggle("显示名称", isOn: layout.$names)
                    Spacer()
                    Toggle("图标阴影", isOn: layout.$shadow)
                }.toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            slider("分组间距", layout.$spacing, 8...40, " pt")
        }
        .padding(20)
        .frame(width: 336)
        .tint(Theme.accent)
        .preferredColorScheme(.light)
    }

    private func columns(_ title: String, selection: Binding<Int>, options: [Int],
                         range: ClosedRange<Int>, minimum: CGFloat) -> some View {
        let current = selection.wrappedValue
        let actual = layout.count(current, width: width, minimum: minimum)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text("每排 \(current) 个").monospacedDigit()
                Stepper(title, value: selection, in: range).labelsHidden()
            }
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { n in
                    let active = current == n
                    Button { selection.wrappedValue = n } label: {
                        VStack(spacing: 5) {
                            HStack(spacing: 2) {
                                ForEach(0..<n, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(active ? Theme.accent : Theme.ink3.opacity(0.5))
                                }
                            }.frame(height: 12)
                            Text("\(n) 列").font(.caption)
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity)
                        .background(active ? Theme.accent.opacity(0.08) : Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Theme.accent : Theme.ruleSoft))
                    }.buttonStyle(.plain)
                }
            }
            if actual < current {
                Text("当前宽度可排 \(actual) 个，拉宽窗口后自动恢复。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func slider(_ label: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String) -> some View {
        HStack {
            Text(label).frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0.rounded() }), in: range)
                .accessibilityLabel(label)
            Text("\(Int(binding.wrappedValue))" + unit).monospacedDigit().frame(width: 50, alignment: .trailing)
        }
    }
}

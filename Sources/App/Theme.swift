import SwiftUI
import AppKit

/// 设计系统：沿用网页版的语言——浅灰"纸面"上浮着白色"纸张"卡片，石墨色单色调，
/// 长而柔的阴影，数据只用一组板岩绿和一组柔红（休息日）。
/// 字号只增不减（标签 14 / 区块标题 19 / 侧栏 15 / 大数字 48+），数字用无衬线等宽 + 收紧字距。
enum Theme {
    // 纸面与墨色
    static let paper = Color(hex: 0xECECEA)
    static let sheet = Color.white
    static let sunk = Color(hex: 0xF5F5F3)
    static let ink = Color(hex: 0x1D1D1D)
    static let ink2 = Color(hex: 0x5E5E5E)
    static let ink3 = Color(hex: 0x8C8C8A)
    static let rule = Color(hex: 0xE3E3E0)
    static let ruleSoft = Color(hex: 0xEEEEEC)

    // 强调：石墨里带一点品牌绿，按钮和选中态都用它
    static let accent = Color(hex: 0x1B3358)
    static let brand = Color(hex: 0x24477A)

    // 语义色，都压低了饱和度，跟灰阶放在一起不刺眼
    static let urgent = Color(hex: 0xB0452E)
    static let urgentSoft = Color(hex: 0xF7E8E3)
    static let amber = Color(hex: 0xB07A22)
    static let amberSoft = Color(hex: 0xF6EEDD)
    static let slate = Color(hex: 0x3B6BC4)   // 开发中：清楚的蓝，和深蓝主色、已上线的绿都拉开
    static let slateSoft = Color(hex: 0xE5EDFA)
    static let moss = Color(hex: 0x3D8B5F)    // 已上线 / 成功：带一点饱和度的绿
    static let mossSoft = Color(hex: 0xE2F1E7)

    // 兼容旧名字
    static var info: Color { slate }
    static var testing: Color { amber }
    static var card: Color { sheet }
    static var line: Color { rule }

    /// 表单标签行固定高度：旁边带按钮（比如 AI 起名）的标签也一样高，并排的输入框才对得齐。
    static let formLabelHeight: CGFloat = 22

    static let label = Font.system(size: 14)
    static let section = Font.system(size: 19, weight: .semibold)
    static let body = Font.system(size: 14)
    static let headline = Font.system(size: 24, weight: .semibold)
    static let pageTitle = Font.system(size: 28, weight: .semibold)

    static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    static func stageColor(_ stage: Stage) -> Color {
        switch stage {
        case .todo: return ink3
        case .developing: return slate
        case .testing: return amber
        case .shipped: return moss
        case .closed: return ink3
        }
    }

    static func stageSoft(_ stage: Stage) -> Color {
        switch stage {
        case .todo, .closed: return sunk
        case .developing: return slateSoft
        case .testing: return amberSoft
        case .shipped: return mossSoft
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

// MARK: 卡片

struct SheetCard: ViewModifier {
    var padding: CGFloat = 22
    var radius: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.sheet)
                    .shadow(color: .black.opacity(0.055), radius: 18, x: 0, y: 10)
                    .shadow(color: .black.opacity(0.035), radius: 2, x: 0, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.black.opacity(0.04)))
    }
}

extension View {
    func card(padding: CGFloat = 22, radius: CGFloat = 18) -> some View { modifier(SheetCard(padding: padding, radius: radius)) }
}

// MARK: 按钮

/// 主按钮：石墨实心。danger 用于发布到生产这类不可撤回的动作。
/// 按钮样式只负责把参数交给内部视图：isEnabled 和悬停状态必须在视图里读才可靠。
struct PrimaryButtonStyle: ButtonStyle {
    var danger = false
    var large = false
    func makeBody(configuration: Configuration) -> some View {
        StyledButton(kind: danger ? .danger : .primary, large: large, label: configuration.label, pressed: configuration.isPressed)
    }
}

/// 次按钮：白底细边。
struct SecondaryButtonStyle: ButtonStyle {
    var large = false
    func makeBody(configuration: Configuration) -> some View {
        StyledButton(kind: .secondary, large: large, label: configuration.label, pressed: configuration.isPressed)
    }
}

/// 安静按钮：只有文字，悬停时出底色。用在卡片里的次要操作。
struct QuietButtonStyle: ButtonStyle {
    var color: Color = Theme.ink2
    func makeBody(configuration: Configuration) -> some View {
        StyledButton(kind: .quiet(color), large: false, label: configuration.label, pressed: configuration.isPressed)
    }
}

/// 圆形图标按钮。
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    func makeBody(configuration: Configuration) -> some View {
        StyledButton(kind: .icon(size), large: false, label: configuration.label, pressed: configuration.isPressed)
    }
}

struct StyledButton<Label: View>: View {
    enum Kind { case primary, danger, secondary, quiet(Color), icon(CGFloat) }
    let kind: Kind
    let large: Bool
    let label: Label
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        styled
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: pressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder private var styled: some View {
        let radius: CGFloat = large ? 10 : 8
        switch kind {
        case .primary, .danger:
            let fill = { if case .danger = kind { return Theme.urgent } else { return Theme.accent } }()
            label
                .font(.system(size: large ? 15 : 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, large ? 18 : 13)
                .frame(height: large ? 38 : 30)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(enabled ? fill : Theme.ink3.opacity(0.35))
                        .brightness(hovering && enabled ? 0.06 : 0)
                        .shadow(color: fill.opacity(enabled ? 0.25 : 0), radius: 6, y: 3)
                )
                .opacity(pressed ? 0.85 : 1)
                .scaleEffect(pressed ? 0.98 : 1)
                .contentShape(Rectangle())
        case .secondary:
            label
                .font(.system(size: large ? 15 : 13.5, weight: .medium))
                .foregroundStyle(enabled ? Theme.ink : Theme.ink3)
                .padding(.horizontal, large ? 16 : 12)
                .frame(height: large ? 38 : 30)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(pressed ? Theme.sunk : (hovering && enabled ? Color(hex: 0xFAFAF9) : Theme.sheet)))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.rule))
                .opacity(enabled ? 1 : 0.55)
                .contentShape(Rectangle())
        case .quiet(let color):
            label
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(enabled ? color : Theme.ink3)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(pressed ? Theme.rule : (hovering && enabled ? Theme.sunk : .clear)))
                .contentShape(Rectangle())
        case .icon(let size):
            label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Theme.ink2 : Theme.ink3.opacity(0.6))
                .frame(width: size, height: size)
                .background(Circle().fill(pressed ? Theme.rule : (hovering && enabled ? Theme.sunk : Theme.sheet)))
                .overlay(Circle().strokeBorder(Theme.rule))
                .contentShape(Circle())
        }
    }
}

// MARK: 小部件

struct StageBadge: View {
    let stage: Stage
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.stageColor(stage)).frame(width: 6, height: 6)
            Text(stage.rawValue)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.stageColor(stage))
        .padding(.horizontal, 9).frame(height: 22)
        .background(Theme.stageSoft(stage), in: Capsule())
    }
}

struct CountPill: View {
    let count: Int
    var tint: Color = Theme.ink2
    var body: some View {
        Text("\(count)")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(tint)
            .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 20)
            .background(Theme.sunk, in: Capsule())
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(Theme.section).foregroundStyle(Theme.ink)
            if let subtitle { Text(subtitle).font(Theme.label).foregroundStyle(Theme.ink3) }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// 页面顶部：大标题 + 一句说明 + 右侧操作。
struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing
    }
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.pageTitle).foregroundStyle(Theme.ink)
                if let subtitle { Text(subtitle).font(Theme.label).foregroundStyle(Theme.ink3) }
            }
            Spacer()
            trailing()
        }
    }
}

/// 圆角方块里的图标，用来区分待办类型。
struct IconTile: View {
    let symbol: String
    let tint: Color
    let soft: Color
    var size: CGFloat = 34
    var cornerRatio: CGFloat = 0.3
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(soft, in: RoundedRectangle(cornerRadius: size * cornerRatio, style: .continuous))
    }
}

/// 输入框：浅底细边，聚焦时边框加深。
struct FieldBox: ViewModifier {
    var mono = false
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(mono ? .system(size: 13.5, design: .monospaced) : .system(size: 14))
            .focused($focused)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(minHeight: 38)   // 和 controlBox 的下拉框、日期框一样高，并排时在一条线上
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(focused ? Theme.sheet : Theme.sunk))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? Theme.accent.opacity(0.55) : Theme.rule, lineWidth: focused ? 1.5 : 1))
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

extension View {
    func fieldBox(mono: Bool = false) -> some View { modifier(FieldBox(mono: mono)) }

    /// 下拉框、日期框套一层和输入框一样的外观，高度对齐。
    func controlBox() -> some View {
        self
            .padding(.horizontal, 6)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.sunk))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.rule))
    }
}

/// 表单里的一项：标签在上，控件在下。
struct FormField<Content: View>: View {
    let label: String
    var hint: String? = nil
    @ViewBuilder var content: () -> Content
    init(_ label: String, hint: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.label = label; self.hint = hint; self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                .frame(height: Theme.formLabelHeight, alignment: .leading)
            content()
            if let hint { Text(hint).font(.system(size: 12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// 分段选择：白色滑块在浅底上。
struct Segmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                Button { withAnimation(.easeOut(duration: 0.15)) { selection = value } } label: {
                    Text(label)
                        .font(.system(size: 13, weight: selection == value ? .semibold : .medium))
                        .foregroundStyle(selection == value ? Theme.ink : Theme.ink2)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background {
                            if selection == value {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.sheet)
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.ruleSoft))
    }
}

/// 品牌标：和网页版一样的三块方格。
/// 侧栏的标志：用 Resources/BrandMark.png（tools/make_icon.py 从设计稿生成，和应用图标同一张图）。
struct BrandMark: View {
    var size: CGFloat = 30
    private static let image: NSImage? = Bundle.main.url(forResource: "BrandMark", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable().interpolation(.high).antialiased(true)
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Theme.accent)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
    }
}

/// 空状态：图标 + 一句话。
struct EmptyNote: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(spacing: 10) {
            IconTile(symbol: symbol, tint: Theme.ink3, soft: Theme.sunk, size: 44)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink2)
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

// MARK: 选择框和日期框

/// 下拉选择：整个框都能点（不是只有文字那一小块），右边一个上下箭头。
struct SelectField<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var placeholder = ""
    var height: CGFloat = 38
    var mono = false
    var onSheet = false
    @State private var hovering = false

    var body: some View {
        let current = options.first { $0.0 == selection }?.1 ?? placeholder
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    selection = option.0
                } label: {
                    if option.0 == selection { Label(option.1, systemImage: "checkmark") } else { Text(option.1) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(current)
                    .font(mono ? .system(size: 13.5, design: .monospaced) : .system(size: 14))
                    .foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(onSheet ? Theme.sheet : (hovering ? Theme.sheet : Theme.sunk)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(hovering ? Theme.ink3.opacity(0.45) : Theme.rule))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
    }
}

/// 日期框：显示「2026-11-09 周一」，点开是日历，选好就收起。
struct DateField: View {
    @Binding var date: Date
    var releaseOnly = false
    var height: CGFloat = 38
    var onSheet = false
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                Text(Self.label(date)).font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(onSheet ? Theme.sheet : (hovering || open ? Theme.sheet : Theme.sunk)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(open ? Theme.accent.opacity(0.55) : (hovering ? Theme.ink3.opacity(0.45) : Theme.rule), lineWidth: open ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            if releaseOnly {
                ReleaseCalendar(date: date) { date = $0; open = false }.padding(12)
            } else {
                DatePicker("", selection: Binding(get: { date }, set: { date = $0; open = false }), displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .frame(width: 236, height: 180)
                    .padding(12)
            }
        }
    }

    static func label(_ date: Date) -> String {
        let key = Clock.dayKey(date)
        return "\(key) \(Worklog.dayTitle(key).suffix(2))"
    }
}

struct ReleaseCalendar: View {
    let date: Date
    let select: (Date) -> Void
    @State private var month: Date
    private let calendar = Clock.calendar

    init(date: Date, select: @escaping (Date) -> Void) {
        self.date = date
        self.select = select
        _month = State(initialValue: Clock.calendar.dateInterval(of: .month, for: date)!.start)
    }

    var body: some View {
        let count = calendar.range(of: .day, in: .month, for: month)!.count
        let offset = (calendar.component(.weekday, from: month) + 5) % 7
        VStack(spacing: 8) {
            HStack {
                monthButton(-1, "chevron.left", "上个月")
                Spacer()
                Text("\(String(calendar.component(.year, from: month)))年\(calendar.component(.month, from: month))月")
                Spacer()
                monthButton(1, "chevron.right", "下个月")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { Text($0).foregroundStyle(.secondary) }
                ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 24) }
                ForEach(1...count, id: \.self) { number in
                    let day = calendar.date(byAdding: .day, value: number - 1, to: month)!
                    let allowed = WorkCalendar.canRelease(on: day)
                    let selected = allowed && calendar.isDate(day, inSameDayAs: date)
                    Button { select(day) } label: {
                        Text("\(number)").frame(maxWidth: .infinity, minHeight: 24)
                            .foregroundStyle(selected ? .white : allowed ? Theme.ink : Theme.ink3.opacity(0.5))
                            .background(selected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!allowed)
                    .accessibilityLabel(DateField.label(day))
                }
            }
            Text("周六、周日和节假日不可选").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 236)
        .onChange(of: date) { _, new in month = calendar.dateInterval(of: .month, for: new)!.start }
    }

    private func monthButton(_ delta: Int, _ icon: String, _ label: String) -> some View {
        Button { month = calendar.date(byAdding: .month, value: delta, to: month)! } label: {
            Image(systemName: icon)
        }
        .accessibilityLabel(label)
    }
}

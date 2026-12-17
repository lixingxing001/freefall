import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

typealias P = Theme.Palette
typealias T = Theme.Typography

/// The Drop as a brand mark.
struct DropMark: View {
    var size: CGFloat = 16
    var body: some View {
        DropShape().fill(Theme.Gradient.body(for: .idle))
            .overlay(DropShape().stroke(.white.opacity(0.9), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct Keycap: View {
    let text: String
    var lit = false
    var body: some View {
        Text(text)
            .font(T.mono)
            .foregroundStyle(P.ink2)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(lit ? P.canopy : P.hairlineStrong, lineWidth: lit ? 1.5 : 0.5))
    }
}

/// 独立模式沿用后台输入协议，但界面只高亮用户真正选择的那一项。
struct ModeSegments: View {
    @Binding var mode: InputMode
    let driveAllowed: Bool
    private let independent: Bool
    private let chooseIndependent: (() -> Void)?

    // 保留只有四个协议模式的预览与测试入口。
    init(mode: Binding<InputMode>, driveAllowed: Bool) {
        _mode = mode
        self.driveAllowed = driveAllowed
        independent = false
        chooseIndependent = nil
    }

    init(state: AppState) {
        _mode = Binding(get: { state.mode }, set: { state.selectRegular($0) })
        driveAllowed = state.driveConsent
        independent = state.independent
        chooseIndependent = {
            if !state.independent { state.selectIndependent("") }
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(InputMode.allCases, id: \.self) { m in
                let blocked = m == .drive && !driveAllowed
                segment(m.title, selected: !independent && mode == m, blocked: blocked,
                        hint: blocked ? "请先在设置的安全选项中允许接管" : m.note) { mode = m }
                if m == .background, let chooseIndependent {
                    segment("独立", selected: independent, hint: "锁定一个应用，用虚拟指针操作，保留你的鼠标控制权。",
                            action: chooseIndependent)
                }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(P.surfaceSunken))
        .animation(Theme.Motion.snappy, value: mode)
        .animation(Theme.Motion.snappy, value: independent)
    }

    private func segment(_ title: String, selected: Bool, blocked: Bool = false,
                         hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(blocked ? P.ink3 : P.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: Theme.Radius.segment).fill(P.surface)
                            .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked)
        .help(hint)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 主面板和通用设置共用同一份目标选择逻辑。刷新列表不会自动选中或更换目标。
struct IndependentTargetPicker: View {
    @ObservedObject var state: AppState
    @ViewState private var apps: [String] = []

    private func refresh() {
        apps = AppState.shareableApps()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("目标应用").font(T.callout).foregroundStyle(P.ink2)
                Picker("目标应用", selection: Binding(get: { state.independentApp }, set: { state.selectIndependent($0) })) {
                    Text("选择运行中的应用").tag("")
                    if !state.independentApp.isEmpty && !apps.contains(state.independentApp) {
                        Text(state.independentApp).tag(state.independentApp)
                    }
                    ForEach(apps, id: \.self) { name in Text(name).tag(name) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("独立控制的目标应用")
                Button("刷新", action: refresh)
                    .buttonStyle(LinkButton())
                    .help("重新列出正在运行的应用")
            }
            if !state.independentApp.isEmpty && !state.independentReady {
                Text("目标应用不可用，请打开后刷新或重新选择。")
                    .font(T.callout).foregroundStyle(P.hold)
            }
            Text("共享所选应用的可见窗口。可在其他应用使用键鼠，请勿同时操作目标窗口。部分画布不支持后台拖动。默认最多 18 轮，可能增加模型费用。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refresh() }
    }
}

extension InputMode {
    var title: String {
        switch self {
        case .dryRun: return "模拟"
        case .background: return "后台"
        case .drive: return "接管"
        case .guide: return "引导"
        }
    }
    var note: String {
        switch self {
        case .dryRun: return "仅预演操作步骤，不会实际点击。"
        case .background: return "后台操作不移动你的鼠标。默认最多 18 轮，可能增加模型费用。"
        case .drive: return "使用真实鼠标和键盘。移动鼠标可接管，连按两次 Esc 停止。"
        case .guide: return "在屏幕上标注并讲解，由你完成操作。"
        }
    }
}

/// 16 pt status glyph for a step or task.
struct StepGlyph: View {
    let status: Step.Status
    var time: Double = 0
    var body: some View {
        ZStack {
            switch status {
            case .done:
                Circle().fill(P.canopySoft)
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(P.canopy)
            case .active:
                Circle().fill(P.canopySoft)
                Circle().fill(P.canopy).frame(width: 6, height: 6)
                    .opacity(Theme.Motion.reduce ? 1 : 0.5 + 0.5 * cos(time * 4))
            case .waiting:
                Circle().stroke(P.hold, lineWidth: 2).padding(2)
            case .todo:
                Circle().stroke(P.ink3, lineWidth: 1).padding(1.5)
            case .failed:
                Circle().fill(P.cutaway.opacity(0.14))
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(P.cutaway)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let text: String
    var trailing: AnyView? = nil
    var body: some View {
        HStack {
            Text(text).font(T.caption).foregroundStyle(P.ink3)
            Spacer()
            trailing
        }
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.button)
                .fill(LinearGradient(colors: [P.canopyHi, configuration.isPressed ? P.canopyDeep : P.canopy], startPoint: .top, endPoint: .bottom)))
            .shadow(color: P.canopy.opacity(0.35), radius: 4, y: 2)
    }
}

struct SecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(P.ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.button).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button).stroke(P.hairlineStrong, lineWidth: 0.5))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct LinkButton: ButtonStyle {
    var color: Color = P.ink2
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.callout).foregroundStyle(color).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Switch tinted Canopy in every window state (the system switch greys out
/// in inactive windows, which reads as "off").
struct CanopySwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Button { configuration.isOn.toggle() } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? P.canopy : P.ink.opacity(0.12)).frame(width: 32, height: 19)
                    Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).frame(width: 17, height: 17).padding(1)
                }
                .animation(Theme.Motion.snappy, value: configuration.isOn)
            }
            .buttonStyle(.plain)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

struct FormHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(T.caption).foregroundStyle(P.ink3) }
}

func formatDuration(_ s: Double) -> String {
    if s < 10 { return String(format: "%.1f s", s) }
    if s < 60 { return String(format: "%.0f s", s) }
    if s < 3600 { return String(format: "%.0f min", s / 60) }
    return String(format: "%.0f h", s / 3600)
}

/// 与分段按钮保持同一顺序。独立模式复用后台协议，但要单独显示其权限边界。
struct ModeComparison: View {
    struct Entry: Identifiable {
        let mode: InputMode?
        let detail: String
        let example: String
        var id: String { mode?.rawValue ?? "independent" }
        var title: String { mode?.title ?? "独立" }
    }

    static let entries: [Entry] = [
        Entry(mode: .dryRun, detail: "只预演步骤，不点击、不输入。操作键鼠可能暂停预演。", example: "先检查操作计划"),
        Entry(mode: .background, detail: "自动操作，不占鼠标。全屏共享时可跨应用，切换窗口可能影响目标。", example: "打开 IDEA 并新建文件"),
        Entry(mode: nil, detail: "只看和操作选定的应用。你可在其他应用使用键鼠，任务不会因此暂停。", example: "让 IDEA 写诗，同时用浏览器"),
        Entry(mode: .drive, detail: "使用真实鼠标和键盘。你移动鼠标或打字时，任务会暂停。", example: "操作不支持后台拖动的画布"),
        Entry(mode: .guide, detail: "标出位置并讲解，由你点击和输入。跟着操作不会暂停。", example: "学习如何设置快捷键")
    ]

    @ObservedObject var state: AppState
    var examples = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Self.entries) { entry in
                let selected = state.independent ? entry.mode == nil : entry.mode == state.mode
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(entry.title).font(T.label)
                        .foregroundStyle(selected ? P.canopyDeep : P.ink)
                        .frame(width: 30, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.detail).font(T.callout).foregroundStyle(selected ? P.ink : P.ink2)
                        if examples {
                            Text("例如，\(entry.example)").font(T.caption).foregroundStyle(P.ink2)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(P.canopyDeep).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(selected ? P.canopySoft : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if state.mode == .background {
                Text("后台和独立默认最多 18 轮，轮次越多，模型费用可能越高。")
                    .font(T.caption).foregroundStyle(P.ink2)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            if !state.driveConsent {
                Text("接管需要先在「安全」中允许使用真实鼠标和键盘。")
                    .font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

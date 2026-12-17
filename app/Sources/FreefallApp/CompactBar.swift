import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// 悬浮指令栏只观察应用已有的任务和回复，隐藏窗口不影响会话。
struct CompactBar: View {
    static let focusRequest = Notification.Name("Freefall.CompactBar.focus")
    static let width: CGFloat = 408
    @ObservedObject var state: AppState
    let openSettings: () -> Void
    let openHistory: () -> Void
    let openFull: () -> Void
    let hide: () -> Void

    @ViewState private var choosingMode = false
    @ViewState private var editing = false

    init(state: AppState, openSettings: @escaping () -> Void, openHistory: @escaping () -> Void,
         openFull: @escaping () -> Void, hide: @escaping () -> Void) {
        self.state = state
        self.openSettings = openSettings
        self.openHistory = openHistory
        self.openFull = openFull
        self.hide = hide
    }

    private var targetMissing: Bool { state.independent && !state.independentReady }

    private var modeTitle: String {
        if state.backgroundMouseEnabled { return "后台 · 可移动鼠标" }
        if !state.independent { return state.mode.title }
        return "独立 · " + (state.independentApp.isEmpty ? "选择应用" : state.independentApp)
    }

    private var sharing: String {
        let scope = state.captureMode == .screen ? "全屏" : "单应用"
        let mic = state.live || state.listening ? " · 麦克风" : ""
        if targetMissing { return "等待目标 · \(state.provider)" }
        let prefix = state.menuBarActivity.isActive ? "共享" : "请求时共享"
        return "\(prefix)\(scope)\(mic) · \(state.provider)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 7) {
                toolbar
                commandField
                CompactProgress(state: state, selectTarget: { choosingMode = true })
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(surface)
            if let answer = state.answer, !answer.isEmpty {
                CompactReply(state: state, text: answer)
                    .padding(12)
                    .background(surface)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var surface: some View {
        let card = RoundedRectangle(cornerRadius: Theme.Radius.popover, style: .continuous)
        return card.fill(P.surface).overlay(card.strokeBorder(P.hairlineStrong, lineWidth: 0.7))
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            DropMark(size: 13)
            Button { choosingMode.toggle() } label: {
                HStack(spacing: 4) {
                    Text(modeTitle).font(T.label).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .padding(.vertical, 4).padding(.horizontal, 8)
                .foregroundStyle(state.independent || state.backgroundMouseEnabled ? P.canopyDeep : P.ink)
                .background(state.independent || state.backgroundMouseEnabled ? P.canopySoft : P.surfaceSunken, in: Capsule())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: state.independent || state.backgroundMouseEnabled ? 152 : 64, alignment: .leading)
            .help("更改执行模式与目标应用")
            .accessibilityLabel("执行模式，\(modeTitle)")
            .popover(isPresented: $choosingMode, arrowEdge: .bottom) {
                CompactModeOptions(state: state)
            }
            // 拖动只落在这块非交互区域，不拦截输入、按钮或回复文本的选择。
            Text(sharing)
                .font(T.caption).foregroundStyle(P.ink2)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                .overlay(CompactDragArea(hint: sharing + "。拖动以移动悬浮栏。"))
            Menu {
                Button("打开完整面板", action: openFull)
                Button("历史记录", action: openHistory)
                Button("设置", action: openSettings)
                Divider()
                Button("退出 Freefall") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 22).accessibilityLabel("更多操作")
            Button(action: hide) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(P.ink2).frame(width: 20, height: 22)
            }
            .buttonStyle(.plain)
            .help("隐藏悬浮栏，任务继续运行")
            .accessibilityLabel("隐藏悬浮栏")
        }
    }

    private func submit() {
        guard !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if targetMissing { choosingMode = true; return }
        state.ask(state.draft)
    }

    private var commandField: some View {
        HStack(spacing: 8) {
            Button {
                if state.listening { state.stopListening() }
                else if targetMissing { choosingMode = true }
                else { state.startListening() }
            } label: {
                Image(systemName: state.listening ? "waveform" : "mic.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(state.listening ? P.cutaway : P.canopy)
                    .frame(width: 24, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(state.live)
            .accessibilityLabel(state.listening ? "结束语音输入" : "开始语音输入")
            .help(state.listening ? "结束语音并发送" : "点击说话，或按住 \(state.companion.talk.display)")
            CompactTextInput(text: $state.draft, editing: $editing,
                             placeholder: state.listening ? "正在聆听…" : "想让 Freefall 做什么？",
                             submit: submit)
                .frame(maxWidth: .infinity).frame(height: 22)
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                    .foregroundStyle(P.canopy).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送指令")
        }
        .padding(.horizontal, 6).frame(height: 36)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field)
            .stroke(editing ? P.canopy.opacity(0.55) : P.hairline, lineWidth: editing ? 1.2 : 0.5))
    }
}

/// 只在展开时读取共享详情，避免每次刷新计时或输入时查询钥匙串。
private struct CompactModeOptions: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("执行模式").font(T.headline)
            ModeSegments(state: state)
            if state.independent { IndependentTargetPicker(state: state) }
            if state.mode == .background { BackgroundMouseControl(state: state) }
            ModeComparison(state: state)
            if BrainLaunch.provider(named: state.provider).scripted {
                Text("演示模型仅预演，不实际操作。").font(T.callout).foregroundStyle(P.holdDeep)
            }
            Divider()
            Text(state.chineseSharing).font(T.caption).foregroundStyle(P.ink2)
        }
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
    }
}

private struct CompactProgress: View {
    @ObservedObject var state: AppState
    let selectTarget: () -> Void

    private var canStop: Bool {
        state.requestPending || state.current != nil || state.label == .thinking ||
            state.label == .working || state.label == .waiting
    }

    private var message: String {
        if state.label == .waiting { return "等待你确认" }
        if let task = state.current {
            if let last = task.steps.last {
                let result = last.status == .failed ? "未执行" : last.chineseAction
                return "第 \(task.steps.count) 步 · \(result)"
            }
            return state.label == .thinking ? "正在规划" : "正在执行"
        }
        if state.requestPending { return state.status == .connecting ? "正在连接" : "等待任务开始" }
        if state.independent && !state.independentReady { return "请先选择运行中的目标应用" }
        if state.listening || state.live { return "正在聆听" }
        if state.label == .paused { return state.interruption ?? state.progressNote ?? "已暂停" }
        if let note = state.progressNote { return note }
        switch state.status {
        case .off: return "发送后连接"
        case .connecting: return "正在连接"
        case .unreachable: return "服务连接失败"
        case .connected: return state.menuBarActivity.displayLabel.chineseStatus
        }
    }

    private var tint: Color {
        if state.label == .waiting || state.label == .paused { return P.hold }
        if canStop { return P.canopy }
        if state.answerIsProblem && state.answer != nil { return P.cutaway }
        if state.independent && !state.independentReady { return P.hold }
        if case .unreachable = state.status { return P.cutaway }
        return state.status == .connected ? P.landed : P.ink3
    }

    var body: some View {
        let task = state.current
        let detail = message
        HStack(spacing: 7) {
            Circle().fill(tint).frame(width: 6, height: 6)
            if let task {
                Text(task.title).font(T.label).foregroundStyle(P.ink)
                    .frame(maxWidth: 108, alignment: .leading).help(task.title)
            }
            Text(detail).font(T.callout).foregroundStyle(P.ink2)
                .frame(maxWidth: .infinity, alignment: .leading).help(detail)
            if let task {
                // 只更新计时文本，不重建输入框、任务内容或回复卡。
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let elapsed = max(0, Int(tick.date.timeIntervalSince(task.started)))
                    Text(String(format: "%d:%02d", elapsed / 60, elapsed % 60))
                        .font(T.mono).foregroundStyle(P.ink2)
                }
                .fixedSize()
            }
            if canStop {
                Button(action: state.stop) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5).fill(P.cutaway).frame(width: 7, height: 7)
                        Text("停止").font(T.label).foregroundStyle(P.ink)
                    }
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(P.cutaway.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain).accessibilityLabel("停止任务")
            } else if state.independent && !state.independentReady {
                Button("选择应用", action: selectTarget).buttonStyle(LinkButton())
            } else if state.canContinue {
                Button("继续") { state.ask("继续") }.buttonStyle(LinkButton())
            } else if case .unreachable = state.status {
                Button("重试", action: state.connect).buttonStyle(LinkButton())
            } else {
                Text("连按两次 Esc 停止").font(T.caption).foregroundStyle(P.ink2)
            }
        }
        .lineLimit(1)
        .frame(height: 22)
    }
}

/// 采用真实排版高度。短回复只占一行，长内容在卡片内滚动。
private struct CompactReply: View {
    @ObservedObject var state: AppState
    let text: String
    @ViewState private var contentHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(state.answerIsProblem ? "问题详情" : "回复")
                    .font(T.label).foregroundStyle(state.answerIsProblem ? P.cutaway : P.ink)
                Spacer()
                if let result = state.answerNote, result == "Copied" || result == "Could not copy" {
                    Text(result == "Copied" ? "已复制" : "复制失败").font(T.caption).foregroundStyle(P.ink2)
                }
                Button("复制", action: state.copyAnswer).buttonStyle(LinkButton())
                Button { state.answer = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 10)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain).accessibilityLabel("关闭回复")
            }
            ScrollView {
                Text(text).textSelection(.enabled).font(T.body).foregroundStyle(P.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .frame(height: min(150, max(20, ceil(contentHeight))))
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct CompactDragArea: NSViewRepresentable {
    let hint: String

    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.toolTip = hint }
}

/// 原生编辑器持有中文输入法的组字状态。只有系统实际进入编辑时才显示焦点边框。
struct CompactTextInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    let placeholder: String
    let submit: () -> Void

    final class Field: NSTextField, NSTextFieldDelegate {
        var input: CompactTextInput?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            (window as? CompactPanel)?.activateForTyping()
            super.mouseDown(with: event)
            if currentEditor() == nil { window?.makeFirstResponder(self) }
        }

        @objc func focusRequested(_ note: Notification) {
            guard let panel = window as? CompactPanel, note.object as? CompactPanel === panel,
                  panel.isVisible else { return }
            panel.activateForTyping()
            panel.makeFirstResponder(self)
        }

        @objc func keyChanged(_ note: Notification) {
            guard let panel = window, note.object as? NSWindow === panel else { return }
            input?.editing = panel.isKeyWindow && NSApp.isActive && currentEditor() != nil
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            input?.editing = window?.isKeyWindow == true && NSApp.isActive
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            input?.editing = false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            input?.text = editor.string
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            input?.text = textView.string
            input?.submit()
            return true
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = field
        let center = NotificationCenter.default
        center.addObserver(field, selector: #selector(Field.focusRequested(_:)), name: CompactBar.focusRequest, object: nil)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(field, selector: #selector(Field.keyChanged(_:)), name: name, object: nil)
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.input = self
        field.placeholderString = placeholder
        field.setAccessibilityLabel("Freefall 指令")
        if let editor = field.currentEditor() as? NSTextView {
            // 更新进度时不能用上一帧草稿覆盖正在组合的拼音。
            if !editor.hasMarkedText(), editor.string != text { editor.string = text }
        } else if field.stringValue != text {
            field.stringValue = text
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        NotificationCenter.default.removeObserver(field)
        field.input = nil
        field.delegate = nil
    }
}

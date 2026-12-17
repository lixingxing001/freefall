import AppKit
import Carbon
import Combine
import FreefallClient
import FreefallCore
import SwiftUI

// Freefall: menu-bar app. The Drop lives on screen; this shell is the quiet
// utility around it (popover, onboarding, settings, history).
//
//   Freefall.app                      normal launch
//   FreefallApp --shot popover|onboarding|settings|history [--theme light|dark] [--frame-file PATH]
//                                     render one window with sample data for screenshots
//                                     (no brain connection, no microphone, no prompts)
//   Freefall --self-test DIR          onboarding to the Demo model and a dry run with the
//                                     app's own brain, settings isolated (see SelfTest.swift)
//   FreefallApp --render-onboarding DIR
//                                     every onboarding screen to PNG (ImageRenderer, light
//                                     and dark); needs no visible screen

/// 允许用户点入输入框，单纯更新进度或呈现回复时保持原应用的键盘焦点。
final class CompactPanel: NSPanel, NSWindowDelegate {
    var hideBar: () -> Void = {}
    private var content = NSSize(width: CompactBar.width, height: 108)
    private var moved: DispatchWorkItem?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // 仅用户主动点击和打开快捷键能激活应用。进度、回复与重新排版不抢键盘。
    func activateForTyping() {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if !isKeyWindow { makeKeyAndOrderFront(nil) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.keyCode == UInt16(kVK_ANSI_W) {
            hideBar()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 固定上沿向下展开，避免答复的出现使输入区域跳动。
    func fit(_ size: CGSize? = nil) {
        if let size, size.width > 0, size.height > 0 {
            content = NSSize(width: ceil(size.width), height: ceil(size.height))
        }
        guard let screen = screen ?? NSScreen.main else { return }
        let desired = CGRect(x: frame.minX, y: frame.maxY - content.height,
                             width: content.width, height: content.height)
        let inside = CommandBox.clamped(desired, to: screen.visibleFrame)
        if frame != inside { setFrame(inside, display: true) }
    }

    /// 跨屏拖动期间不把窗口拉回旧显示器。拖动停止后再校正边缘。
    func windowDidMove(_ notification: Notification) {
        moved?.cancel()
        let adjustment = DispatchWorkItem { [weak self] in self?.fit() }
        moved = adjustment
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: adjustment)
    }

    @objc func screenChanged(_ notification: Notification) { fit() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let state = AppState.shared
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var windows: [String: NSWindow] = [:]
    var hotkey: Hotkey?
    var stopHotkey: Hotkey?
    var openHotkey: Hotkey?
    /// The command box as a floating window, when the menu-bar icon cannot hold the popover.
    var commandPanel: NSPanel?
    private var compactPanel: CompactPanel?
    private var wantsCompact = false
    private var driveObserver: AnyCancellable?
    private var indicatorObserver: AnyCancellable?
    /// Built-in updates (design: src/freefall/update.py): nothing is asked until the user clicks
    /// "检查更新…" or turns on the daily check.
    var updates: UpdateController?
    let updateItem = NSMenuItem(title: "检查更新…", action: nil, keyEquivalent: "")

    /// An accessory app shows no menu bar, but AppKit still finds the editing shortcuts
    /// (Cmd+V, Cmd+C, Cmd+A, Cmd+Z) through the main menu's key equivalents. Without one,
    /// nothing sends them to the focused field, so a key could not be pasted.
    func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        updateItem.target = updates
        updateItem.action = #selector(UpdateController.menuAction)
        appMenu.addItem(updateItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Freefall", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Apps a crashed or killed run asked for their accessibility tree go back first.
        try? FileManager.default.createDirectory(at: UpdateController.profile, withIntermediateDirectories: true)
        SecureFieldMask.manualStateFile = UpdateController.profile.appendingPathComponent("manual-accessibility.json")
        SecureFieldMask.restoreAfterCrash()
        let u = UpdateController(state: state)
        u.changed = { [weak self] in self?.refreshUpdateItem() }
        state.openUpdate = { [weak self, weak u] in
            self?.popover.performClose(nil)
            u?.menuAction()
        }
        updates = u
        installMenu()
        u.start()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.image(running: false)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("Freefall")
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self

        state.overlay.model.visible = state.showBuddy
        state.overlay.model.followPointer = state.followCursor && !state.independent
        state.overlay.show()
        indicatorObserver = state.$status.combineLatest(state.$live, state.$captureMode, state.$privateApp)
            .combineLatest(state.$label, state.$listening)
            .sink { [weak self] _ in
                // Published emits before the properties are set.
                DispatchQueue.main.async { self?.refreshIndicator() }
            }
        state.showDisclosure = { [weak self] in
            guard let self, self.windows["onboarding"]?.isVisible != true else { return }
            self.show("disclosure")
        }

        state.didSubmit = { [weak self] in self?.showSubmittedTask() }
        // 用户的隐藏选择与接管时暂避分开，任务结束不会让手动关闭的小窗重新出现。
        driveObserver = state.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.driving ?? false }
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshCompactVisibility() }

        state.runOnboarding = { [weak self] in self?.rerunOnboarding() }
        state.shortcutsChanged = { [weak self] in self?.registerShortcuts() }
        registerShortcuts()
        state.recordStatus()  // what `freefall-client doctor` reports for this app, not for a terminal
        // Look for a signed-in Codex CLI up front, so a user on the Demo model
        // or without a key is offered the ChatGPT plan without opening Settings.
        // A provider the user never chose is the first model that works here
        // (ModelChoice.firstWorking); the slow checks finish before connecting.
        if !state.onboarded {
            state.pickFirstModel {}
            show("onboarding")
        } else {
            wantsCompact = true
            refreshCompactVisibility()
            state.pickFirstModel { [weak self] in
                guard let self else { return }
                if self.state.modelOffer != nil, self.state.chatgptSignIn == .unchecked { self.state.checkChatGPTPlan() }
                self.state.connect()
            }
        }
    }

    /// Settings > General > Run onboarding again: a fresh flow from the welcome.
    /// The consent already given stays; the disclosure page asks again only for a new company.
    func rerunOnboarding() {
        windows["settings"]?.close()
        windows["onboarding"]?.close()
        windows["onboarding"] = nil
        show("onboarding")
    }

    /// Opening Freefall again (Dock, Finder, Spotlight) opens the command box,
    /// so it is reachable even when the menu-bar icon hides behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !state.onboarded { show("onboarding") } else { openCommandBox() }
        return false
    }

    /// 接管使用真实指针。任务执行时让小窗完全离开桌面，不修改点击保护。
    private var driving: Bool {
        state.effectiveMode == .drive && (state.requestPending || state.label == .thinking ||
            state.label == .working || state.label == .waiting ||
            (state.current != nil && state.label != .paused))
    }

    private func makeCompactPanel() -> CompactPanel? {
        guard let visible = CommandBox.visibleFrame(at: NSEvent.mouseLocation,
            screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) }) else { return nil }
        let initial = CGRect(x: visible.maxX - CompactBar.width - 18, y: visible.maxY - 126,
                             width: CompactBar.width, height: 108)
        let panel = CompactPanel(contentRect: CommandBox.clamped(initial, to: visible),
                                 styleMask: [.borderless],
                                 backing: .buffered, defer: false)
        panel.delegate = panel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setAccessibilityLabel("Freefall 悬浮指令栏")
        panel.hideBar = { [weak self] in self?.hideCompact() }
        let bar = CompactBar(state: state,
            openSettings: { [weak self] in self?.show("settings") },
            openHistory: { [weak self] in self?.show("history") },
            openFull: { [weak self] in self?.openFullCommandBox() },
            hide: panel.hideBar)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak panel] size in
                DispatchQueue.main.async { panel?.fit(size) }
            }
        let hosting = NSHostingController(rootView: bar)
        // 高度由最外层视图的实际排版决定，不让 AppKit 同时从下沿调整窗口。
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        NotificationCenter.default.addObserver(panel, selector: #selector(CompactPanel.screenChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        return panel
    }

    private func refreshCompactVisibility() {
        guard wantsCompact, !driving, !popover.isShown, commandPanel?.isVisible != true,
              windows["onboarding"]?.isVisible != true else {
            if compactPanel?.isVisible == true { compactPanel?.orderOut(nil) }
            return
        }
        if compactPanel == nil { compactPanel = makeCompactPanel() }
        guard let panel = compactPanel, !panel.isVisible else { return }
        panel.fit()
        panel.orderFrontRegardless()
    }

    private func hideCompact() {
        wantsCompact = false
        let returnFocus = compactPanel?.isKeyWindow == true && NSApp.isActive
        compactPanel?.makeFirstResponder(nil)
        compactPanel?.orderOut(nil)
        if returnFocus { NSApp.deactivate() }
    }

    /// 菜单栏或打开快捷键明确请求输入，才让小窗成为键盘目标。
    @objc func openCommandBox() {
        guard state.onboarded else { show("onboarding"); return }
        popover.performClose(nil)
        commandPanel?.close()
        wantsCompact = true
        refreshCompactVisibility()
        guard let panel = compactPanel, panel.isVisible else { return }
        panel.activateForTyping()
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            NotificationCenter.default.post(name: CompactBar.focusRequest, object: panel)
        }
    }

    private func showSubmittedTask() {
        guard state.onboarded, windows["onboarding"]?.isVisible != true else { return }
        let returnFocus = NSApp.isActive &&
            (popover.isShown || commandPanel?.isKeyWindow == true || compactPanel?.isKeyWindow == true)
        popover.performClose(nil)
        commandPanel?.close()
        if compactPanel?.isKeyWindow == true {
            compactPanel?.makeFirstResponder(nil)
            compactPanel?.orderOut(nil)
        }
        if returnFocus { NSApp.deactivate() }
        wantsCompact = true
        refreshCompactVisibility()
    }

    /// 完整面板仅从菜单主动打开。保留原先对刘海和窄屏的处理。
    @objc func openFullCommandBox() {
        guard !popover.isShown, !driving else { return }
        compactPanel?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let p = commandPanel, p.isVisible {  // already open, maybe because the popover did not fit
            p.makeKeyAndOrderFront(nil)
            return
        }
        guard commandBoxPresentation == .popover, let b = statusItem?.button, let screen = b.window?.screen else {
            showCommandPanel()
            return
        }
        commandPanel?.close()
        popover.contentViewController = commandView(on: screen).makeController()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }

    func commandView(on screen: NSScreen) -> PopoverView {
        PopoverView(state: state, openSettings: { [weak self] in self?.show("settings") },
                    openHistory: { [weak self] in self?.show("history") },
                    maximumHeight: CommandBox.maxHeight(visibleFrame: screen.visibleFrame))
    }

    /// Watches the shown popover's window; AppKit can move or grow it after
    /// it opens (the opening animation, content that grows).
    private var popoverWatch: [NSObjectProtocol] = []

    func popoverDidShow(_ notification: Notification) {
        guard let w = popover.contentViewController?.view.window else { return }
        let check: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.keepPopoverOnScreen() }
        }
        popoverWatch = [NSWindow.didResizeNotification, NSWindow.didMoveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: w, queue: .main, using: check)
        }
        keepPopoverOnScreen()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverWatch.forEach(NotificationCenter.default.removeObserver)
        popoverWatch = []
        DispatchQueue.main.async { [weak self] in self?.refreshCompactVisibility() }
    }

    /// The popover's content (the box under its arrow) must lie inside the
    /// visible frame of its screen; otherwise it gives way to the floating
    /// window there, which is always placed inside it.
    func keepPopoverOnScreen() {
        guard popover.isShown, let v = popover.contentViewController?.view, let w = v.window,
              let screen = w.screen ?? statusItem?.button?.window?.screen else { return }
        let content = w.convertToScreen(v.convert(v.bounds, to: nil))
        if CommandBox.fits(content, in: screen.visibleFrame) { return }
        popover.performClose(nil)
        showCommandPanel(on: screen)
    }

    /// macOS acts on this shortcut itself: an input-source shortcut
    /// (symbolic hotkeys 60 and 61) with more than one keyboard input source.
    func systemHolds(_ s: Shortcut) -> Bool {
        SystemShortcuts.holds(s, symbolicHotKeys: AppState.symbolicHotKeys, keyboardSources: AppState.keyboardSources)
    }

    var commandBoxPresentation: CommandBox.Presentation {
        guard let b = statusItem?.button, let w = b.window else { return .floating }
        let frame = w.convertToScreen(b.convert(b.bounds, to: nil))
        let screen = w.screen
        let notch = screen.flatMap { CommandBox.notch(leftArea: $0.auxiliaryTopLeftArea, rightArea: $0.auxiliaryTopRightArea) }
        return CommandBox.presentation(button: frame, visible: w.occlusionState.contains(.visible),
                                       screen: screen?.frame, notch: notch)
    }

    /// Keeps the floating window inside its screen's visible frame as its
    /// content grows (an NSWindow grows up from its bottom edge); removed
    /// when the window closes.
    private var panelWatch: [NSObjectProtocol] = []

    /// The floating command box, on `screen` or else the screen the pointer
    /// is on, sized for it and placed inside its visible frame. Freefall is
    /// made the active app first, so typing and Esc go to the box even when
    /// it opens from a menu-bar click (or the popover fallback) while
    /// another app is in front.
    func showCommandPanel(on screen: NSScreen? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        popover.performClose(nil)
        if let p = commandPanel, p.isVisible, screen == nil || p.screen == screen {
            p.makeKeyAndOrderFront(nil)
            return
        }
        commandPanel?.close()
        let screens = NSScreen.screens
        let pointer = CommandBox.visibleFrame(at: NSEvent.mouseLocation, screens: screens.map { ($0.frame, $0.visibleFrame) })
        guard let screen = screen ?? screens.first(where: { $0.visibleFrame == pointer }) ?? NSScreen.main else { return }
        let host = NSHostingController(rootView: commandView(on: screen).background(P.surface))
        host.sizingOptions = [.preferredContentSize]
        host.view.setFrameSize(host.preferredContentSize)  // placed from its real size, as the popover
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.titled, .closable, .fullSizeContentView]
        p.title = "Freefall"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.setAccessibilityLabel("Freefall command box")
        p.setFrameOrigin(CommandBox.floatingOrigin(size: p.frame.size, visibleFrame: screen.visibleFrame))
        stopPanelWatch()
        let center = NotificationCenter.default
        panelWatch = [
            center.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak p] _ in
                MainActor.assumeIsolated {
                    guard let p else { return }
                    let inside = CommandBox.clamped(p.frame, to: (p.screen ?? screen).visibleFrame)
                    if inside != p.frame { p.setFrame(inside, display: true) }
                }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    // Only this window's close: a replaced window's close must not drop the new one's watch.
                    guard let self, (note.object as? NSWindow) === self.commandPanel else { return }
                    self.stopPanelWatch()
                    DispatchQueue.main.async { [weak self] in self?.refreshCompactVisibility() }
                }
            },
        ]
        commandPanel = p
        p.makeKeyAndOrderFront(nil)
    }

    func stopPanelWatch() {
        panelWatch.forEach(NotificationCenter.default.removeObserver)
        panelWatch = []
    }

    /// Talk (hold), open the command box, and the optional extra stop
    /// shortcut, from Settings. Esc twice is separate (the input tap) and always on.
    func registerShortcuts() {
        hotkey = nil
        stopHotkey = nil
        openHotkey = nil
        var taken: [String] = []
        let talk = state.companion.talk
        refreshIndicator()  // the tooltip names the chosen talk shortcut
        let h = Hotkey(id: 1, keyCode: UInt32(talk.keyCode), modifiers: talk.carbonModifiers,
                       down: { [weak self] in self?.state.startListening() },
                       up: { [weak self] in self?.state.stopListening() })
        if h.registered { hotkey = h } else { taken.append(talk.display) }
        if let stop = state.companion.stop {
            let s = Hotkey(id: 2, keyCode: UInt32(stop.keyCode), modifiers: stop.carbonModifiers,
                           down: { [weak self] in self?.state.stop() }, up: {})
            if s.registered { stopHotkey = s } else { taken.append(stop.display) }
        }
        // The open shortcut: refused when it is the talk or stop shortcut, or
        // one macOS holds itself; said so in Settings and onboarding.
        let c = state.companion
        var openProblem = CommandBox.openShortcutProblem(open: c.open, talk: c.talk, stop: c.stop,
                                                         systemHeld: c.open.map(systemHolds) ?? false)
        if let open = c.open, openProblem == nil {
            let o = Hotkey(id: 3, keyCode: UInt32(open.keyCode), modifiers: open.carbonModifiers,
                           down: { [weak self] in self?.openCommandBox() }, up: {})
            if o.registered {
                openHotkey = o
            } else {
                openProblem = CommandBox.openShortcutProblem(open: open, talk: c.talk, stop: c.stop,
                                                             systemHeld: false, registered: false)
            }
        }
        state.openShortcutNote = openProblem
        let held = systemHolds(talk)
        state.shortcutNote = !taken.isEmpty
            ? "\(taken.joined(separator: " and ")) is already used by another app. Pick another shortcut."
            : (held ? SystemShortcuts.note(talk) : nil)
    }

    func applicationWillTerminate(_ n: Notification) {
        state.finishSession()
        state.session?.close()
        state.cancelChatGPTSignIn?()  // a `codex login` still waiting stops with the app
        state.brain.stop()  // only stops a brain this app started
        SecureFieldMask.restoreManualAccessibility()  // Electron apps and browsers go back as they were
    }

    /// "Screen → OpenAI" next to the icon while frames stream, with the full
    /// sentence as tooltip and accessibility label; the bare icon otherwise.
    func refreshIndicator() {
        guard let item = statusItem, let b = item.button else { return }
        let activity = state.menuBarActivity
        b.image = StatusIcon.image(running: activity.isActive)
        let label = activity.displayLabel
        let word = label == .idle ? "" : ", \(label.word)"
        if state.status == .connected {
            item.length = NSStatusItem.variableLength
            b.imagePosition = .imageLeading
            b.title = " " + state.menuBarTitle
            b.toolTip = "\(state.sendingText). Hold \(state.companion.talk.display) to talk."
            b.setAccessibilityLabel("Freefall\(word). \(state.sendingText)")
        } else {
            item.length = NSStatusItem.squareLength
            b.title = ""
            b.imagePosition = .imageOnly
            b.toolTip = "Freefall: hold \(state.companion.talk.display) to talk. Not sending anything."
            b.setAccessibilityLabel("Freefall\(word)")
        }
    }

    @objc func togglePopover() {
        guard let b = statusItem?.button else { return }
        if let e = NSApp.currentEvent, e.type == .rightMouseUp || e.modifierFlags.contains(.control) {
            popover.performClose(nil)
            statusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
            return
        }
        if driving {
            statusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
        } else if compactPanel?.isVisible == true && compactPanel?.isKeyWindow == true {
            hideCompact()
        } else {
            openCommandBox()
        }
    }

    /// Right-click (or Control-click) on the menu-bar icon.
    func statusMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        if state.requestPending || state.current != nil || state.menuBarActivity.isActive {
            m.addItem(withTitle: "停止任务", action: #selector(stopTask), keyEquivalent: "").target = self
        }
        if !driving {
            if compactPanel?.isVisible == true {
                m.addItem(withTitle: "隐藏悬浮栏", action: #selector(hideBarFromMenu), keyEquivalent: "").target = self
            } else {
                m.addItem(withTitle: "打开悬浮栏", action: #selector(openCommandBox), keyEquivalent: "").target = self
            }
            m.addItem(withTitle: "打开完整面板", action: #selector(openFullCommandBox), keyEquivalent: "").target = self
        }
        m.addItem(.separator())
        if let u = updates {
            let check = NSMenuItem(title: u.menuTitle, action: #selector(UpdateController.menuAction), keyEquivalent: "")
            check.target = u
            check.isEnabled = u.menuEnabled
            m.addItem(check)
            if let old = u.installer.rollbackVersion {
                let back = NSMenuItem(title: "Go back to Freefall \(old)…", action: #selector(UpdateController.rollbackAction),
                                      keyEquivalent: "")
                back.target = u
                m.addItem(back)
            }
            m.addItem(.separator())
        }
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settings.target = self
        m.addItem(settings)
        m.addItem(withTitle: "退出 Freefall", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return m
    }

    @objc func hideBarFromMenu() { hideCompact() }
    @objc func stopTask() { state.stop() }
    @objc func openSettingsWindow() { show("settings") }

    /// The app menu's update item follows the update phase (title, progress, enabled).
    func refreshUpdateItem() {
        guard let u = updates else { return }
        updateItem.title = u.menuTitle
        updateItem.isEnabled = u.menuEnabled
    }

    func show(_ name: String) {
        popover.performClose(nil)
        if let w = windows[name] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = AppWindows.make(name, state: state) { [weak self] in
            self?.windows[name]?.close()
            if name == "onboarding", self?.state.onboarded == true {
                self?.wantsCompact = true
                self?.refreshCompactVisibility()
            }
            if name != "disclosure" { self?.state.connect() }  // accepting connects by itself
        }
        w.isReleasedWhenClosed = false
        w.center()
        windows[name] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum AppWindows {
    static func make(_ name: String, state: AppState, onboardingDone: @escaping () -> Void = {}) -> NSWindow {
        let view: AnyView
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        var title = "Freefall"
        switch name {
        case "onboarding":
            // A first run picks up where it left off (a relaunch for Screen
            // Recording); Run onboarding again starts from the agent page.
            let flow = state.onboarded ? OnboardingFlow()
                : OnboardingFlow.resume(saved: state.onboardingResumeStep,
                                        .init(consentCovered: state.disclosureAccepted,
                                              permissionsGranted: PermissionsModel.allGranted))
            view = AnyView(OnboardingView(state: state, flow: flow, finish: onboardingDone))
            style.insert(.fullSizeContentView)
        case "settings":
            view = AnyView(SettingsView(state: state))
            title = "设置"
            style.insert(.fullSizeContentView)
        case "history":
            view = AnyView(HistoryView(state: state))
            title = "历史记录"
            style.insert(.fullSizeContentView)
        case "disclosure":
            view = AnyView(DisclosureView(state: state, done: onboardingDone))
            title = "What Freefall sends"
        default:
            view = AnyView(PopoverView(state: state).background(.regularMaterial))
        }
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.styleMask = style
        w.title = title
        if name == "onboarding" {
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        }
        if name == "settings" || name == "history" {
            // Quiet chrome like the mock: no visible title, content runs under the bar.
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
        }
        return w
    }
}

/// Menu-bar icon: template outline, with an orange dot during tasks or microphone capture.
enum StatusIcon {
    static func image(running: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let k: CGFloat = 14 / 28
            let p = NSBezierPath()
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 2 + x * k, y: 2 + y * k) }
            p.move(to: pt(3, 3))
            p.line(to: pt(18.43, 7.34))
            p.appendArc(withCenter: pt(16, 16), radius: 9 * k, startAngle: atan2(7.34 - 16, 18.43 - 16) * 180 / .pi,
                        endAngle: atan2(18.43 - 16, 7.34 - 16) * 180 / .pi, clockwise: false)
            p.close()
            p.lineWidth = 1.4
            NSColor.black.setStroke()
            p.stroke()
            if running {
                NSColor(srgbRed: 1, green: 0.384, blue: 0.2, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 13, width: 4, height: 4)).fill()
            }
            return true
        }
        img.isTemplate = !running
        return img
    }
}

/// Global hotkey with press and release (push to talk), via Carbon.
final class Hotkey {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    let id: UInt32
    let down: () -> Void
    let up: () -> Void
    /// False when another app already registered the same shortcut.
    private(set) var registered = false

    init(id: UInt32, keyCode: UInt32, modifiers: UInt32, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.id = id
        self.down = down
        self.up = up
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            let hk = Unmanaged<Hotkey>.fromOpaque(data).takeUnretainedValue()
            var hid = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hid)
            // Each shortcut has its own handler: pass the others' events on.
            guard hid.id == hk.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.down() } else { hk.up() }
            return noErr
        }, 2, &types, me, &handler)
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4646_4C4C), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        registered = status == noErr
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Entry

let argv = CommandLine.arguments
let app = NSApplication.shared
if let i = argv.firstIndex(of: "--render-onboarding"), i + 1 < argv.count {
    exit(MainActor.assumeIsolated { OnboardingRender.run(to: argv[i + 1]) } ? 0 : 1)
} else if let i = argv.firstIndex(of: "--shot"), i + 1 < argv.count {
    Shots.run(name: argv[i + 1], argv: argv)
} else if let i = argv.firstIndex(of: "--self-test"), i + 1 < argv.count {
    SelfTest.run(outDir: argv[i + 1])
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

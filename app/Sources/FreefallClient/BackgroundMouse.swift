import AppKit
import FreefallCore

/// 只在已获允许、用户空闲、前台窗口和观察时一致时，借用一次系统鼠标。
/// 整个手势只选择一次投递路径。已发出部分事件的手势绝不再次通过进程投递。
final class BackgroundMouse {
    private let lock = NSLock()
    private var lastActivity: Double
    private var revision: UInt64 = 0
    struct Observation {
        let process: ProcessIdentity
        let windows: [StackedWindow]
    }
    var now: () -> Double
    var monitorReady: () -> Bool
    var freeButtons: () -> Bool = {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]).isEmpty
            && ![CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
    }
    var stack: (pid_t) -> [StackedWindow] = { pid in
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = OwnWindows.snapshot()
        return Executor.clickStack(rows, target: pid, own: ProcessInfo.processInfo.processIdentifier,
                                   ownClickThrough: own.clickThrough, ownTakingClicks: own.takingClicks)
    }

    init(clock: SessionClock, monitorReady: @escaping () -> Bool) {
        self.now = clock.now
        self.monitorReady = monitorReady
        self.lastActivity = clock.now()
    }

    // 输入监听在线程间仅共享时间戳和序号，不保存用户按键或内容。
    func yieldPointer() {
        lock.withLock {
            lastActivity = now()
            revision &+= 1
        }
    }

    private var ticket: UInt64? {
        guard monitorReady() else { return nil }
        return lock.withLock { now() - lastActivity >= 0.8 ? revision : nil }
    }

    var canBringForward: Bool { ticket != nil && freeButtons() }

    func sendIfIdle(_ command: Command, events: [OSEvent], executor e: Executor,
                    pid: pid_t, observed: Observation?, cursor: CGPoint?) -> ExecOutcome? {
        switch command {
        case .click, .double, .drag, .scroll: break
        default: return nil
        }
        guard e.mode == .background, e.targetApp == nil, e.independentTarget == nil, e.held.isEmpty,
              pid != e.ownPID, let observed, pid == observed.process.pid, e.frontmostPID() == pid, e.targetAlive(observed.process),
              let token = ticket, freeButtons(), let cursor else { return nil }
        let initial = observed.windows
        guard let window = initial.first(where: { $0.contains(cursor.x, cursor.y) }), window.isTarget, window.windowID != nil else { return nil }
        func hit(_ event: OSEvent, in list: [StackedWindow]) -> Bool {
            guard let x = event.x, let y = event.y else { return false }
            return list.first(where: { $0.contains(x, y) }) == window
        }
        guard events.allSatisfy({ $0.kind == .sleep || ($0.usesPointer && hit($0, in: initial)) }) else { return nil }

        let started = now()
        var down: MouseButton?
        var last = cursor
        var posted = false
        func failed(_ reason: String) -> ExecOutcome {
            if let down {
                // 交还鼠标时释放本次已按下的按钮，不重新点击、不把指针拉回起点。
                try? e.poster.post(OSEvent(.mouseUp, x: last.x, y: last.y, button: down), to: .system)
            }
            return ExecOutcome(ok: false, error: reason, via: posted ? "hid-events" : "none",
                               postedAt: started, planned: events, cursor: last)
        }
        for event in events {
            if event.usesPointer {
                guard e.frontmostPID() == pid, e.targetAlive(observed.process), hit(event, in: stack(pid)),
                      ticket == token, down != nil || freeButtons() else {
                    // 还没有任何输入时才允许退回原有的应用内投递。
                    return posted ? failed("background_mouse_interrupted") : nil
                }
            }
            do { try e.poster.post(event, to: .system) }
            catch { return failed("background_mouse_failed") }
            if let x = event.x, let y = event.y {
                last = CGPoint(x: x, y: y)
                posted = true
            }
            if event.kind == .mouseDown { down = event.button }
            if event.kind == .mouseUp { down = nil }
        }
        return ExecOutcome(ok: true, via: "hid-events", postedAt: started, planned: events, cursor: last)
    }
}

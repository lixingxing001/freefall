import ApplicationServices
import CoreGraphics
import Foundation
import FreefallCore

/// Where OS events go.
public enum PostTarget: Hashable, Sendable {
    /// The HID event stream (drive mode): moves the real pointer.
    case system
    /// One process (background mode): the real pointer does not move.
    case process(pid_t)
}

public protocol EventPoster: AnyObject {
    func post(_ e: OSEvent, to target: PostTarget) throws
}

public enum PostError: Error, CustomStringConvertible, Equatable {
    case createFailed(String)
    case noPostAccess
    public var description: String {
        switch self {
        case .createFailed(let k): return "could not create \(k) event"
        case .noPostAccess: return "no permission to post events (Accessibility)"
        }
    }
}

/// Records events instead of posting them (dry-run and tests).
public final class RecordingPoster: EventPoster {
    public private(set) var log: [(OSEvent, PostTarget)] = []
    public init() {}
    public func post(_ e: OSEvent, to target: PostTarget) throws { log.append((e, target)) }
    public func clear() { log.removeAll() }
}

/// 保留 Quartz 的从前到后顺序，悬浮面板、菜单及弹窗与普通窗口一起命中。
struct BackgroundWindow: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let bounds: CGRect

    static func visible() -> [BackgroundWindow] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return parse(rows as? [[String: Any]] ?? [])
    }

    static func parse(_ rows: [[String: Any]]) -> [BackgroundWindow] {
        let maxLayer = CGWindowLevelForKey(.popUpMenuWindow)
        return rows.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id != 0,
                  let layer = (w[kCGWindowLayer as String] as? NSNumber)?.int32Value, layer >= 0, layer <= maxLayer,
                  (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue != false,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  width > 0, height > 0 else { return nil }
            return BackgroundWindow(pid: pid, id: id, bounds: CGRect(x: x, y: y, width: width, height: height))
        }
    }

    static func pidAt(_ point: CGPoint, windows: [BackgroundWindow], excluding ownPID: pid_t,
                      own: (clickThrough: Set<Int>, takingClicks: [CGRect])) -> pid_t? {
        guard !own.takingClicks.contains(where: { $0.contains(point) }) else { return nil }
        for w in windows where w.bounds.contains(point) {
            if w.pid != ownPID { return w.pid }
            // 只穿透明确忽略点击的浮层。主面板覆盖的像素不能透投到下层应用。
            if !own.clickThrough.contains(Int(w.id)) { return nil }
        }
        return nil
    }
}

enum BackgroundPointerError: String, Error, CustomStringConvertible {
    case noWindow = "off_target_window"
    case changed = "target_changed"
    case missing = "background_pointer_missing"
    var description: String { rawValue }
}

/// 普通后台有自己的虚拟指针。从按下到抬起，只操作原进程实例和原窗口。
struct BackgroundPointer {
    struct Hit {
        let point: CGPoint
        let window: BackgroundWindow
        let number: Int64
        let delta: CGPoint
    }

    private var process: ProcessIdentity?
    private var last: Hit?
    private var button: MouseButton?
    private var serial: Int64 = 0

    mutating func clearPress() { button = nil }

    mutating func resolve(_ e: OSEvent, process owner: ProcessIdentity, windows: [BackgroundWindow]) throws -> Hit {
        let previous = process == owner ? last : nil
        let point: CGPoint
        if let x = e.x, let y = e.y, x.isFinite, y.isFinite { point = CGPoint(x: x, y: y) }
        else if e.x == nil, e.y == nil, let previous { point = previous.point }
        else { throw BackgroundPointerError.missing }

        let window: BackgroundWindow
        if let button {
            // 比如右键按下后出现菜单，抬起仍须交给最初收到按下的窗口。
            guard e.kind == .mouseDrag || e.kind == .mouseUp, e.button == button,
                  let previous, windows.contains(previous.window), previous.window.bounds.contains(point)
            else { throw BackgroundPointerError.changed }
            window = previous.window
        } else {
            guard e.kind != .mouseDrag, e.kind != .mouseUp else { throw BackgroundPointerError.changed }
            guard let hit = windows.first(where: { $0.pid == owner.pid && $0.bounds.contains(point) })
            else { throw BackgroundPointerError.noWindow }
            if e.kind != .mouseMove, let last, last.point == point,
               process != owner || last.window != hit { throw BackgroundPointerError.changed }
            window = hit
        }
        if e.kind == .mouseDown {
            serial = serial % 32767 + 1
            button = e.button
        }
        var delta = CGPoint.zero
        if let previous, previous.window == window {
            delta = CGPoint(x: point.x.rounded() - previous.point.x.rounded(), y: point.y.rounded() - previous.point.y.rounded())
        }
        let hit = Hit(point: point, window: window, number: button == nil ? 0 : serial, delta: delta)
        process = owner
        last = hit
        if e.kind == .mouseUp { clearPress() }
        return hit
    }
}

/// Builds CGEvents tagged with `Freefall.eventTag` and posts them.
public final class CGEventPoster: EventPoster {
    let source: CGEventSource?
    /// Last position we sent to each target, used for button events without coordinates.
    var lastPoint: [PostTarget: CGPoint] = [:]

    public init() {
        source = CGEventSource(stateID: .privateState)
        source?.userData = Freefall.eventTag
        // Let our events through right after real user input.
        source?.localEventsSuppressionInterval = 0
    }

    public static var canPost: Bool { CGPreflightPostEventAccess() }

    /// kCGMouseEventWindowUnderMousePointer(ThatCanHandleThisEvent).
    static let windowUnderPointer = CGEventField(rawValue: 91)!
    static let windowThatCanHandle = CGEventField(rawValue: 92)!

    public static func pidAt(_ point: CGPoint, excluding ownPID: pid_t) -> pid_t? {
        BackgroundWindow.pidAt(point, windows: BackgroundWindow.visible(), excluding: ownPID, own: OwnWindows.snapshot())
    }

    public static func windowID(pid: pid_t, at p: CGPoint) -> CGWindowID? {
        BackgroundWindow.visible().first(where: { $0.pid == pid && $0.bounds.contains(p) })?.id
    }

    private var background = BackgroundPointer()

    func tag(_ ev: CGEvent, flags: UInt64) {
        ev.setIntegerValueField(.eventSourceUserData, value: Freefall.eventTag)
        ev.flags = CGEventFlags(rawValue: flags)
    }

    func deliver(_ ev: CGEvent, _ target: PostTarget) {
        switch target {
        case .system: ev.post(tap: .cghidEventTap)
        case .process(let pid): ev.postToPid(pid)
        }
    }

    func mouseTypes(_ b: MouseButton) -> (down: CGEventType, up: CGEventType, drag: CGEventType, cg: CGMouseButton) {
        switch b {
        case .left: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        case .right: return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case .middle: return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        }
    }

    func currentPoint(_ target: PostTarget) -> CGPoint {
        if let p = lastPoint[target] { return p }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private var downStrokes: [String: KeyStroke] = [:]

    public func post(_ e: OSEvent, to target: PostTarget) throws {
        try post(e, to: target, lockedWindow: nil)
    }

    // 独立模式的目标窗口已由执行层检验，禁止重新命中前台窗口或读取系统鼠标。
    func post(_ e: OSEvent, to target: PostTarget, lockedWindow: CGWindowID?) throws {
        let point: CGPoint
        var window = lockedWindow
        var hit: BackgroundPointer.Hit?
        var next = background
        let ordinary = target != .system && lockedWindow == nil && e.usesPointer
        // 窗口已关闭、进程退出或事件构造失败时也要解除本地按下状态。
        defer { if ordinary && e.kind == .mouseUp { background.clearPress() } }
        if ordinary, case .process(let pid) = target {
            guard let id = ProcessIdentity.of(pid) else { throw BackgroundPointerError.changed }
            let route = try next.resolve(e, process: id, windows: BackgroundWindow.visible())
            guard ProcessIdentity.of(pid) == id else { throw BackgroundPointerError.changed }
            hit = route
            point = route.point
            window = route.window.id
        } else if let x = e.x, let y = e.y { point = CGPoint(x: x, y: y) }
        else if lockedWindow != nil { throw PostError.createFailed("independent_pointer_missing") }
        else { point = e.usesPointer ? currentPoint(target) : .zero }
        switch e.kind {
        case .sleep:
            if e.ms > 0 { usleep(useconds_t(e.ms) * 1000) }
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let t = mouseTypes(e.button)
            let type: CGEventType
            switch e.kind {
            case .mouseMove: type = .mouseMoved
            case .mouseDown: type = t.down
            case .mouseUp: type = t.up
            default: type = t.drag
            }
            guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: t.cg) else {
                throw PostError.createFailed(e.kind.rawValue)
            }
            if e.kind == .mouseDown || e.kind == .mouseUp {
                ev.setIntegerValueField(.mouseEventClickState, value: Int64(e.clickState))
            }
            if let hit {
                // 同一按下和抬起配对，拖动位移仅由虚拟坐标计算。
                if hit.number != 0 { ev.setIntegerValueField(.mouseEventNumber, value: hit.number) }
                ev.setIntegerValueField(.mouseEventButtonNumber, value: Int64(t.cg.rawValue))
                ev.setDoubleValueField(.mouseEventPressure, value: e.kind == .mouseDown || e.kind == .mouseDrag ? 1 : 0)
                if e.kind == .mouseMove || e.kind == .mouseDrag {
                    ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(hit.delta.x))
                    ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(hit.delta.y))
                }
            }
            if case .process = target, let wid = window {
                // Events posted to a process skip the window server's hit test;
                // without a window number AppKit cannot route the click.
                ev.setIntegerValueField(Self.windowUnderPointer, value: Int64(wid))
                ev.setIntegerValueField(Self.windowThatCanHandle, value: Int64(wid))
            }
            tag(ev, flags: e.flags)
            deliver(ev, target)
            lastPoint[target] = point
        case .keyDown, .keyUp:
            // Character keys follow the user's layout (AZERTY code 0 is "q").
            guard let key = e.key, let stroke = downStrokes[key] ?? KeyboardLayout.shared.resolveStroke(key),
                let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke.code), keyDown: e.kind == .keyDown)
            else { throw PostError.createFailed(e.kind.rawValue) }
            tag(ev, flags: e.flags | stroke.flags)
            deliver(ev, target)
            downStrokes[key] = e.kind == .keyDown ? stroke : nil
        case .unicode:
            let units = Array((e.text ?? "").utf16)
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else {
                    throw PostError.createFailed("unicode")
                }
                units.withUnsafeBufferPointer { ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
                tag(ev, flags: e.flags)
                deliver(ev, target)
            }
        case .scroll:
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(e.dy), wheel2: Int32(e.dx), wheel3: 0) else {
                throw PostError.createFailed("scroll")
            }
            ev.location = point
            if let wid = window {
                ev.setIntegerValueField(Self.windowUnderPointer, value: Int64(wid))
                ev.setIntegerValueField(Self.windowThatCanHandle, value: Int64(wid))
            }
            tag(ev, flags: e.flags)
            deliver(ev, target)
        }
        if hit != nil { background = next }
    }
}

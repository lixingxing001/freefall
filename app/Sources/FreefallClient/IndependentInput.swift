import CoreGraphics
import Foundation
import FreefallCore

/// 只使用被捕获进程的普通窗口。窗口可以被其他进程遮住，不可最小化或已关闭。
struct IndependentWindow: Equatable {
    let id: CGWindowID
    let bounds: CGRect

    static func visible(_ pid: pid_t) -> [IndependentWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id != 0,
                  let b = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"],
                  w > 0, h > 0 else { return nil }
            return IndependentWindow(id: id, bounds: CGRect(x: x, y: y, width: w, height: h))
        }
    }
}

enum IndependentError: String, Error {
    case lost = "independent_target_lost"
    case outside = "independent_outside_window"
    case changed = "independent_window_changed"
    case missing = "independent_pointer_missing"
    case refused = "independent_input_refused"
}

extension OSEvent {
    var usesPointer: Bool {
        switch kind {
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag, .scroll: return true
        default: return false
        }
    }
}

extension Executor {
    // 捕获进程、用户指定的进程、实际运行的进程三者必须完全一致。严禁按名称重新查找。
    var verifiedIndependentPID: pid_t? {
        guard let target = independentTarget, mode == .background || mode == .dryRun, target.pid > 0,
              target.pid != ownPID, boundTarget() == target, targetAlive(target) else { return nil }
        return target.pid
    }

    /// 先验证整个笔画再落笔，避免跨窗口拖动留下半个点击。坐标缺省时只使用本会话的虚拟指针。
    func independentPlan(_ events: [OSEvent], pid: pid_t) throws -> ([OSEvent], IndependentWindow?) {
        guard events.contains(where: { $0.usesPointer }) else { return (events, nil) }
        let windows = independentWindows(pid)
        var window = held.button != nil ? pointerWindow : nil
        var point = independentPointer
        var result = events
        for i in events.indices where events[i].usesPointer {
            let e = events[i]
            if let x = e.x, let y = e.y { point = CGPoint(x: x, y: y) }
            else {
                guard let point, let previous = pointerWindow else { throw IndependentError.missing }
                window = previous
                result[i].x = Double(point.x)
                result[i].y = Double(point.y)
            }
            guard let point, let hit = windows.first(where: { $0.bounds.contains(point) }) else {
                throw IndependentError.outside
            }
            if let window, window != hit { throw IndependentError.changed }
            window = hit
        }
        return (result, window)
    }

    // 每个事件都复核进程，按下后锁定窗口编号和边界。键盘事件也绝不投递到系统。
    func postIndependent(_ event: OSEvent, pid: pid_t, window: IndependentWindow?) throws {
        guard verifiedIndependentPID == pid else { throw IndependentError.lost }
        if event.usesPointer {
            guard let window, let x = event.x, let y = event.y,
                  independentWindows(pid).first(where: { $0.bounds.contains(CGPoint(x: x, y: y)) }) == window
            else { throw IndependentError.changed }
            if let cg = poster as? CGEventPoster {
                try cg.post(event, to: .process(pid), lockedWindow: window.id)
            } else {
                try poster.post(event, to: .process(pid))
            }
            pointerWindow = window
        } else {
            try poster.post(event, to: .process(pid))
        }
    }
}

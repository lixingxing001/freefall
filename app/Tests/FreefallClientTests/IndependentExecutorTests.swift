import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// 离线验证，模拟进程和窗口，不会移动真实鼠标。
@Suite struct IndependentExecutorTests {
    let bound = ProcessIdentity(pid: 987654, startSec: 100, startUsec: 1)
    let frame = Mapping(shotW: 400, shotH: 200,
                        display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 400, heightPt: 200, scale: 1))
    let first = IndependentWindow(id: 11, bounds: CGRect(x: 0, y: 0, width: 150, height: 200))
    let second = IndependentWindow(id: 22, bounds: CGRect(x: 200, y: 0, width: 200, height: 200))

    func setup() -> (Executor, RecordingPoster) {
        let poster = RecordingPoster()
        let e = Executor(mode: .background, targetApp: "Fixture", poster: poster)
        e.independentTarget = bound
        e.boundTarget = { bound }
        e.targetAlive = { $0 == bound }
        e.independentWindows = { pid in pid == bound.pid ? [first, second] : [] }
        e.pointerLocation = { (205, 95) }
        e.preferAX = false
        return (e, poster)
    }

    @Test func noPhysicalPointerAndNoGlobalFallback() {
        let (e, p) = setup()
        #expect(e.execute(.holdMouse(button: .left), mapping: frame).error == "independent_pointer_missing")
        #expect(p.log.isEmpty)
        #expect(e.execute(.move(x: 20, y: 25), mapping: frame).ok)
        #expect(e.execute(.holdMouse(button: .left), mapping: frame).ok)
        #expect(e.execute(.move(x: 65, y: 80), mapping: frame).ok)
        #expect(e.execute(.releaseMouse, mapping: frame).ok)
        #expect(p.log.map { $0.0.kind } == [.mouseMove, .mouseDown, .mouseDrag, .mouseUp])
        #expect(p.log.map { $0.0.x } == [20.5, 20.5, 65.5, 65.5])
        #expect(e.independentPointer == CGPoint(x: 65.5, y: 80.5))
        #expect(e.execute(.scroll(x: 120, y: 60, dx: 0, dy: 80), mapping: frame).ok)
        #expect(e.execute(.press(keys: ["a"]), mapping: frame).ok)
        #expect(e.execute(.type(text: "中文"), mapping: frame).ok)
        #expect(p.log.allSatisfy { $0.1 == .process(bound.pid) })
    }

    @Test func missingCaptureAndPidReuseFailClosed() {
        let (e, p) = setup()
        e.boundTarget = { nil }
        #expect(e.targetPID(at: nil) == nil)
        #expect(e.execute(.type(text: "拒绝"), mapping: frame).error == "independent_target_lost")
        e.boundTarget = { ProcessIdentity(pid: bound.pid, startSec: 100, startUsec: 2) }
        #expect(e.execute(.move(x: 20, y: 30), mapping: frame).error == "independent_target_lost")
        e.boundTarget = { bound }
        e.targetAlive = { _ in false }
        #expect(e.execute(.press(keys: ["a"]), mapping: frame).error == "independent_target_lost")
        #expect(p.log.isEmpty)
    }

    @Test func rejectsOffWindowBeforeMouseDown() {
        let (e, p) = setup()
        #expect(e.execute(.click(x: 165, y: 20, button: .left, count: 1), mapping: frame).error == "independent_outside_window")
        #expect(e.execute(.scroll(x: 165, y: 20, dx: 0, dy: 50), mapping: frame).error == "independent_outside_window")
        #expect(!e.execute(.drag(x1: 25, y1: 25, x2: 255, y2: 50), mapping: frame).ok)
        #expect(p.log.isEmpty)
        #expect(e.execute(.drag(x1: 25, y1: 25, x2: 65, y2: 50), mapping: frame).ok)
        #expect(e.held.isEmpty)
    }

    @Test func cannotDragIntoAnotherWindowOfSameOwner() {
        let (e, p) = setup()
        #expect(e.execute(.move(x: 15, y: 15), mapping: frame).ok)
        #expect(e.execute(.holdMouse(button: .left), mapping: frame).ok)
        #expect(e.execute(.move(x: 225, y: 55), mapping: frame).error == "independent_window_changed")
        #expect(e.held.isEmpty)
        #expect(p.log.last?.0.kind == .mouseUp)
        #expect(p.log.last?.0.x == 15.5)
        #expect(p.log.allSatisfy { $0.1 == .process(bound.pid) })
    }

    @Test func noReleaseToReusedPID() {
        let (e, p) = setup()
        #expect(e.execute(.move(x: 15, y: 15), mapping: frame).ok)
        #expect(e.execute(.holdMouse(button: .left), mapping: frame).ok)
        e.targetAlive = { _ in false }
        p.clear()
        _ = e.releaseAll()
        #expect(e.held.isEmpty && p.log.isEmpty)
    }

    @Test func forbidsEscapeFromTarget() {
        let (e, p) = setup()
        e.performOpen = { _, _ in Issue.record("不应启动外部应用"); return nil }
        #expect(e.execute(.open(target: "https://example.com"), mapping: nil).error == "independent_open_refused")
        #expect(e.execute(.open(target: "Finder"), mapping: nil).error == "independent_open_refused")
        #expect(e.copyPicture(nil).error == "independent_input_refused")
        #expect(!e.execute(.press(keys: ["cmd", "tab"]), mapping: frame).ok)
        e.mode = .drive
        #expect(!e.execute(.move(x: 10, y: 10), mapping: frame).ok)
        #expect(p.log.isEmpty)
    }
}

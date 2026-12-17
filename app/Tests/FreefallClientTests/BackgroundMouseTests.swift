import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// 全部测试使用记录器和合成的窗口快照，不向用户桌面发出鼠标事件。
@Suite struct BackgroundMouseTests {
    let target = ProcessIdentity(pid: 987654, startSec: 10, startUsec: 2)
    let window = StackedWindow(x: 0, y: 0, w: 400, h: 400, isTarget: true, windowID: 3)
    let click = Command.click(x: 10, y: 10, button: .left, count: 1)
    let drag = Command.drag(x1: 10, y1: 10, x2: 90, y2: 120)
    let frame = Mapping(shotW: 400, shotH: 400,
                        display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 400, heightPt: 400, scale: 1))

    final class Recorder: EventPoster {
        var log: [(OSEvent, PostTarget)] = []
        var didDrag: (() -> Void)?
        func post(_ event: OSEvent, to target: PostTarget) throws {
            log.append((event, target))
            if event.kind == .mouseDrag { didDrag?() }
        }
    }

    func setup() -> (BackgroundMouse, Executor, Recorder) {
        let p = Recorder()
        let e = Executor(mode: .background, poster: p)
        e.frontmostPID = { target.pid }
        e.targetAlive = { $0 == target }
        let m = BackgroundMouse(clock: e.clock, monitorReady: { true })
        m.now = { 10 }
        m.freeButtons = { true }
        m.stack = { _ in [window] }
        return (m, e, p)
    }

    func send(_ c: Command, _ m: BackgroundMouse, _ e: Executor, hasFrame: Bool = true) throws -> ExecOutcome? {
        var held = HeldState()
        let plan = try EventPlanner.plan(c, mapping: frame, held: &held)
        let observation = BackgroundMouse.Observation(process: target, windows: [window])
        return m.sendIfIdle(c, events: plan, executor: e, pid: target.pid, observed: hasFrame ? observation : nil,
                            cursor: CGPoint(x: 10.5, y: 10.5))
    }

    @Test func clickDragDoubleAndScrollUseSystemEventsWhenIdle() throws {
        let (m, e, p) = setup()
        for command in [click, drag, .double(x: 10, y: 10), .scroll(x: 10, y: 10, dx: 0, dy: 100)] {
            let out = try send(command, m, e)
            #expect(out?.ok == true && out?.via == "hid-events")
        }
        #expect(p.log.allSatisfy { $0.1 == .system })
        #expect(p.log.filter { $0.0.kind == .mouseDown }.count == 4)
        #expect(p.log.filter { $0.0.kind == .mouseUp }.count == 4)
        #expect(p.log.filter { $0.0.kind == .mouseDrag }.count == 8)
        #expect(p.log.last?.0.kind == .scroll)
    }

    @Test func taggedEventsAreIgnoredAndManualActivityGivesPriorityToUser() throws {
        let (m, e, p) = setup()
        let tap = UserInputTap(clock: e.clock)
        tap.onUserActivity = { m.yieldPointer() }
        tap.handle(ObservedInput(kind: .mouseMove, userData: Freefall.eventTag, time: 10))
        #expect(try send(click, m, e)?.ok == true)
        tap.handle(ObservedInput(kind: .mouseMove, time: 10))
        m.now = { 10.7 }
        #expect(try send(click, m, e) == nil)
        m.now = { 10.9 }
        #expect(try send(click, m, e)?.ok == true)
        tap.handle(ObservedInput(kind: .keyDown, keyCode: 2, time: 10.9))
        #expect(try send(click, m, e) == nil)
        #expect(p.log.count == 6)
    }

    @Test func noPointerForUnverifiedTargetsOrBusyHardware() throws {
        let (m, e, p) = setup()
        #expect(try send(click, m, e, hasFrame: false) == nil)
        e.frontmostPID = { 1 }
        #expect(try send(click, m, e) == nil)
        e.frontmostPID = { target.pid }
        e.targetAlive = { _ in false }
        #expect(try send(click, m, e) == nil)
        e.targetAlive = { _ in true }
        m.freeButtons = { false }
        #expect(try send(click, m, e) == nil)
        m.freeButtons = { true }
        m.monitorReady = { false }
        #expect(try send(click, m, e) == nil)
        m.monitorReady = { true }
        m.stack = { _ in [StackedWindow(x: 0, y: 0, w: 400, h: 400, isTarget: true, windowID: 4)] }
        #expect(try send(click, m, e) == nil)
        m.stack = { _ in [StackedWindow(x: 0, y: 0, w: 400, h: 400, isTarget: false), window] }
        #expect(try send(click, m, e) == nil)
        #expect(p.log.isEmpty)
    }

    @Test func interruptMidDragReleasesExactlyOnceWithoutReplay() throws {
        let (m, e, p) = setup()
        p.didDrag = { m.yieldPointer() }
        let out = try send(drag, m, e)
        #expect(out?.ok == false && out?.error == "background_mouse_interrupted")
        #expect(p.log.filter { $0.0.usesPointer }.map { $0.0.kind } == [.mouseMove, .mouseDown, .mouseDrag, .mouseUp])
        #expect(p.log.allSatisfy { $0.1 == .system })
        #expect(try send(click, m, e) == nil)
    }

    @Test func optInRequiresConsentAndARegularFullScreenSession() {
        var c = SessionConfig()
        c.mode = .background
        c.captureMode = .screen
        #expect(!c.permitsBackgroundMouse)
        c.backgroundMouse = true
        #expect(!c.permitsBackgroundMouse)
        c.driveConsent = true
        #expect(c.permitsBackgroundMouse)
        c.captureMode = .app
        #expect(!c.permitsBackgroundMouse)
        c.captureMode = .screen
        c.inputTap = false
        #expect(!c.permitsBackgroundMouse)
        c.inputTap = true
        c.independentTarget = target
        #expect(!c.permitsBackgroundMouse)
        c.independentTarget = nil
        for mode in InputMode.allCases {
            c.mode = mode
            #expect(c.permitsBackgroundMouse == (mode == .background))
            #expect(ClientSession(config: c).capabilities.contains("auto-progress.v1") == (mode == .background || mode == .drive))
        }
    }
}

extension BackgroundMouseTests {
    @Test func openMakesTargetVisibleOnlyWhenOptedInAndIdle() {
        let (m, e, _) = setup()
        var foreground: [Bool] = []
        e.performOpen = { _, active in foreground.append(active); return nil }
        e.resolveOpen = { _ in .app(path: "/tmp/Fixture.app") }
        e.runningPID = { _ in target.pid }
        #expect(e.execute(.open(target: "Fixture"), mapping: nil).ok)
        e.backgroundMouse = m
        #expect(e.execute(.open(target: "Fixture"), mapping: nil).ok)
        m.yieldPointer()
        #expect(e.execute(.open(target: "Fixture"), mapping: nil).ok)
        #expect(foreground == [false, true, false])
    }
}

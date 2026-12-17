import CoreGraphics
import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// 只使用合成的窗口列表和进程身份，不对桌面投递任何事件。
@Suite struct BackgroundPointerTests {
    let owner = ProcessIdentity(pid: 42, startSec: 100, startUsec: 1)
    let doc = BackgroundWindow(pid: 42, id: 10, bounds: CGRect(x: -300, y: 50, width: 300, height: 200))
    let menu = BackgroundWindow(pid: 42, id: 11, bounds: CGRect(x: -90, y: 60, width: 80, height: 80))
    let other = BackgroundWindow(pid: 43, id: 12, bounds: CGRect(x: -300, y: 50, width: 300, height: 200))
    let point = CGPoint(x: -45, y: 80)

    @Test func menuAndFloatingPanelWinOverDocumentButInvisibleRowsDoNot() {
        func row(_ id: Int, _ layer: Int, alpha: Double = 1, visible: Bool = true) -> [String: Any] {
            [kCGWindowOwnerPID as String: 42, kCGWindowNumber as String: id, kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: alpha, kCGWindowIsOnscreen as String: visible,
             kCGWindowBounds as String: ["X": CGFloat(-100), "Y": CGFloat(20), "Width": CGFloat(100), "Height": CGFloat(200)]]
        }
        let windows = BackgroundWindow.parse([row(1, 0, alpha: 0), row(2, 0, visible: false), row(3, -1),
                                              row(4, Int(CGWindowLevelForKey(.overlayWindow))),
                                              row(5, Int(CGWindowLevelForKey(.popUpMenuWindow))), row(6, 3), row(7, 0)])
        #expect(windows.map(\.id) == [5, 6, 7])
        #expect(BackgroundWindow.pidAt(point, windows: windows, excluding: 99, own: ([], [])) == owner.pid)
    }

    @Test func selfWindowsBlockClicksExceptExplicitlyTransparentParts() {
        let own = BackgroundWindow(pid: 99, id: 55, bounds: doc.bounds)
        let rows = [own, menu, other, doc]
        #expect(BackgroundWindow.pidAt(point, windows: rows, excluding: 99, own: ([], [])) == nil)
        #expect(BackgroundWindow.pidAt(point, windows: rows, excluding: 99, own: ([55], [])) == owner.pid)
        #expect(BackgroundWindow.pidAt(point, windows: rows, excluding: 99, own: ([55], [menu.bounds])) == nil)
        #expect(BackgroundWindow.pidAt(.zero, windows: rows, excluding: 99, own: ([55], [])) == nil)
    }

    @Test func strictHitTestingAndVirtualCoordinates() throws {
        var pointer = BackgroundPointer()
        #expect(throws: BackgroundPointerError.missing) {
            try pointer.resolve(OSEvent(.mouseDown), process: owner, windows: [doc])
        }
        #expect(throws: BackgroundPointerError.noWindow) {
            try pointer.resolve(OSEvent(.mouseMove, x: 20, y: 70), process: owner, windows: [doc])
        }
        let move = try pointer.resolve(OSEvent(.mouseMove, x: -45, y: 80), process: owner, windows: [other, menu, doc])
        #expect(move.window == menu)
        let wheel = try pointer.resolve(OSEvent(.scroll, x: -45, y: 80, dy: 4), process: owner, windows: [menu, doc])
        #expect(wheel.window == menu)
        let down = try pointer.resolve(OSEvent(.mouseDown), process: owner, windows: [menu, doc])
        let up = try pointer.resolve(OSEvent(.mouseUp), process: owner, windows: [menu, doc])
        #expect(down.point == point && up.point == point && down.number == up.number)
    }

    @Test func locksStrokeToOriginalWindowEvenWhenMenuAppears() throws {
        var pointer = BackgroundPointer()
        let down = try pointer.resolve(OSEvent(.mouseDown, x: -55, y: 90), process: owner, windows: [doc])
        let drag = try pointer.resolve(OSEvent(.mouseDrag, x: -45, y: 80), process: owner, windows: [menu, doc])
        let up = try pointer.resolve(OSEvent(.mouseUp), process: owner, windows: [menu, doc])
        #expect(drag.window == doc && up.window == doc)
        #expect(drag.delta == CGPoint(x: 10, y: -10))
        #expect(down.number > 0 && down.number == drag.number && up.number == down.number)
        #expect(up.point == point)
        #expect(throws: BackgroundPointerError.changed) {
            try pointer.resolve(OSEvent(.mouseUp), process: owner, windows: [menu, doc])
        }
        _ = try pointer.resolve(OSEvent(.mouseMove, x: -45, y: 80), process: owner, windows: [menu, doc])
        let another = try pointer.resolve(OSEvent(.mouseDown, button: .right), process: owner, windows: [menu, doc])
        #expect(another.window == menu && another.number != down.number)
    }

    @Test func noCrossWindowPostingAfterMoveCloseOrProcessReuse() throws {
        var pointer = BackgroundPointer()
        _ = try pointer.resolve(OSEvent(.mouseMove, x: -45, y: 80), process: owner, windows: [doc])
        #expect(throws: BackgroundPointerError.changed) {
            try pointer.resolve(OSEvent(.mouseDown), process: owner, windows: [menu, doc])
        }
        _ = try pointer.resolve(OSEvent(.mouseDown), process: owner, windows: [doc])
        let drag = OSEvent(.mouseDrag, x: -35, y: 85)
        let reused = ProcessIdentity(pid: owner.pid, startSec: 101, startUsec: 1)
        let moved = BackgroundWindow(pid: doc.pid, id: doc.id, bounds: doc.bounds.offsetBy(dx: 20, dy: 0))
        #expect(throws: BackgroundPointerError.changed) { try pointer.resolve(drag, process: owner, windows: [menu]) }
        #expect(throws: BackgroundPointerError.changed) { try pointer.resolve(drag, process: owner, windows: [moved]) }
        #expect(throws: BackgroundPointerError.changed) { try pointer.resolve(drag, process: reused, windows: [doc]) }
        #expect(throws: BackgroundPointerError.changed) {
            try pointer.resolve(OSEvent(.mouseDrag, x: 1, y: 80), process: owner, windows: [doc])
        }
        pointer.clearPress()
        #expect(throws: BackgroundPointerError.changed) { try pointer.resolve(drag, process: owner, windows: [doc]) }
    }
}

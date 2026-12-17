import Foundation
import Testing
@testable import FreefallCore
@testable import FreefallClient
@testable import FreefallApp

@MainActor
struct IndependentModeTests {
    let pin = ProcessIdentity(pid: 741, startSec: 40, startUsec: 1)

    private func state() -> AppState {
        let app = onboardingState()
        app.tasks = []
        app.quietSessions = true
        app.recordReadiness = { _ in }
        app.resolvePID = { $0 == "Target" ? pin.pid : nil }
        app.identifyProcess = { $0 == pin.pid ? pin : nil }
        return app
    }

    @Test func restoresPreviousPrivacyAndNeverBindsByNameAfterRestart() {
        let app = state()
        app.captureMode = .app
        app.privateApp = "Other"
        app.selectIndependent("Target")
        #expect(app.independentReady && app.independentTarget == pin)
        #expect(app.sharedApp == "Target" && app.captureMode == .app && app.mode == .background)
        #expect(app.defaults.string(forKey: "privateApp") == "Other")
        let next = AppState(store: app.defaults)
        #expect(next.independent && next.independentApp.isEmpty && !next.independentReady)
        #expect(next.captureMode == .app)
        app.selectRegular(.guide)
        #expect(!app.independent && app.independentTarget == nil)
        #expect(app.captureMode == .app && app.sharedApp == "Other" && app.mode == .guide)
    }

    @Test func cannotStartWithMissingOrReplacedTarget() {
        let app = state()
        app.selectIndependent("")
        app.ensureBrain = { _, _ in Issue.record("无目标时启动了服务") }
        app.ask("测试请求")
        app.startListening()
        app.setLive(true)
        #expect(!app.requestPending && app.pendingText.isEmpty && !app.live && !app.listening)
        app.selectIndependent("Target")
        app.identifyProcess = { ProcessIdentity(pid: $0, startSec: 50, startUsec: 7) }
        app.ask("测试请求")
        #expect(!app.independentReady && app.pendingText.isEmpty && app.session == nil)
    }

    @Test func hidingDoesNotStopAndStopDropsRequestsBeforeFirstFrame() {
        let app = state()
        app.selectIndependent("Target")
        let client = ClientSession(config: SessionConfig())
        app.session = client
        app.wire(client)
        app.status = .connected
        var shown = true
        app.didSubmit = { shown = false }
        app.ask("检查当前窗口")
        #expect(!shown && app.requestPending && app.pendingText.count == 1)
        #expect(app.session === client && !client.stopped)
        app.selectRegular(.background)
        #expect(app.independent)
        app.stop()
        #expect(app.pendingText.isEmpty && !app.requestPending && client.stopped)
        client.events.frame(CapturedFrame(jpeg: Data(), seq: 1, ts: 0, width: 10, height: 10,
            display: DisplayGeometry(id: 2, x: 0, y: 0, widthPt: 10, heightPt: 10, scale: 1), windows: 1))
        #expect(client.stopped && app.pendingText.isEmpty && !app.canContinue)
    }

    @Test func staleAnswerCannotCrossTargetsAndTargetLossNeverReconnects() {
        let app = state()
        let old = ClientSession(config: SessionConfig())
        app.session = old
        app.wire(old)
        app.selectIndependent("Target")
        old.events.say("早先的答复")
        #expect(app.answer == nil)
        let current = ClientSession(config: SessionConfig())
        app.session = current
        app.status = .connected
        app.wire(current)
        current.events.disconnected("independent_target_lost")
        #expect(!app.independentReady && app.independent && app.reconnectAttempt == 0)
        #expect(app.independentTarget == nil)
    }

    @Test func noBlindContinueOrHistoryReplay() {
        let app = state()
        app.selectIndependent("Target")
        app.ask("继续")
        #expect(!app.requestPending && app.pendingText.isEmpty && app.answerIsProblem)
        app.ask("跨会话内容", replay: true)
        #expect(!app.requestPending && app.pendingText.isEmpty)
        #expect(AppState.turnLimit("Stopped after 6 turns without finishing") == 6)
        #expect(AppState.turnLimit("Stopped after 18 turns without finishing") == 18)
        #expect(AppState.turnLimit("Task stopped: command failed or denied") == nil)
    }
}

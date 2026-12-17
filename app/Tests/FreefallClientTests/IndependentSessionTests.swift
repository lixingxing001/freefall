import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// 使用模拟进程、输入和帧。测试不连接服务器，不启动屏幕录制，不发送系统事件。
@MainActor
@Suite struct IndependentSessionTests {
    let target = ProcessIdentity(pid: 987654, startSec: 10, startUsec: 20)
    let mapping = Mapping(shotW: 800, shotH: 400,
                          display: DisplayGeometry(id: 1, x: -600, y: 20, widthPt: 400, heightPt: 200, scale: 2))

    func config(_ mode: InputMode = .background) -> SessionConfig {
        var c = SessionConfig()
        c.mode = mode
        c.captureMode = .app
        c.targetApp = "Fixture"
        c.independentTarget = target
        c.interruptOnUserInput = true
        c.inputTap = false
        return c
    }

    func session(bound: Bool = true) -> ClientSession {
        let s = ClientSession(config: config())
        s.executor.targetAlive = { [target] in $0 == target }
        s.capturer = s.newCapturer()
        if bound { s.capturer?.bound = target }
        s.latest = mapping
        s.readingFocus = true
        return s
    }

    @Test func isolationAndBackgroundNegotiateSeparateCapabilities() {
        for mode in InputMode.allCases {
            var c = SessionConfig()
            c.mode = mode
            let capabilities = ClientSession(config: c).capabilities
            #expect(capabilities.contains("extended-background.v1") == (mode == .background))
            #expect(!capabilities.contains("independent.v1"))
        }
        for mode in [InputMode.background, .dryRun] {
            var c = config(mode)
            c.capture.includeOwnWindows = true
            c.capture.cropToTarget = false
            c.capture.targetApp = "Wrong"
            let s = ClientSession(config: c)
            let capture = s.newCapturer()
            #expect(s.capabilities.contains("independent.v1"))
            #expect(!s.capabilities.contains("extended-background.v1"))
            #expect(capture.independentTarget == target && s.executor.independentTarget == target)
            #expect(capture.options.guardsFrames && capture.options.targetApp == "Fixture")
            #expect(!capture.options.includeOwnWindows && capture.options.cropToTarget)
            #expect(!capture.configuration(for: mapping.display).showsCursor)
            s.watchTargetApp()
            #expect(s.appObservers.isEmpty)
        }
    }

    @Test func refusesUnsafeSessionsBeforeConnecting() {
        var screen = config()
        screen.captureMode = .screen
        var disabled = config()
        disabled.captureEnabled = false
        disabled.blankFrames = true
        var missing = config()
        missing.targetApp = nil
        var own = config()
        own.independentTarget = ProcessIdentity(pid: ProcessInfo.processInfo.processIdentifier, startSec: 1, startUsec: 1)
        for c in [screen, disabled, missing, own, config(.drive), config(.guide)] {
            let s = ClientSession(config: c)
            var why: String?
            s.events.disconnected = { why = $0 }
            s.start()
            #expect(why == "independent_input_refused")
            #expect(s.stopped && s.connection.task == nil && s.tap == nil)
        }
        let s = ClientSession(config: config())
        s.executor.targetAlive = { _ in false }
        var why: String?
        s.events.disconnected = { why = $0 }
        s.start()
        #expect(why == "independent_target_lost")
        #expect(s.stopped && s.connection.task == nil)
    }

    @Test func independentPreviewUsesOnlyTheRecorder() throws {
        let s = ClientSession(config: config(.dryRun))
        s.executor.targetAlive = { [target] in $0 == target }
        s.capturer = s.newCapturer()
        s.capturer?.bound = target
        #expect(s.independentReady)
        let preview = try #require(s.backend(for: WireCommand(cmdID: "1", line: "move 50 40", mode: "dry-run")))
        #expect(preview === s.simulation)
        #expect(s.backend(for: WireCommand(cmdID: "2", line: "move 50 40", mode: "background")) == nil)
        let recorder = try #require(preview.poster as? RecordingPoster)
        preview.independentWindows = { _ in [IndependentWindow(id: 21, bounds: CGRect(x: -600, y: 20, width: 400, height: 200))] }
        preview.writeClipboard = { _ in Issue.record("预演不能改写剪贴板"); return false }
        preview.performOpen = { _, _ in Issue.record("预演不能打开其他应用"); return nil }
        #expect(preview.execute(.move(x: 50, y: 40), mapping: mapping).ok)
        #expect(preview.execute(.holdMouse(button: .left), mapping: mapping).ok)
        #expect(s.sessionPointer == preview.independentPointer)
        #expect(!preview.execute(.open(target: "https://example.com"), mapping: nil).ok)
        #expect(!preview.copyPicture(Data([0x89, 0x50, 0x4E, 0x47])).ok)
        s.userStop()
        #expect(preview.held.isEmpty && preview.postedCount == 0)
        #expect(recorder.log.count == 2)
        #expect(recorder.log.allSatisfy { $0.1 == .process(target.pid) })
    }

    @Test func noCaptureBindingMeansNoFallback() {
        let s = session(bound: false)
        #expect(!s.independentReady)
        #expect(s.backend(for: WireCommand(cmdID: "1", line: "click 10 10", mode: "background")) == nil)
        s.publishState(force: true)
        s.answerAX(AXQuery(query_id: "q", app: "Other"))
        s.refreshElements(seq: 1, mapping: mapping)
        s.startBlankFrames()
        s.capturer?.send(Data([0]), width: 800, height: 400, changed: nil, area: mapping.display, windows: 1)
        #expect(!s.readingElements && s.lastState == nil && s.blankTimer == nil)
        #expect(s.connection.sentEvents == 0 && s.capturer?.framesSent == 0)
        #expect(!s.stopped)
    }

    @Test func stateAndVoiceUseOnlyTheVirtualPointer() throws {
        let s = session()
        var messages: [Envelope] = []
        s.connection.sentTap = { messages.append($0) }
        s.publishState()
        let first = try #require(messages.first).payload(ClientState.self)
        #expect(first.pointer == ClientState.Point(x: -400, y: 120))
        #expect(first.frontmost_app == nil && first.frontmost_bundle == nil)
        s.executor.lastPoint = CGPoint(x: -510, y: 86)
        s.publishState()
        let next = try #require(messages.last).payload(ClientState.self)
        #expect(next.pointer == ClientState.Point(x: -510, y: 86))
        s.endAudio()
        let audio = try #require(messages.last)
        #expect(audio.type == EventType.inputAudioEnd)
        #expect(try audio.payload([String: ClientState.Point].self)["pointer"] == next.pointer)
    }

    @Test func pidReuseOrExitEndsSessionWithoutRebinding() {
        for reused in [false, true] {
            let s = session()
            #expect(s.independentReady)
            var reasons: [String] = []
            s.events.disconnected = { reasons.append($0) }
            if reused { s.capturer?.bound = ProcessIdentity(pid: target.pid, startSec: 11, startUsec: 20) }
            else { s.executor.targetAlive = { _ in false } }
            s.publishState()
            s.resumeInput()
            s.publishState()
            #expect(s.stopped && !s.independentReady)
            #expect(s.connection.sentEvents == 0)
            #expect(reasons == ["independent_target_lost"])
        }
    }

    @Test func movementAndTypingDoNotInterruptButDoubleEscapeStops() {
        for mode in [InputMode.background, .dryRun] {
            for label in ["Thinking", "Working"] {
                let s = ClientSession(config: config(mode))
                let tap = UserInputTap(clock: s.clock)
                tap.agentBusy = { s.acceptsTakeover }
                tap.onDecision = { d, _ in s.userInput(d) }
                s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string(label)]))
                #expect(!s.acceptsTakeover)
                for i in 0..<120 {
                    let move = ObservedInput(kind: .mouseMove, time: Double(i) / 120, x: Double(i) * 12, y: 150)
                    #expect(tap.handle(move) == .ignore)
                }
                #expect(tap.handle(ObservedInput(kind: .keyDown, keyCode: 12, time: 1.1)) == .ignore)
                #expect(tap.handle(ObservedInput(kind: .mouseDown, time: 1.2)) == .ignore)
                #expect(tap.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: 2)) == .ignore)
                #expect(!s.stopped && s.connection.sentEvents == 0)
                #expect(tap.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: 2.2)) == .killAll)
                #expect(s.stopped && s.connection.sentEvents == 1)
            }
        }
    }
}

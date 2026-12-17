import Testing
import FreefallCore
@testable import FreefallApp

@MainActor
struct BackgroundMousePreferenceTests {
    @Test func revokingConsentClearsPreferenceAndPrivateScopeNeverUsesSystemMouse() {
        let state = onboardingState()
        state.mode = .background
        state.driveConsent = true
        #expect(!state.backgroundMouseEnabled)
        state.backgroundMouse = true
        #expect(state.backgroundMouseEnabled)
        state.captureMode = .app
        #expect(!state.backgroundMouseEnabled)
        state.captureMode = .screen
        #expect(state.backgroundMouseEnabled)
        state.driveConsent = false
        #expect(!state.backgroundMouse && !state.backgroundMouseEnabled)
        state.driveConsent = true
        #expect(!state.backgroundMouseEnabled)
    }
}

extension BackgroundMousePreferenceTests {
    @Test func failureMessagesDescribeActionAndAvoidEchoingUntrustedDetails() {
        let prefix = "Task stopped: command failed or denied: "
        #expect(AppState.commandFailure(prefix + "confirmation_missing:press")?.short == "按键未获确认")
        #expect(AppState.stopExplanation(prefix + "safety_block:type")?.contains("安全检查") == true)
        #expect(AppState.stopExplanation(prefix + "no_ack:click")?.contains("重复操作") == true)
        #expect(AppState.stopExplanation(prefix + "input_failed:open")?.contains("打开目标") == true)
        #expect(AppState.stopExplanation(prefix + "input_failed:private_url")?.contains("private_url") == false)
        #expect(AppState.commandFailure("Task exceeded its time limit") == nil)
        let app = onboardingState()
        #expect(app.countdown == 30 && app.confirmRisky)
        app.countdown = 90
        #expect(app.countdown == 45)
    }
}

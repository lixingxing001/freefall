import Foundation
import FreefallCore
import FreefallClient
import Testing
@testable import FreefallApp

@Suite struct SessionCleanupTests {
    @Test func recoveryIsIdempotent() {
        var records: [TaskRecord] = []
        let start = Date(timeIntervalSince1970: 100)
        for state in ["done", "stopped", "active", "queued"] {
            TaskBook.update(TaskUpdated(taskID: state, state: state, title: "测试"), session: "old",
                            mode: "drive", in: &records, now: start)
        }
        let before = records
        let end = start.addingTimeInterval(5)
        #expect(TaskBook.settle(&records, now: end))
        #expect(records.count == 4)
        #expect(records.suffix(2) == before.suffix(2))
        #expect(records.prefix(2).allSatisfy { $0.state == "stopped" && $0.ended == end })
        #expect(!TaskBook.settle(&records))
        #expect(TaskBook.activeIndex(session: "old", in: records) == nil)
    }

    @MainActor @Test func staleCallbacksCannotReviveOldTask() {
        let app = onboardingState()
        let old = ClientSession(config: SessionConfig())
        app.tasks = []
        app.session = old
        app.wire(old)
        app.brainSession = "old"
        app.session = ClientSession(config: SessionConfig())
        app.brainSession = "new"
        old.events.task(TaskUpdated(taskID: "1", state: "active", title: "旧任务"))
        old.events.onHalt(.mouseMove)
        #expect(app.tasks.isEmpty)
        #expect(app.interruption == nil)
        TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "上一会话"), session: "old", mode: "drive", in: &app.tasks)
        #expect(app.current == nil)
        TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "本次会话"), session: "new", mode: "drive", in: &app.tasks)
        #expect(app.current?.title == "本次会话")
    }

    @Test func chineseStepsDoNotExposeTypedContent() {
        let step = Step(id: "a", line: "type \"abc\"", text: "Typed", status: .done)
        #expect(step.chineseAction == "输入文字")
    }
}

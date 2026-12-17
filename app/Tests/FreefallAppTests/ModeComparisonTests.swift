import AppKit
import SwiftUI
import Testing
import FreefallCore
@testable import FreefallApp

@MainActor
struct ModeComparisonTests {
    @Test func showsAllFiveModesAndDoesNotMergeIndependentWithBackground() {
        let entries = ModeComparison.entries
        #expect(entries.map(\.title) == ["模拟", "后台", "独立", "接管", "引导"])
        #expect(entries.compactMap(\.mode) == InputMode.allCases)
        #expect(Set(entries.map(\.id)).count == 5)
        #expect(entries.allSatisfy { !$0.detail.isEmpty && !$0.example.isEmpty })
        #expect(entries[1].detail.contains("跨应用") && entries[2].detail.contains("选定"))
        #expect(entries[3].detail.contains("暂停"))
    }

    @Test func compactHeightDoesNotGrowWithStepsAndLongRepliesStayBounded() {
        _ = NSApplication.shared
        let app = onboardingState()
        app.tasks = []
        app.brainSession = "layout"
        let view = CompactBar(state: app, openSettings: {}, openHistory: {}, openFull: {}, hide: {})
        let box = NSHostingController(rootView: view)
        func measure() -> CGSize {
            box.view.layoutSubtreeIfNeeded()
            return box.sizeThatFits(in: CGSize(width: CompactBar.width, height: 1100))
        }
        let idle = measure()
        #expect(idle.width == 408 && idle.height < 135)
        let steps = (1...60).map { Step(id: String($0), line: "click 30 40", text: "点击", status: .done) }
        app.tasks = [TaskRecord(id: "1", run: "layout/1", title: "检查进度", state: "active",
                                started: Date(), mode: "background", steps: steps)]
        #expect(measure().height == idle.height)
        app.showAnswer(String(repeating: "多行回复内容\n", count: 100))
        let reply = measure()
        #expect(reply.height > idle.height && reply.height <= idle.height + 225)
        app.answer = nil
        #expect(measure() == idle)
    }
}

extension ModeComparisonTests {
    @Test func composingChineseDoesNotSubmitBeforeCandidateIsCommitted() {
        _ = NSApplication.shared
        let app = onboardingState()
        let field = CompactTextInput.Field()
        var submitted: [String] = []
        field.input = CompactTextInput(text: Binding(get: { app.draft }, set: { app.draft = $0 }),
                                       editing: .constant(false), placeholder: "") {
            submitted.append(app.draft)
        }
        let editor = NSTextView()
        let enter = #selector(NSResponder.insertNewline(_:))
        editor.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        #expect(editor.hasMarkedText())
        #expect(!field.control(field, textView: editor, doCommandBy: enter))
        #expect(submitted.isEmpty)
        editor.unmarkText()
        editor.string = "写一首诗"
        #expect(field.control(field, textView: editor, doCommandBy: enter))
        #expect(submitted == ["写一首诗"])
    }
}

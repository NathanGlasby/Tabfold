import Foundation
import TabfoldCore
import Testing
@testable import Tabfold

@MainActor @Suite("Tab tools")
struct TabToolsTests {
    @Test func separateDemoBundleAlwaysChoosesSampleTabs() {
        for arguments in [["Tabfold"], ["Tabfold", "--show"], ["Tabfold", "--diagnose"], ["Tabfold", "--enable-login"]] {
            #expect(TabfoldDelegate.usesSamples(bundleID: "app.tabfold.macos.demo", arguments: arguments))
            #expect(!TabfoldDelegate.usesSamples(bundleID: "app.tabfold.macos", arguments: arguments))
        }
        #expect(TabfoldDelegate.usesSamples(bundleID: nil, arguments: ["Tabfold", "--demo"]))
    }

    private func settle(_ runtime: Runtime) async {
        while let task = runtime.task { await task.value }
    }

    @Test func aQueuedPreviewAppearsOnceAndUndoWorks() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        var opened = [Pane]()
        runtime.showWindow = { opened.append($0) }
        let count = runtime.organizer.memory.attempts.count
        await sample.browser.readSlowly(.milliseconds(25))
        runtime.refresh()
        runtime.choose(.preview)
        runtime.choose(.preview)
        await settle(runtime)
        let draft = try #require(runtime.organizer.draft)
        #expect(opened == [.overview])
        #expect(!runtime.canUndo && !runtime.canOrganize && !runtime.canFind)
        #expect(runtime.organizer.memory.attempts.count == count + 1)
        runtime.tick()
        #expect(runtime.task == nil)
        var selection = draft.selection
        selection.names[0] = "Weekend loaves"
        runtime.apply(selection)
        runtime.apply(selection)
        await settle(runtime)
        #expect(runtime.organizer.memory.attempts.count == count + 1)
        #expect(await sample.browser.space.groups.last?.name == "Weekend loaves")
        #expect(runtime.canUndoLatest)
        runtime.undo()
        await settle(runtime)
        #expect(await sample.browser.space.groups.last?.name == "Guitar practice")
    }

    @Test func choosingLocalToolsWithoutCodex() async throws {
        let sample = Sample(codex: false), runtime = sample.runtime
        defer { runtime.stop() }
        await sample.play(.setup)
        #expect(runtime.missing == .codex)
        #expect(runtime.canPick && runtime.canFind)
        runtime.choose(.pick, startingWith: "b")
        await settle(runtime)
        #expect(runtime.organizer.draft?.picking == true)
        #expect(runtime.firstPick == "b")
        runtime.organizer.cancelDraft()
        runtime.edit { $0.method = .rules }
        #expect(runtime.missing == nil)
        #expect(PrivacyView.summary(runtime.organizer.memory.settings).contains("No model"))
        runtime.edit { $0.method = .apple }
        #expect(runtime.missing == nil)
        #expect(PrivacyView.summary(runtime.organizer.memory.settings).contains("won’t contact ChatGPT"))
        runtime.edit { $0.method = .chatGPT }
        #expect(runtime.missing == .codex)
    }

    @Test func searchSwitchesUsingOnlyLiveResults() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        runtime.find()
        #expect(runtime.finding && !runtime.canOrganize)
        let index = try await runtime.organizer.searchIndex()
        let result = index.results("breadtime", in: .allWindows)
        try #require(result.map(\.id) == ["e", "f"])
        #expect(await runtime.switchTo(result[1]))
        #expect(await sample.browser.space.active == "f")
        #expect(!runtime.finding)
    }

    @Test func aDismissedSearchCannotFocusATabOrCloseANewSearch() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        runtime.find()
        let index = try await runtime.organizer.searchIndex()
        let result = try #require(index.results("breadtime").last)
        let original = await sample.browser.space.active
        await sample.browser.duringNextRead {
            runtime.finding = false
            runtime.find()
        }
        #expect(await !runtime.switchTo(result))
        #expect(runtime.finding)
        #expect(await sample.browser.space.active == original)
        runtime.edit { $0.excluded.append("breadtime.example") }
        #expect(!runtime.finding)
    }

    @Test func privateSheetsCloseWhenTheSessionOrBrowserGoesAway() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        runtime.find()
        try #require(runtime.finding)
        sample.place.awake = false
        sample.place.attended = false
        runtime.tick()
        #expect(!runtime.finding)
        sample.place.awake = true
        sample.place.attended = true
        runtime.choose(.pick)
        await settle(runtime)
        try #require(runtime.organizer.draft != nil)
        sample.place.running = false
        runtime.tick()
        #expect(runtime.organizer.draft == nil)
    }

    @Test func pauseUntilTomorrowUsesTheNextCalendarDayAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (month, day) in [(3, 7), (10, 31)] {
            let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 23)))
            let tomorrow = try #require(PauseControl.tomorrow(from: evening, calendar: calendar))
            #expect(calendar.component(.hour, from: tomorrow) == 8)
            #expect(calendar.component(.minute, from: tomorrow) == 0)
            #expect(calendar.dateComponents([.day], from: calendar.startOfDay(for: evening), to: tomorrow).day == 1)
        }
    }

    @Test func aTimedPauseCanBeResumedEarly() async {
        let runtime = await Sample.scene(.news).runtime
        defer { runtime.stop() }
        runtime.pause(until: Date().addingTimeInterval(900))
        #expect(runtime.status.detail.contains("Resumes"))
        #expect(runtime.canOrganize)
        runtime.toggle()
        #expect(runtime.organizer.memory.settings.enabled)
        #expect(runtime.organizer.memory.settings.resumeAt == nil)
    }
}

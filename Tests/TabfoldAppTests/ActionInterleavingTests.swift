import Foundation
import TabfoldCore
import Testing
@testable import Tabfold

@MainActor @Suite("Actions during browser and model replies", .timeLimit(.minutes(1)))
struct ActionInterleavingTests {
    private static let baking: [SampleModel.Topic] = [
        ("Baking", .food, ["Sourdough starter, day five", "Proofing times by temperature"])
    ]

    private func settle(_ runtime: Runtime) async {
        while let task = runtime.task { await task.value }
    }

    enum Interruption: CaseIterable { case closeWindow, lockAndWake, restartBrowser }

    @Test(arguments: Interruption.allCases)
    func aLatePreviewCannotReopenTheWindow(_ interruption: Interruption) async {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        var opened = [Pane](), answers = 0
        runtime.showWindow = { opened.append($0) }
        runtime.onAnswer = { answers += 1 }
        await sample.luna.know(Self.baking) { [weak runtime, place = sample.place] in
            guard let runtime else { return }
            switch interruption {
            case .closeWindow:
                runtime.windowWillClose()
            case .lockAndWake:
                place.awake = false
                place.attended = false
                runtime.tick()
                place.awake = true
                place.attended = true
                runtime.tick()
            case .restartBrowser:
                place.running = false
                runtime.tick()
                place.running = true
                runtime.tick()
            }
        }
        runtime.choose(.preview)
        await settle(runtime)
        #expect(runtime.organizer.memory.attempts.count == attempts + 1)
        #expect(opened.isEmpty && answers == 0)
        #expect(runtime.organizer.draft?.id == nil)
        #expect(runtime.canPick && runtime.canFind)
        #expect(await sample.browser.space == original)
    }

    @Test func closingTheWindowDropsAPickQueuedBehindRefresh() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        var opened = [Pane]()
        runtime.showWindow = { opened.append($0) }
        await sample.browser.duringNextRead {
            runtime.choose(.pick, startingWith: "e")
            runtime.windowWillClose()
        }
        runtime.refresh()
        await settle(runtime)
        #expect(opened.isEmpty)
        try #require(runtime.organizer.draft?.id == nil)
        runtime.choose(.pick, startingWith: "f")
        await settle(runtime)
        #expect(opened == [.overview])
        #expect(runtime.organizer.draft?.picking == true && runtime.firstPick == "f")
    }

    @Test func closingTheWindowStillLetsOrganizeNowFinish() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        await sample.luna.know(Self.baking) { [weak runtime] in runtime?.windowWillClose() }
        runtime.organize()
        await settle(runtime)
        let group = try #require(await sample.browser.space.groups.last)
        #expect(group.name == "Baking" && group.members == ["e", "f"])
        #expect(runtime.canUndoLatest)
        runtime.undo()
        await settle(runtime)
        #expect(await sample.browser.space == original)
    }

    @Test func quittingDropsRequestsBehindTheCurrentRead() async {
        let sample = await Sample.withBread(), runtime = sample.runtime
        let original = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        await sample.browser.duringNextRead {
            runtime.organize()
            runtime.choose(.pick)
            runtime.stop()
        }
        runtime.refresh()
        await settle(runtime)
        #expect(runtime.organizer.memory.attempts.count == attempts)
        #expect(runtime.organizer.draft == nil && !runtime.byHand)
        #expect(await sample.browser.space == original)
    }

    enum RowChange: CaseIterable { case newSite, sameSite, window, profile, titleOnly }

    @Test(arguments: RowChange.allCases, [true, false])
    func aContextMenuPickFollowsTheDisplayedPage(_ change: RowChange, queued: Bool) async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let shown = try #require(runtime.organizer.space)
        let row = try #require(shown.tabs.first { $0.id == "e" })
        // The context menu can stay open while a refresh replaces the sidebar.
        await sample.browser.change { space in
            guard let index = space.tabs.firstIndex(where: { $0.id == row.id }) else { return }
            switch change {
            case .newSite:
                space.tabs[index].site = "other.example"
                space.tabs[index].identity = "another page"
            case .sameSite: space.tabs[index].identity = "another page on the same site"
            case .window: space.window = "other window"
            case .profile: space.profile = "other profile"
            case .titleOnly: space.tabs[index].title = "New title on the same page"
            }
        }
        runtime.refresh()
        if !queued { await settle(runtime) }
        runtime.choose(.pick, startingWith: row.id, in: shown)
        await settle(runtime)
        let draft = try #require(runtime.organizer.draft)
        #expect(draft.picking && draft.sections.first?.tabs.contains(where: { $0.id == row.id }) == true)
        #expect(runtime.firstPick == (change == .titleOnly ? row.id : nil))
    }

    @Test func lockingDuringMoveValidationInvalidatesTheClickEvenAfterWake() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        runtime.choose(.preview)
        await settle(runtime)
        let choice = try #require(runtime.organizer.draft?.selection)
        await sample.browser.duringNextRead {
            sample.place.awake = false
            sample.place.attended = false
            runtime.tick()
            sample.place.awake = true
            sample.place.attended = true
        }
        runtime.apply(choice)
        await settle(runtime)
        #expect(runtime.organizer.draft == nil && runtime.canPick)
        runtime.apply(choice)
        #expect(runtime.task == nil)
        #expect(await sample.browser.space == original)
    }

    @Test func openingAndClosingFindCancelsAnEarlierSidebarClick() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let shown = try #require(runtime.organizer.space)
        let tab = try #require(shown.tabs.first { !$0.active })
        await sample.browser.duringNextRead {
            runtime.find()
            #expect(runtime.finding)
            runtime.finding = false
        }
        runtime.show(tab, in: shown.key)
        await runtime.navigation?.value
        #expect(await sample.browser.space.active == shown.active)
        runtime.find()
        let index = try await runtime.organizer.searchIndex()
        let hit = try #require(index.results().first { $0.id == tab.id })
        #expect(await runtime.switchTo(hit))
        #expect(await sample.browser.space.active == tab.id)
    }

    @Test func aPrivacyEditDuringFindCannotFocusTheOldResult() async throws {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        runtime.find()
        let index = try await runtime.organizer.searchIndex()
        let match = try #require(index.results("breadtime").first)
        await sample.browser.duringNextRead {
            runtime.edit { $0.excluded.append("breadtime.example") }
            #expect(!runtime.finding)
            runtime.find()
        }
        #expect(await !runtime.switchTo(match))
        #expect(await sample.browser.space == original)
        #expect(runtime.finding)
        let fresh = try await runtime.organizer.searchIndex()
        #expect(fresh.results("breadtime").isEmpty)
    }

    @Test func aPauseCanExpireDuringPreviewWithoutStartingAnAutomaticRun() async throws {
        let sample = await Sample.scene(.waiting), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        await sample.luna.know(Self.baking) { [weak runtime, clock = sample.clock] in
            runtime?.pause(until: clock.now.addingTimeInterval(60))
        }
        runtime.choose(.preview)
        await settle(runtime)
        let draft = try #require(runtime.organizer.draft)
        #expect(!runtime.organizer.memory.settings.enabled)
        sample.clock.minutesAgo = -2
        runtime.tick()
        #expect(runtime.organizer.memory.settings.enabled)
        #expect(runtime.task == nil && runtime.organizer.draft?.id == draft.id)
        #expect(runtime.organizer.memory.attempts.count == attempts + 1)
        #expect(await sample.browser.space == original)

        runtime.organizer.cancelDraft()
        await sample.luna.know(Self.baking)
        runtime.tick()
        await settle(runtime)
        #expect(runtime.organizer.memory.attempts.count == attempts + 2)
        #expect(await sample.browser.space.groups.last?.name == "Baking")
    }

    @Test func pausingDuringAnAutomaticAnswerLeavesPickTabsInControl() async throws {
        let sample = await Sample.scene(.waiting), runtime = sample.runtime
        defer { runtime.stop() }
        let original = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        // The model returns an answer anyway, even though Pause cancelled its task.
        await sample.luna.know(Self.baking) { [weak runtime] in runtime?.pause(until: nil) }
        runtime.tick()
        await settle(runtime)
        #expect(runtime.organizer.phase == .paused && runtime.organizer.waitingToMove == 0)
        #expect(await sample.browser.space == original)

        runtime.choose(.pick, startingWith: "e")
        await settle(runtime)
        var choice = try #require(runtime.organizer.draft?.selection)
        choice.included = ["e", "f"]
        choice.names[0] = "My recipes"
        runtime.apply(choice)
        await settle(runtime)
        #expect(await sample.browser.space.groups.last?.name == "My recipes")
        #expect(runtime.organizer.memory.attempts.count == attempts + 1)
        #expect(!runtime.organizer.memory.settings.enabled)
    }
}

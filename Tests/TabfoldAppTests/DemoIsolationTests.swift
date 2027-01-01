import Foundation
import TabfoldCore
import Testing
@testable import Tabfold

@MainActor @Suite("Standalone demo")
struct DemoIsolationTests {
    @Test func tappingASampleRowOnlySelectsTheSamplePage() async throws {
        let sample = await Sample.interactiveDemo(), runtime = sample.runtime
        defer { runtime.stop() }
        let shown = try #require(runtime.organizer.space)
        let page = try #require(shown.tabs.first { !$0.active })
        let calls = runtime.organizer.memory.attempts
        runtime.show(page, in: shown.key)
        await runtime.navigation?.value
        #expect(runtime.organizer.space?.active == page.id)
        #expect(await sample.browser.space.active == page.id)
        #expect(runtime.organizer.memory.attempts == calls)
    }

    private func settle(_ runtime: Runtime) async {
        while let task = runtime.task { await task.value }
    }

    @Test func readingTheDemoLeavesSomethingToPreview() async throws {
        let sample = await Sample.interactiveDemo(), runtime = sample.runtime
        defer { runtime.stop() }
        try #require(runtime.demonstration)
        runtime.onScreen = { true }
        runtime.start()
        await settle(runtime)
        let before = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        #expect(runtime.organizer.memory.settings.enabled)
        sample.clock.minutesAgo = -65
        runtime.tick()
        await settle(runtime)
        #expect(await sample.browser.space == before)
        #expect(runtime.organizer.memory.attempts.count == attempts)
        runtime.choose(.preview)
        await settle(runtime)
        let draft = try #require(runtime.organizer.draft)
        #expect(draft.selection.included == ["e", "f", "g1", "g2", "g3"])
        #expect(draft.sections.map(\.name) == ["Sourdough", "Tomatoes"])
        #expect(await sample.browser.space == before)
        #expect(runtime.organizer.memory.attempts.count == attempts + 1)
    }

    @Test func theSameTabsGroupAutomaticallyDuringSimulatedBrowsing() async {
        let sample = await Sample.withBread(), runtime = sample.runtime
        defer { runtime.stop() }
        let attempts = runtime.organizer.memory.attempts.count
        sample.clock.minutesAgo = -65
        runtime.tick()
        await settle(runtime)
        #expect(await sample.browser.space.groups.last?.name == "Sourdough")
        #expect(runtime.organizer.memory.attempts.count == attempts + 1)
    }

    @Test(arguments: [["w", "e"], ["w", "f"], ["e", "f"], ["w", "e", "f"]])
    func pickAndUndoRestoreTheSidebarAndTheLooseTabOrder(_ ids: [String]) async throws {
        let sample = await Sample.interactiveDemo(), runtime = sample.runtime
        defer { runtime.stop() }
        let before = await sample.browser.space
        let attempts = runtime.organizer.memory.attempts.count
        runtime.choose(.pick)
        await settle(runtime)
        var choice = try #require(runtime.organizer.draft?.selection)
        choice.included = Set(ids)
        choice.names[0] = "My plans"
        runtime.apply(choice)
        await settle(runtime)
        let placed = await sample.browser.space
        let group = try #require(placed.groups.first { $0.name == "My plans" })
        #expect(placed.order.firstIndex(of: group.id) == before.order.firstIndex(of: ids[0]))
        runtime.undo()
        await settle(runtime)
        let restored = await sample.browser.space
        #expect(restored == before)
        #expect(runtime.organizer.memory.attempts.count == attempts)
    }

    @Test func findAndSettingsOnlyChangeTheCurrentSample() async throws {
        let sample = await Sample.interactiveDemo(), runtime = sample.runtime
        defer { runtime.stop() }
        let attempts = runtime.organizer.memory.attempts.count
        runtime.find()
        let index = try await runtime.organizer.searchIndex()
        let hit = try #require(index.results("tram 28").first)
        #expect(await runtime.switchTo(hit))
        #expect(runtime.organizer.space?.active == hit.id)
        #expect(await sample.browser.space.active == hit.id)
        #expect(runtime.organizer.memory.attempts.count == attempts)
        #expect(runtime.skip("trams.example"))
        runtime.edit { $0.method = .apple }
        runtime.choose(.preview)
        await settle(runtime)
        #expect(runtime.organizer.draft?.selection.included == ["e", "f", "g1", "g2", "g3"])

        let fresh = await Sample.interactiveDemo()
        defer { fresh.runtime.stop() }
        #expect(fresh.runtime.organizer.memory.settings.excluded == ["bank.example"])
        #expect(fresh.runtime.organizer.memory.settings.method == .chatGPT)
        #expect(fresh.runtime.organizer.space?.active == "w")
    }

    @Test func packagedWalkthroughWorksWithTheIdleBrowser() async throws {
        try await Samples.verify()
    }
}

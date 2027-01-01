import Foundation
import Testing
@testable import TabfoldCore

@Suite("Undo recovery") @MainActor
struct UndoRecoveryTests {
    private func saved(_ memory: Memory) throws -> Memory {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Memory.self, from: encoder.encode(memory))
    }

    @Test func aWindowCanCloseBetweenSendingAndConfirmation() async throws {
        let browser = FakeBrowser(space(2)), model = CounterModel([.init(name: "Work", tabs: [1, 2])])
        let app = organizer(browser, model)
        await app.check(.manual) { present }
        let sorted = await browser.live
        let id = try #require(app.memory.undo?.entry)
        let other = Space(window: "another", profile: "p1", tabs: [tab(10)])
        await browser.during(.moving) { await browser.replace(other) }
        await app.undo(id) { present }
        #expect(app.memory.undo?.restoring == ["t1", "t2"])
        let restarted = organizer(browser, model, initial: try saved(app.memory))
        await restarted.check(.refresh) { present }
        #expect(restarted.latest == nil)
        await browser.replace(sorted)
        await restarted.check(.refresh) { present }
        #expect(restarted.memory.undo?.restoring == nil)
        #expect(restarted.canUndo)
        await restarted.undo(id) { present }
        #expect(await browser.live.order == ["t1", "t2"])
        #expect(!restarted.canUndo)
    }

    @Test func refusalToRemoveAnIconDoesNotReplayACompletedRestore() async {
        let docs = group("old", "Docs", [tab(9)])
        let browser = FakeBrowser(space(1, groups: [docs]))
        let app = organizer(browser, CounterModel([.init(name: "Docs", tabs: [1], icon: .reading)]))
        await app.check(.manual) { present }
        await browser.stopAfter(1)
        await app.undo { present }
        #expect(await browser.live.groups.first?.icon == .custom(GroupIcon.reading.ardiaValue))
        #expect(app.note?.contains("kept the group icon") == true)
        #expect(!app.canUndo)
        #expect(app.memory.history.first?.undone == true)
    }

    @Test(arguments: [true, false]) func aSecondWindowMayCloseBeforeOrDuringUndo(_ during: Bool) async throws {
        let browser = FakeBrowser(space(5))
        let model = CounterModel([.init(name: "First", tabs: [1, 2]), .init(name: "Second", tabs: [3, 4])])
        let app = organizer(browser, model)
        await app.check(.manual) { present }
        var here = await browser.live
        var there = Space(window: "w2", profile: "p1", focused: false, tabs: [], groups: [here.groups.removeLast()])
        here.order.removeAll { $0 == "g-Second" }
        await browser.replace(here, others: [there])
        await app.check(.refresh) { present }
        if during {
            let local = here
            await browser.during(.moving) { await browser.replace(local) }
        } else {
            await browser.replace(here)
            await app.check(.refresh) { present }
        }
        await app.undo { present }
        #expect(app.memory.undo?.targets.count == 2)
        #expect(app.memory.history.first?.undone != true)
        #expect(await browser.live.order == ["t1", "t2", "t5"])
        let restart = organizer(browser, model, initial: try saved(app.memory))
        await restart.check(.refresh) { present }
        #expect(restart.latest == nil)
        there.window = "w3"
        await browser.replace(await browser.live, others: [there])
        await restart.check(.refresh) { present }
        await restart.undo { present }
        #expect(await browser.others.first?.order == ["t3", "t4"])
        #expect(restart.memory.history.first?.undone == true)
        #expect(!restart.canUndo)
    }

    @Test func expiredWhileAsleep() async throws {
        let browser = FakeBrowser(space(2)), clock = Clock()
        let app = organizer(browser, CounterModel([.init(name: "First", tabs: [1, 2])]), clock)
        await app.check(.manual) { present }
        let line = try #require(app.memory.history.first)
        clock.seconds = 8 * 86400
        #expect(!app.hasUndo(line))
        #expect(!app.canUndo)
        #expect(app.latest == nil)
        await app.undo { present }
        #expect(await browser.live.groups.map(\.name) == ["First"])
    }

    @Test func interruptedConfirmationSurvivesRestartAndTeachesTheNextUndo() async throws {
        let browser = FakeBrowser(space(4)), clock = Clock()
        let model = CounterModel([.init(name: "One", tabs: [1, 3])])
        let app = organizer(browser, model, clock)
        await app.check(.manual) { present }
        let first = try #require(app.memory.undo?.entry)
        clock.seconds += 10
        await model.reply([.init(name: "Two", tabs: [1, 2])])
        await app.check(.manual) { present }
        let second = try #require(app.memory.undo?.entry)
        await browser.miss(3, afterWriting: true)
        await app.undo(first) { present }
        let restart = organizer(browser, model, clock, initial: try saved(app.memory))
        let writes = await browser.writes.count
        await restart.check(.refresh) { present }
        #expect(await browser.writes.count == writes)
        #expect(restart.memory.history.first(where: { $0.id == first })?.undone == true)
        #expect(restart.isKeptLoose("t1"))
        #expect(restart.isKeptLoose("t3"))
        await restart.undo(second) { present }
        #expect(await browser.live.order == space(4).order)
        #expect(restart.memory.history.allSatisfy { $0.undone == true })
    }
}

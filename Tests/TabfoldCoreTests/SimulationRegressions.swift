import Foundation
import Testing
@testable import TabfoldCore

@Suite("Browsing session regressions") @MainActor
struct SimulationRegressions {
    @Test func undoAfterTwoGroupingsInOneSecond() async throws {
        let browser = FakeBrowser(space(4)), clock = Clock()
        let model = CounterModel([.init(name: "Yoga", tabs: [1, 2])])
        let app = organizer(browser, model, clock)
        clock.seconds = 0.1
        await app.check(.manual) { present }
        let yoga = try #require(app.memory.history.first)
        clock.seconds = 0.9
        await model.reply([.init(name: "Guitar", tabs: [1, 2])])
        await app.check(.manual) { present }
        let guitar = try #require(app.memory.history.first)

        // LocalStore's date format rounds both timestamps to the same second.
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(Memory.self, from: encoder.encode(app.memory))
        let restarted = organizer(browser, model, clock, initial: saved)
        await restarted.undo(yoga.id) { present }
        #expect(await browser.live.groups.map(\.name) == ["Guitar"])
        #expect(restarted.memory.undos.map(\.entry) == [guitar.id])
        await restarted.undo(guitar.id) { present }
        #expect(await browser.live.order == space(4).order)
        #expect(!restarted.canUndo)
    }

    @Test func aGroupedContainerSiteStaysOutOfHintsOnTheFirstRequest() async throws {
        let work = group("work", "Work", [
            tab(80, site: "separate.example"), tab(81, site: "ordinary.example")
        ])
        let browser = FakeBrowser(space(3, groups: [work])), model = CounterModel()
        await browser.ready(Readiness(separate: ["t80"]))
        let app = organizer(browser, model)
        await app.check(.manual) { present }

        let review = try #require(await model.reviews.first)
        #expect(review.request.existing.first?.sites == ["ordinary.example"])
        #expect(app.request?.existing.first?.sites == ["ordinary.example"])
    }
}

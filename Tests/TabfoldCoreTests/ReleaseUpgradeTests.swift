import Foundation
import Testing
@testable import TabfoldCore

@MainActor @Suite("Release upgrades")
struct ReleaseUpgradeTests {
    // Keep the original keys and omissions independent of today's encoder.
    // The saved window is w1|p1 and the test clock starts at 2027-01-15T08:00:00Z.
    private func read(_ data: Data) throws -> Memory {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Memory.self, from: data)
    }

    private func saved(_ memory: Memory) throws -> Memory {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try read(encoder.encode(memory))
    }

    @Test("1.1.1 keeps its pause, skipped sites and hidden titles through undo and restart")
    func legacyPrivacyChoices() async throws {
        let file = """
        {
          "settings":{"enabled":false,"bursts":true,"focus":false,"shareTitles":false,"excluded":["vault.example"]},
          "seeded":true,"attempts":["2027-01-15T07:40:00Z"],"lastAttempt":"2027-01-15T07:40:00Z",
          "watches":{"1b73e4e7f388b1486ec9f88cfd3de25f":{
            "known":{"t1":"3a122c6851b29e62b8aec306c9712a53","t4":"22d8bf81719339e39a6fe2a13b7a35ab"},
            "inGroups":["t2","t9","t7"],"protected":["t4"],"pending":{},"burstIDs":[],"afterFocus":false,
            "lastReview":"2027-01-15T07:40:05Z","lastSeen":"2027-01-15T07:40:05Z"}},
          "history":[{"id":"11111111-1111-4111-8111-111111111111","message":"Grouped 1 tab","moved":1,
                      "groups":["Reading"],"trigger":"Organize now","when":"2027-01-15T07:40:06Z"}],
          "undo":{"when":"2027-01-15T07:40:05Z","key":"1b73e4e7f388b1486ec9f88cfd3de25f",
                  "order":["t1","t2","t4","t5","t6","books","private"],"targets":{"t2":"books"},
                  "names":["Reading"],"addedIcons":{"books":"symbol:book.fill"}}
        }
        """
        let sidebar = Space(window: "w1", profile: "p1", active: "t1", tabs: [
            tab(1, active: true), tab(4), tab(5, site: "vault.example"), tab(6, site: "sub.vault.example")
        ], groups: [
            group("books", "Reading", [tab(9), tab(2)], icon: .custom("symbol:book.fill")),
            group("private", "Private", [tab(7, site: "other.vault.example")])
        ])
        let browser = FakeBrowser(sidebar), model = CounterModel(), clock = Clock()
        let first = organizer(browser, model, clock, initial: try read(Data(file.utf8)))
        #expect(first.phase == .paused)
        #expect(first.memory.settings.models == [.luna])
        let entry = try #require(first.memory.history.first)
        #expect(first.hasUndo(entry))
        await first.undo(entry.id) { present }
        #expect(await browser.live.order == ["t1", "t2", "t4", "t5", "t6", "books", "private"])
        #expect(await browser.live.groups.first?.icon == .standard)

        clock.seconds = 86400
        let restarted = organizer(browser, model, clock, initial: try saved(first.memory))
        await restarted.check(.automatic) { present }
        await restarted.check(.refresh) { present }
        #expect(restarted.phase == .paused)
        #expect(restarted.memory.settings.resumeAt == nil)
        #expect(restarted.memory.settings.excluded == ["vault.example"])
        #expect(!restarted.memory.settings.shareTitles)
        #expect(restarted.isKeptLoose("t2") && restarted.isKeptLoose("t4"))
        #expect(restarted.memory.history.first?.undone == true)
        #expect(!restarted.canUndo)
        let request = try #require(restarted.request)
        #expect(request.tabs.map(\.site) == ["site1.example", "site2.example", "site4.example"])
        #expect(request.tabs.allSatisfy { $0.title == nil })
        #expect(request.existing.map(\.name) == ["Reading"])
        #expect(await model.asked.isEmpty)
    }

    @Test("1.3.0 preserves model order, pending work and both activity undos")
    func modelSettingsAndActivity() async throws {
        let file = """
        {
          "settings":{"enabled":true,"bursts":false,"focus":true,"shareTitles":false,"excluded":["skip.example"],
                      "related":false,"colors":true,"wishes":"Keep the two topics apart.",
                      "model":"first-model","fallback":"second-model","appleIntelligence":true},
          "seeded":true,"attempts":["2027-01-15T07:00:00Z","2027-01-15T07:30:00Z",
                                    "2027-01-15T07:30:03Z","2027-01-15T07:56:00Z"],
          "lastAttempt":"2027-01-15T07:56:00Z","retryAfter":"2027-01-15T08:30:00Z",
          "watches":{"1b73e4e7f388b1486ec9f88cfd3de25f":{
            "known":{"t1":"3a122c6851b29e62b8aec306c9712a53","t6":"480ca88863d24ababe43c6a6ae6a0339"},
            "inGroups":["t2","t3","t4","t5"],"protected":[],"tracksSleeping":true,
            "pending":{"t6":"2027-01-15T07:55:00Z"},"opened":{"t6":"2027-01-15T07:55:00Z"},
            "burstIDs":["t6"],"afterFocus":true,"looked":{"t1":"2027-01-15T07:30:05Z"},
            "lastReview":"2027-01-15T07:30:05Z","lastSeen":"2027-01-15T07:56:00Z"}},
          "history":[
            {"id":"33333333-3333-4333-8333-333333333333","message":"Try again later.",
             "when":"2027-01-15T07:56:01Z","moved":0,"groups":[]},
            {"id":"22222222-2222-4222-8222-222222222222","message":"Grouped 2 tabs","when":"2027-01-15T07:30:05Z",
             "trigger":"Hourly check","related":true,"by":"second-model","moved":2,"groups":["Maps"],
             "changes":[{"name":"Maps","icon":"maps","count":2,"created":true}]},
            {"id":"11111111-1111-4111-8111-111111111111","message":"Grouped 2 tabs","when":"2027-01-15T07:00:05Z",
             "trigger":"Organize now","moved":2,"groups":["Books"],
             "changes":[{"name":"Books","icon":"reading","count":2,"created":true}]}],
          "undo":{"entry":"22222222-2222-4222-8222-222222222222","when":"2027-01-15T07:30:05Z",
                  "key":"1b73e4e7f388b1486ec9f88cfd3de25f","order":["t1","books","t4","t5"],"made":["books"],
                  "targets":{"t4":"maps","t5":"maps"},"names":["Maps"]},
          "earlier":[{"entry":"11111111-1111-4111-8111-111111111111","when":"2027-01-15T07:00:05Z",
                      "key":"1b73e4e7f388b1486ec9f88cfd3de25f","order":["t1","t2","t3","t4","t5"],
                      "targets":{"t2":"books","t3":"books"},"names":["Books"]}]
        }
        """
        let sidebar = space(1, groups: [group("books", "Books", [tab(2), tab(3)]),
                                        group("maps", "Maps", [tab(4), tab(5)])]).adding(tab(6))
        let browser = FakeBrowser(sidebar), model = CounterModel()
        let app = organizer(browser, model, initial: try read(Data(file.utf8)))
        await app.check(.refresh) { present }
        #expect(app.fresh == ["t6"])
        #expect(app.upcoming == Upcoming(trigger: .focus, at: time(1800)))
        #expect(app.memory.watches[sidebar.key]?.looked?["t1"] == time(-1795))
        let failure = try #require(app.memory.history.first)
        let latest = try #require(app.memory.history.first { $0.moved > 0 })
        let earlier = try #require(app.memory.history.last)
        #expect(latest.trigger == .related && latest.standIn == Model("second-model"))
        #expect(latest.changes == [GroupChange(name: "Maps", icon: .maps, count: 2, created: true)])
        #expect(app.memory.undos.compactMap(\.entry) == [latest.id, earlier.id])

        await app.undo(earlier.id) { present }
        #expect(await browser.live.order == ["t1", "t2", "t3", "maps", "t6"])
        let restarted = organizer(browser, model, initial: try saved(app.memory))
        let settings = restarted.memory.settings
        #expect(settings.enabled && settings.method == .chatGPT)
        #expect(settings.models == [Model("first-model"), Model("second-model"), .apple])
        #expect(!settings.checksRelated && settings.colorsGroups && !settings.bursts)
        #expect(!settings.shareTitles && settings.excluded == ["skip.example"])
        #expect(settings.preferences == "Keep the two topics apart.")
        #expect(restarted.hasUndo(latest) && !restarted.hasUndo(earlier))
        await restarted.undo(latest.id) { present }
        #expect(await browser.live.order == space(6).order)
        #expect(restarted.memory.history.map(\.id) == [failure.id, latest.id, earlier.id])
        #expect(restarted.memory.history.map(\.undone) == [nil, true, true])
        #expect(!restarted.canUndo)
        #expect(await model.asked.isEmpty)
    }
}

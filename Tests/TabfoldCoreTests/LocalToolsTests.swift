import Foundation
import Testing
@testable import TabfoldCore

@MainActor @Suite("Local tools and privacy")
struct LocalToolsTests {
    private func rule(_ name: String = "Holiday", sites: [String] = ["site1.example", "site2.example"]) throws -> SiteRule {
        try SiteRule(name: name, icon: .travel, sites: sites)
    }

    @Test func rulesAreIndependentOfEveryModelAndRespectUndo() async throws {
        let browser = FakeBrowser(space(5)), model = CounterModel(), app = organizer(browser, model)
        let rule = try rule()
        await model.sign(in: false)
        app.configure { $0.siteRules = [rule]; $0.method = .rules }
        await app.check(.manual, action: .preview) { present }
        let draft = try #require(app.draft)
        #expect(draft.usesRules)
        #expect(draft.sections.first?.name == "Holiday")
        #expect(draft.sections.first?.tabs.map(\.id) == ["t1", "t2"])
        #expect(app.request == nil)
        await app.apply(draft.selection) { present }
        #expect(await browser.live.groups.first?.members == ["t1", "t2"])
        #expect(await browser.live.groups.first?.icon == .custom(GroupIcon.travel.ardiaValue))
        #expect(app.memory.attempts.isEmpty)
        #expect(await model.asked.isEmpty)
        #expect(await model.questions == 0)
        await app.undo { present }
        #expect(await browser.live.order == space(5).order)
        #expect(app.isKeptLoose("t1"))
    }

    @Test func ruleModeSkipsUnrelatedTabsBeforeChoosingItsBatch() async throws {
        let browser = FakeBrowser(space(2)), model = CounterModel(), clock = Clock()
        let app = organizer(browser, model, clock)
        let rule = try rule(sites: ["site99.example", "site100.example"])
        app.configure { $0.method = .rules; $0.siteRules = [rule] }
        await app.check(.refresh) { present }
        await browser.replace(space(98))
        await app.check(.refresh) { present }
        #expect(app.fresh.isEmpty)
        #expect(app.upcoming == nil)
        await browser.replace(space(100))
        await app.check(.refresh) { present }
        #expect(app.fresh == ["t99", "t100"])
        clock.seconds = 3601
        await app.check(.automatic) { present }
        #expect(await browser.live.groups.first?.members == ["t99", "t100"])
        #expect(app.fresh.isEmpty)
        #expect(app.upcoming == nil)
        #expect(await model.asked.isEmpty)
        #expect(app.memory.attempts.isEmpty)
    }

    @Test func aRuleEditCancelsOnlyTheOldPlan() async throws {
        let browser = FakeBrowser(space(5)), model = CounterModel(), app = organizer(browser, model)
        let rule = try rule()
        app.configure { $0.siteRules = [rule]; $0.method = .rules }
        await app.check(.manual, action: .preview) { present }
        let choice = try #require(app.draft?.selection)
        app.configure { $0.siteRules[0].enabled = false }
        #expect(app.draft == nil)
        await app.apply(choice) { present }
        await app.check(.manual) { present }
        #expect(await browser.writes.isEmpty)
        #expect(await model.asked.isEmpty)
        #expect(app.memory.attempts.isEmpty)
    }

    @Test func automaticGroupingDoesNotResumeInCloudAfterChoosingLocal() throws {
        struct Legacy: Decodable { var enabled: Bool }
        var settings = Settings()
        settings.second = Model("gpt-6.2-sol")
        settings.usesAppleIntelligence = true
        let original = settings.models
        for mode in [GroupingMethod.apple, .rules] {
            settings.method = mode
            let data = try JSONEncoder().encode(settings)
            #expect(try !JSONDecoder().decode(Legacy.self, from: data).enabled)
            let saved = try JSONDecoder().decode(Settings.self, from: data)
            #expect(saved.enabled)
            #expect(saved.models == (mode == .rules ? [] : [.apple]))
            settings = saved
        }
        settings.method = .chatGPT
        #expect(settings.models == original)
        #expect(settings.enabled)
    }

    @Test func aPauseSurvivesRestartAndAnEarlyResumeClearsIt() throws {
        let browser = FakeBrowser(space(2)), model = CounterModel(), clock = Clock()
        let app = organizer(browser, model, clock)
        app.configure { $0.pause(until: time(900)); $0.method = .apple }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        let memory = try decoder.decode(Memory.self, from: encoder.encode(app.memory))
        let restarted = organizer(browser, model, clock, initial: memory)
        clock.seconds = 899
        restarted.updateTimers()
        #expect(!restarted.memory.settings.enabled)
        clock.seconds = 900
        restarted.updateTimers()
        #expect(restarted.memory.settings.enabled)
        #expect(restarted.memory.settings.resumeAt == nil)
        #expect(restarted.memory.settings.models == [.apple])
        restarted.configure { $0.pause(until: time(1000)) }
        restarted.configure { $0.enabled = true }
        restarted.configure { $0.enabled = false }
        clock.seconds = 1200
        restarted.updateTimers()
        #expect(!restarted.memory.settings.enabled)
        #expect(restarted.memory.settings.resumeAt == nil)
    }

    @Test func appleOnlyDoesNotTryChatGPTOnFailure() async {
        let model = CounterModel(failure: .model("Unavailable", wait: 20))
        let app = organizer(FakeBrowser(space(2)), model)
        app.configure { $0.second = Model("gpt-6.2-sol"); $0.method = .apple }
        await app.check(.manual) { present }
        #expect(await model.asked == [.apple])
        #expect(app.memory.attempts.count == 1)
    }

    @Test func keepLooseAndAllowAreSpecificToTheCurrentSite() async {
        let browser = FakeBrowser(space(2)), model = CounterModel(), app = organizer(browser, model)
        await app.check(.refresh) { present }
        await browser.replace(space(4))
        await app.check(.refresh) { present }
        app.keepLoose(tab(3), true)
        #expect(app.isKeptLoose("t3") && !app.fresh.contains("t3"))
        app.keepLoose(tab(3), false)
        #expect(!app.isKeptLoose("t3") && app.fresh.contains("t3"))
        app.keepLoose(tab(3), true)
        await browser.turnPage("t3")
        await app.check(.refresh) { present }
        #expect(app.isKeptLoose("t3"))
        var changed = space(4).looking(at: "t3")
        changed.tabs[2] = tab(3, site: "changed.example", active: true)
        await browser.replace(changed)
        await app.check(.refresh) { present }
        #expect(!app.isKeptLoose("t3") && app.fresh.contains("t3"))
        app.keepLoose(tab(3), true)
        #expect(!app.isKeptLoose("t3"))
    }

    @Test func aContainerCanBecomeRegularWithoutOpeningANewTab() async {
        let browser = FakeBrowser(space(2)), model = CounterModel(), app = organizer(browser, model)
        await browser.ready(Readiness(separate: ["t2"]))
        await app.check(.refresh) { present }
        #expect(app.space?.tabs.count == 1)
        await browser.ready(Readiness())
        await app.check(.manual) { present }
        #expect(await model.reviews.first?.ids == ["t1", "t2"])
    }

    @Test func switchingToAResultRequiresTheSamePageAndProfile() async throws {
        let browser = FakeBrowser(space(3)), model = CounterModel(), app = organizer(browser, model)
        await app.check(.refresh) { present }
        let index = try await app.searchIndex()
        let hit = try #require(index.results("page 3").first)
        #expect(await app.show(hit))
        await browser.turnPage("t3")
        #expect(await !app.show(hit))
        await browser.replace(Space(window: "w1", profile: "p2", tabs: space(3).tabs))
        #expect(await !app.show(hit))
        #expect(await browser.focused == ["t3"])
        #expect(await model.asked.isEmpty)
        #expect(await browser.writes.isEmpty)
    }

    @Test func switchingDoesNotAskEveryWindowAgainButChecksForDuplicateIDsEverywhere() async throws {
        let front = space(2)
        var rest = (3...12).map { Space(window: "w\($0)", profile: "p1", focused: false, tabs: [tab($0)]) }
        let browser = FakeBrowser(front, others: rest), app = organizer(browser, CounterModel())
        await app.check(.refresh) { present }
        let start = await browser.questions
        let search = try await app.searchIndex()
        #expect(await browser.questions == start + 11)
        let here = try #require(search.results().first)
        let back = try #require(search.results(in: .allWindows).last)
        #expect(back.id == "t12")
        #expect(await app.show(here))
        #expect(await browser.questions == start + 12)
        #expect(await app.show(back))
        #expect(await browser.questions == start + 14)
        rest[0] = rest[0].adding(tab(12))
        await browser.replace(front, others: rest)
        #expect(await !app.show(back))
        #expect(await browser.focused == ["t1", "t12"])
    }

    @Test func noTargetOrGroupHintFromAnUnconfirmedGroup() async throws {
        let reference = group("g", "Reference", [tab(4), tab(5)])
        let browser = FakeBrowser(space(3, groups: [reference]))
        let model = CounterModel([Suggestion(name: "Reference", tabs: [1])])
        let app = organizer(browser, model)
        await browser.ready(Readiness(missing: ["t3", "t4"]))
        await app.check(.manual) { present }
        let request = try #require(await model.reviews.first)
        #expect(request.available.isEmpty)
        #expect(request.ids == ["t1", "t2"])
        #expect(await browser.writes.isEmpty)
        let index = try await app.searchIndex()
        #expect(index.results().map(\.id) == ["t1", "t2", "t5"])
        await browser.ready(Readiness())
        await app.check(.manual, action: .preview) { present }
        let choice = try #require(app.draft?.selection)
        await browser.ready(Readiness(missing: ["t4"]))
        await app.apply(choice) { present }
        #expect(await browser.writes.isEmpty)
    }

    @Test func aNewlyMinimizedWindowCannotBeSearchedOrSentToAModel() async {
        let browser = FakeBrowser(space(2)), model = CounterModel(), app = organizer(browser, model)
        await browser.ready(Readiness(.hidden))
        await app.check(.manual) { present }
        #expect(await model.reviews.isEmpty)
        #expect(await browser.writes.isEmpty)
        await #expect(throws: TabfoldError.self) { _ = try await app.searchIndex() }
    }

    @Test func aWindowMinimizedWhileWaitingKeepsItsPlanUntilItIsVisible() async {
        let browser = FakeBrowser(space(2))
        let model = CounterModel([Suggestion(name: "Reference", tabs: [1, 2])]) {
            await browser.ready(Readiness(.hidden))
        }
        let app = organizer(browser, model)
        await app.check(.manual) { present }
        #expect(await browser.writes.isEmpty)
        #expect(app.owesMoves)
        await browser.ready(Readiness())
        await app.check(.automatic) { present }
        #expect(await browser.writes.count == 1)
        #expect(await model.reviews.count == 1)
    }
}

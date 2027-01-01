import Foundation
import Testing
@testable import TabfoldCore

@MainActor @Suite("Preview and manual groups")
struct ChoosingTests {
    @Test func lockingDuringAnAnswerDoesNotOpenAPreview() async {
        let browser = FakeBrowser(space(2)), clock = Clock()
        let model = CounterModel([Suggestion(name: "Reference", tabs: [1, 2])]) {
            await MainActor.run { clock.presence = locked }
        }
        let app = organizer(browser, model, clock)
        await app.check(.manual, action: .preview) { clock.presence }
        #expect(app.draft == nil)
        #expect(!app.owesMoves)
        #expect(await browser.writes.isEmpty)
        await app.check(.manual, action: .pick) { locked }
        #expect(app.draft == nil)
    }

    private let proposals: [Suggestion] = [
        .init(name: "Ceramics", tabs: [1, 2, 3], icon: .design),
        .init(name: "Climbing", tabs: [4, 5], icon: .sport)
    ]

    @Test func reviewAndEditWithoutAnotherRequest() async throws {
        let browser = FakeBrowser(space(5)), model = CounterModel(proposals), clock = Clock()
        let app = organizer(browser, model, clock)
        await app.check(.manual, action: .preview) { background }
        let draft = try #require(app.draft)
        #expect(!draft.picking)
        #expect(draft.sections.map(\.name) == ["Ceramics", "Climbing"])
        #expect(draft.selection.included.count == 5)
        #expect(!app.canOrganize)
        #expect(await browser.writes.isEmpty)
        clock.seconds += 121
        await app.check(.automatic) { present }
        #expect(app.draft?.id == draft.id)
        #expect(await browser.writes.isEmpty)

        var selection = draft.selection
        selection.included = ["t1", "t3"]
        selection.names[0] = "Stoneware"
        #expect(draft.issue(with: selection) == nil)
        await app.apply(selection) { background }
        #expect(app.draft == nil)
        #expect(await browser.live.groups.map(\.name) == ["Stoneware"])
        #expect(await browser.live.groups.first?.members == ["t1", "t3"])
        #expect(await model.asked == [.luna])
        #expect(app.memory.attempts.count == 1)
        #expect(app.memory.history.count == 1)
        #expect(app.memory.history.first?.moved == 2)
        #expect(app.canUndo)
        await app.apply(selection) { present }
        #expect(await browser.writes.count == 1)
        await app.undo { present }
        #expect(await browser.live.order == space(5).order)
    }

    @Test func invalidNamesAndHalfGroupsStayPut() async throws {
        let browser = FakeBrowser(space(5)), app = organizer(browser, CounterModel(proposals))
        await app.check(.manual, action: .preview) { present }
        let draft = try #require(app.draft)
        var selection = draft.selection
        for name in ["", "   ", "CLIMBING", String(repeating: "a", count: 37), "https://example.com/path"] {
            selection.names[0] = name
            #expect(draft.issue(with: selection) != nil, "Unexpectedly accepted \(name)")
        }
        selection = draft.selection
        selection.included.remove("t4")
        #expect(draft.issue(with: selection) != nil)
        await app.apply(selection) { present }
        #expect(await browser.writes.isEmpty)
    }

    @Test func dismissingAlwaysVoidsTheOldSelection() async throws {
        let browser = FakeBrowser(space(5)), app = organizer(browser, CounterModel(proposals))
        await app.check(.manual, action: .preview) { present }
        let first = try #require(app.draft)
        app.cancelDraft()
        await app.check(.manual, action: .preview) { present }
        let next = try #require(app.draft)
        #expect(next.id != first.id)
        await app.apply(first.selection) { present }
        #expect(app.draft?.id == next.id)
        app.configure { $0.excluded = ["site3.example"] }
        #expect(app.draft == nil)
        await app.apply(next.selection) { present }
        #expect(await browser.writes.isEmpty)
    }

    @Test(arguments: ["page", "split", "container", "loading", "hidden", "locked", "expired", "rewound", "profile", "closed", "group"])
    func allOrNothingWhenTheSnapshotChanges(_ condition: String) async throws {
        let browser = FakeBrowser(space(5)), clock = Clock(), model = CounterModel(proposals)
        let app = organizer(browser, model, clock)
        await app.check(.manual, action: .preview) { present }
        let draft = try #require(app.draft)
        switch condition {
        case "page": await browser.turnPage("t2")
        case "split":
            var other = space(5)
            other.tabs[1].split = true
            await browser.replace(other)
        case "container": await browser.ready(Readiness(separate: ["t2"]))
        case "loading": await browser.ready(Readiness(.loading, unavailable: ["t2"]))
        case "hidden": await browser.ready(Readiness(.hidden))
        case "expired": clock.seconds += 601
        case "rewound": clock.seconds -= 2
        case "profile": await browser.replace(Space(window: "w1", profile: "p2", tabs: space(5).tabs))
        case "closed": await browser.replace(space(4))
        case "group": await browser.replace(space(5, groups: [group("f", "Ceramics", [tab(20)])]))
        default: break
        }
        await app.apply(draft.selection) { condition == "locked" ? locked : present }
        #expect(await browser.writes.isEmpty)
        #expect(app.draft == nil)
        #expect(app.note != nil)
        #expect(await model.asked == [.luna])
    }

    @Test func aDeferredDraftIsNeverSavedOrReapplied() async throws {
        let browser = FakeBrowser(space(5)), clock = Clock(), model = CounterModel(proposals)
        let app = organizer(browser, model, clock)
        await app.check(.manual, action: .preview) { present }
        let data = try JSONEncoder().encode(app.memory)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("Ceramics"))
        #expect(!text.contains("Page 2"))
        let restarted = organizer(browser, model, clock, initial: try JSONDecoder().decode(Memory.self, from: data))
        #expect(restarted.draft == nil)
        #expect(!restarted.owesMoves)
        clock.seconds = 601
        app.updateTimers()
        #expect(app.draft == nil)
        #expect(await browser.writes.isEmpty)
    }

    @Test func pickWorksOfflineAndNeverChangesAnExistingIcon() async throws {
        let original = space(4, groups: [group("g", "Ceramics", [tab(20)])])
        let browser = FakeBrowser(original), model = CounterModel()
        await model.sign(in: false)
        await browser.ready(Readiness(unavailable: ["t2"], separate: ["t3"]))
        let app = organizer(browser, model)
        app.configure { $0.enabled = false }
        await app.check(.manual, action: .pick) { present }
        let draft = try #require(app.draft)
        #expect(draft.picking)
        #expect(draft.sections.first?.tabs.map(\.id) == ["t1", "t4"])
        var choice = draft.selection
        #expect(choice.included.isEmpty)
        choice.included.insert("t4")
        choice.target = "g"
        #expect(draft.issue(with: choice) == nil)
        await app.apply(choice) { background }
        #expect(await browser.live.groups.first?.members == ["t20", "t4"])
        #expect(await browser.live.groups.first?.icon == .standard)
        #expect(app.note?.contains("icon") != true)
        #expect(await model.asked.isEmpty)
        #expect(app.memory.attempts.isEmpty)
        await app.undo { present }
        #expect(await browser.live.order == original.order)
    }

    @Test func pickBeyondSixtyFourWithoutSendingAnything() async throws {
        let browser = FakeBrowser(space(110)), model = CounterModel()
        let app = organizer(browser, model)
        await app.check(.manual, action: .pick) { present }
        let draft = try #require(app.draft)
        var choice = draft.selection
        choice.names[0] = "Read today"
        choice.included = Set(space(65).tabs.map(\.id))
        #expect(draft.issue(with: choice) != nil)
        choice.included = ["t91", "t104", "t103"]
        await app.apply(choice) { present }
        #expect(await browser.live.groups.first?.members == ["t91", "t103", "t104"])
        #expect(await model.asked.isEmpty)
        #expect(app.memory.history.first?.moved == 3)
        await app.undo { present }
        #expect(await browser.live.order == space(110).order)
    }

    @Test func anExistingGroupMustStillBeTheSame() async throws {
        let original = space(3, groups: [group("g", "Ceramics", [tab(20)])])
        let browser = FakeBrowser(original), app = organizer(browser, CounterModel())
        await app.check(.manual, action: .pick) { present }
        var choice = try #require(app.draft?.selection)
        choice.target = "g"
        choice.included = ["t2"]
        await browser.replace(space(3, groups: [group("g", "Ceramics", [tab(21)])]))
        await app.apply(choice) { present }
        #expect(await browser.writes.isEmpty)
    }
}

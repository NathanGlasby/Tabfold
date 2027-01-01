import Testing
@testable import TabfoldCore

@Suite("Opening a tab from the menu") @MainActor
struct NavigationTests {
    @Test func neverFocusAReusedID() async throws {
        let initial = space(3)
        let browser = FakeBrowser(initial), model = CounterModel()
        let app = organizer(browser, model)
        await app.check(.refresh) { present }
        let clicked = initial.tabs[1]
        await browser.turnPage(clicked.id)
        #expect(await !app.show(clicked, in: initial.key))
        #expect(await !app.show(clicked.id))

        var different = initial
        different.profile = "different"
        await browser.replace(different)
        #expect(await !app.show(clicked, in: initial.key))
        different.shown = false
        different.focused = false
        await browser.replace(initial, others: [different])
        #expect(await !app.show(clicked, in: initial.key))
        await browser.replace(initial)
        #expect(await !app.show(clicked, in: initial.key) { false })
        #expect(await browser.focused.isEmpty)
        #expect(await model.asked.isEmpty)
    }

    @Test func unchangedPagesStayClickableEvenWhenTheyCannotBeGrouped() async throws {
        var initial = space(2, groups: [group("read", "Reading", [tab(4)])])
        initial.fixed = [tab(3)]
        initial.order.append("t3")
        let browser = FakeBrowser(initial), model = CounterModel()
        let app = organizer(browser, model)
        app.configure { $0.excluded = ["site2.example", "site4.example"] }
        await app.check(.refresh) { present }
        let shown = try #require(app.space)
        #expect(shown.groups.first?.tabs.first?.site == "")
        for page in shown.ungrouped + shown.groups.flatMap(\.tabs) {
            #expect(await app.show(page, in: shown.key))
        }
        #expect(await browser.focused == ["t1", "t2", "t3", "t4"])
        #expect(await model.asked.isEmpty)
        #expect(await browser.writes.isEmpty)
    }

    @Test func theSamePageCanMoveToAGroupDuringTheClick() async {
        let initial = space(3)
        let browser = FakeBrowser(initial), app = organizer(browser, CounterModel())
        await app.check(.refresh) { present }
        let clicked = initial.tabs[2]
        await browser.replace(space(2, groups: [group("g", "Reference", [clicked])]))
        #expect(await app.show(clicked, in: initial.key))
        #expect(await browser.focused == ["t3"])
    }
}

import Foundation
import Testing
@testable import TabfoldCore

@Suite("Profile choices and local learning") @MainActor
struct ProfileTests {
    @Test func localGroupingSurvivesSwitchesAndRestart() async throws {
        let first = space(4)
        var work = first
        work.profile = "private-work-id"
        let browser = FakeBrowser(work), model = CounterModel()
        let app = organizer(browser, model)
        await app.check(.refresh) { present }
        app.useProfileSettings(true)
        app.configure {
            $0.method = .rules
            $0.preferences = "Keep this separate"
            $0.shareTitles = false
            $0.excluded = ["skip.example"]
            $0.batterySaver = true
            $0.pause(until: time(300))
        }
        #expect(app.hasProfileSettings)
        let data = try JSONEncoder().encode(app.memory)
        #expect(!String(decoding: data, as: UTF8.self).contains(work.profile))
        let restored = organizer(browser, model, initial: try JSONDecoder().decode(Memory.self, from: data))
        await restored.check(.refresh) { present }
        #expect(restored.settings.method == .rules && !restored.settings.enabled)
        await restored.check(.manual) { present }
        #expect(await model.asked.isEmpty)
        await browser.replace(first)
        await restored.check(.refresh) { present }
        #expect(!restored.hasProfileSettings)
        #expect(restored.settings.method == .chatGPT && restored.settings.preferences.isEmpty)
        #expect(restored.settings.batterySaver && !restored.settings.shareTitles)
        #expect(restored.settings.excluded == ["skip.example"] && restored.settings.resumeAt == time(300))
        restored.configure { $0.enabled = true; $0.preferences = "Default" }
        await browser.replace(work)
        await restored.check(.refresh) { present }
        #expect(restored.settings.enabled && restored.settings.method == .rules)
        #expect(restored.settings.preferences == "Keep this separate")
        restored.useProfileSettings(false)
        #expect(restored.settings.preferences == "Default" && restored.settings.method == .chatGPT)
    }

    @Test func verifiedUndoBlocksOnlyThatPageAndGroupInThisProfile() async throws {
        let start = space(4), browser = FakeBrowser(start)
        let app = organizer(browser, CounterModel([.init(name: "Trip", tabs: [2, 3])]))
        app.configure { $0.learnCorrections = true }
        await app.check(.manual) { present }
        #expect(app.correctionCount == 0)
        await app.undo { present }
        #expect(app.correctionCount == 2)
        let saved = try JSONEncoder().encode(app.memory.corrections)
        let encoded = String(decoding: saved, as: UTF8.self)
        #expect(!encoded.contains("Trip") && !encoded.contains("site2") && !encoded.contains("Page 2"))
        var plan = Plan(before: start, moves: [Move(name: " TRIP ", ids: ["t2", "t4"], icon: .reading)], fresh: nil)
        #expect(app.memory.respectingCorrections(plan, now: time(1)).moves.isEmpty)
        #expect(app.memory.respectingCorrections(plan, now: time(31 * 86400)).moves.count == 1)
        plan = Plan(before: start, moves: [Move(name: "Work", ids: ["t2", "t4"], icon: .code)], fresh: nil)
        #expect(app.memory.respectingCorrections(plan, now: time(1)).moves.count == 1)
        var other = start
        other.profile = "other"
        await browser.replace(other)
        await app.check(.refresh) { present }
        #expect(app.correctionCount == 0)
        app.forgetCorrections()
        await browser.replace(start)
        await app.check(.refresh) { present }
        #expect(app.correctionCount == 2)
        await app.check(.manual) { present }
        #expect(await browser.live.groups.count == 1)
        app.forgetCorrections()
        #expect(app.correctionCount == 0)
    }

    @Test func pullingOutATabLearnsOnlyWhenEnabledAndStillOnTheSamePage() async throws {
        for enabled in [false, true] {
            let first = space(4), browser = FakeBrowser(first)
            let app = organizer(browser, CounterModel([.init(name: "Trip", tabs: [2, 3])]))
            app.configure { $0.learnCorrections = enabled }
            await app.check(.manual) { present }
            var loose = first
            loose.tabs[1].identity = "navigated"
            await browser.replace(loose)
            await app.check(.refresh) { present }
            #expect(app.correctionCount == (enabled ? 1 : 0))
        }
    }

    @Test func automaticRunsAvoidAFailingModelUntilTheCooldownEnds() async {
        let browser = FakeBrowser(space(2)), model = CounterModel(), clock = Clock()
        let app = organizer(browser, model, clock)
        let spare = Model("test-spare")
        app.configure { $0.second = spare }
        await model.fail(.model("Unavailable", wait: 3600), only: .luna)
        await app.check(.manual) { present }
        await model.fail(nil, only: .luna)
        await browser.replace(space(6))
        for _ in 0..<6 { clock.seconds += 20; await app.check(.automatic) { present } }
        #expect(await model.asked == [.luna, spare, spare])
        clock.seconds = 3700
        await browser.replace(space(10))
        for _ in 0..<6 { clock.seconds += 20; await app.check(.automatic) { present } }
        #expect(await model.asked == [.luna, spare, spare, .luna])
    }

    @Test func cleanupRejectsUnsafeGroupsAndChangesAfterReview() async throws {
        let a = group("g1", "Python Docs", [tab(3), tab(4)])
        let b = group("g2", " Python   docs ", [tab(5)])
        let start = space(2, groups: [a, b])
        #expect(start.excluding([tab(4).site]).cleanupSuggestions.isEmpty)
        #expect(start.looking(at: "t5").cleanupSuggestions.isEmpty)
        for variant in 0..<4 {
            var unsafe = b
            switch variant {
            case 0: unsafe.ordinary = false
            case 1: unsafe.tabs[0].split = true
            case 2: unsafe.tabs = []
            default: unsafe.name = "Python code"
            }
            #expect(space(2, groups: [a, unsafe]).cleanupSuggestions.isEmpty)
        }
        let browser = FakeBrowser(start), app = organizer(browser, CounterModel())
        await app.check(.refresh) { present }
        let proposal = try #require(app.space?.cleanupSuggestions.first)
        #expect(proposal.destination == a)
        var state = Readiness()
        state.busyMembers = ["t5"]
        await browser.ready(state)
        let blocked = await app.merge(proposal) { present }
        #expect(!blocked)
        await browser.ready(Readiness())
        var changed = start
        changed.groups[1].tabs[0].identity = "another page"
        await browser.replace(changed)
        let stale = await app.merge(proposal) { present }
        #expect(!stale)
        #expect(await browser.writes.isEmpty)
    }
}

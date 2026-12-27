import Foundation
import Testing
@testable import TabfoldCore

/// In a collapsed group, the page someone is reading would vanish from the sidebar. Tabfold 1.1 dropped such a tab
/// for good and said Luna had found no match. Now it follows once the person looks at something else.
@Suite("The tab in use") @MainActor
struct TabInUseTests {
    /// Some loose tabs and one group. The person is on the last tab unless they are said to be on another one.
    private func reading(_ count: Int, on active: Int? = nil, collapsed: Bool = true) -> Space {
        space(count, groups: [group("g", "Music", [tab(90), tab(91)], collapsed: collapsed)]).looking(at: "t\(active ?? count)")
    }

    /// Two loose tabs, then some more that open while the person watches. An hour later Luna has a look.
    private func looked(_ browser: FakeBrowser, _ model: CounterModel, _ clock: Clock, _ count: Int = 3, on active: Int? = nil,
                        store: LocalStore? = nil, prepare: (Organizer) async -> Void = { _ in }) async -> Organizer {
        let app = organizer(browser, model, clock, store: store)
        await prepare(app)
        await app.check(.refresh) { clock.presence }
        await browser.replace(reading(count, on: active))
        for seconds in [100.0, 3700] {
            clock.seconds = seconds
            await app.check(.automatic) { clock.presence }
        }
        return app
    }

    /// The person browses on for a while, long enough for the hourly check unless it says otherwise.
    private func browse(_ app: Organizer, _ clock: Clock, minutes: Double = 70) async {
        for _ in 0..<Int(minutes * 2) {
            clock.seconds += 30
            await app.check(.automatic) { present }
        }
    }

    private let found = "Found a group for the tab you were on"

    @Test func itFollowsOnceThePersonMovesOn() async {
        for leaves in [true, false] {
            let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
            let app = await looked(b, m, c)
            var announced: [String] = []
            app.didGroup = { announced.append($0) }
            #expect(await m.reviews.count == 1)
            // It takes hours, and Luna isn't asked again.
            for _ in 1...480 {
                await browse(app, c, minutes: 0.5)
                guard app.phase == .reading(group: "Music") else { Issue.record("\(app.phase) at \(c.seconds)"); break }
            }
            #expect(await m.reviews.count == 1)
            #expect(await b.writes.isEmpty)
            #expect(app.pending == 0 && app.waitingToMove == 0 && app.upcoming == nil)
            // Nobody asked for it, so there's no answer to give either.
            #expect(app.note == nil)
            // Every request shows up in the activity list, even if nothing has moved yet.
            #expect(app.memory.history.map(\.message) == [found] && app.memory.history[0].groups == ["Music"])
            await b.replace(leaves ? reading(3, on: 1) : reading(3, collapsed: false))
            c.seconds += 10
            await app.check(.automatic) { present }
            #expect(await b.live.groups.map(\.members) == [["t90", "t91", "t3"]])
            #expect(await m.reviews.count == 1)
            #expect(app.memory.history.map(\.message) == ["Grouped 1 tab"] && announced == ["Grouped 1 tab"])
            #expect(app.phase == .ready && app.memory.watches.values.allSatisfy(\.pending.isEmpty))
            await app.undo { present }
            #expect(await b.live.order == ["t1", "t2", "t3", "g"])
        }
    }

    /// The menu still has to say what happens next when the person is in another app or away from the Mac.
    @Test func itKeepsWaitingWhileThePersonIsElsewhere() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = await looked(b, m, c)
        for place in [background, absent, locked, present] {
            c.seconds += 1000
            await app.check(.automatic) { place }
            #expect(app.phase == .reading(group: "Music"))
            await app.check(.refresh) { place }
            #expect(app.phase == .reading(group: "Music"))
        }
        // They go to another tab but are in another app when Tabfold looks. Nothing moves behind their back.
        await b.replace(reading(3, on: 1))
        await app.check(.refresh) { background }
        #expect(app.phase == .held && app.waitingToMove == 1)
        #expect(await b.writes.isEmpty)
        await app.check(.automatic) { present }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t3"])
        #expect(await m.reviews.count == 1)
    }

    @Test func everythingElseGoesAheadWithoutIt() async {
        for undone in [false, true] {
            let b = FakeBrowser(reading(2, on: 1)), c = Clock()
            let m = CounterModel([.init(name: "Music", tabs: [3, 5]), .init(name: "Trip", tabs: [1, 4])])
            let app = await looked(b, m, c, 5)
            #expect(await b.live.order == ["g-Trip", "t2", "t5", "g"])
            #expect(await b.live.groups.map(\.members) == [["t90", "t91", "t3"], ["t1", "t4"]])
            #expect(app.memory.history.map(\.message) == ["Grouped 3 tabs"] && app.note == nil)
            #expect(app.phase == .reading(group: "Music"))
            // Someone who undoes this grouping doesn't want the rest of it either.
            if undone {
                await app.undo { present }
                #expect(await b.live.order == ["t1", "t2", "t3", "t4", "t5", "g"])
                #expect(app.phase == .ready && app.pending == 0)
            }
            await b.replace(await b.live.looking(at: "t90"))
            await browse(app, c)
            #expect(await m.reviews.count == 1)
            #expect(await b.live.order == (undone ? ["t1", "t2", "t3", "t4", "t5", "g"] : ["g-Trip", "t2", "g"]))
            #expect(app.memory.history.map(\.message) == (undone ? ["Grouped 3 tabs"] : ["Grouped 1 tab", "Grouped 3 tabs"]))
            while app.canUndo { await app.undo { present } }
            #expect(await b.live.order == ["t1", "t2", "t3", "t4", "t5", "g"])
        }
    }

    @Test func otherNewTabsStillGetTheirLook() async {
        // Luna may find another place for the waiting tab, the same one again, or none.
        for (answer, phase) in [([Suggestion(name: "Trip", tabs: [3, 4])], Phase.ready), ([.init(name: "Music", tabs: [3, 4])], .reading(group: "Music")),
                                ([.init(name: "Trip", tabs: [4, 5])], .ready), ([], .ready)] {
            let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
            let app = await looked(b, m, c)
            await b.replace(reading(5, on: 3))
            c.seconds += 10
            await app.check(.automatic) { present }
            // They're the news now. The tab in use isn't counted, because Luna has already placed it.
            #expect(app.phase == .queued && app.pending == 2 && app.waitingToMove == 0)
            await m.reply(answer)
            c.seconds = 7200
            await app.check(.automatic) { present }
            #expect(await m.reviews.count == 1)
            c.seconds = 7310
            await app.check(.automatic) { present }
            #expect(await m.reviews.count == 2)
            #expect(await m.reviews.last?.tabs.count == 5)
            #expect(app.phase == phase && app.pending == 0)
            // The newer answer is the only one that counts.
            await b.replace(await b.live.looking(at: "t1"))
            await browse(app, c)
            #expect(await m.reviews.count == 2)
            let place = await b.live.groups.first { $0.members.contains("t3") }?.name
            #expect(place == answer.first { $0.tabs.contains(3) }?.name)
        }
    }

    /// Whether it was new or one of the old ones, and whatever Luna says about the others.
    @Test(arguments: [3, 1], [true, false]) func aWaitingTabThatPlaysMusicDoesNotHoldUpTheOthers(_ number: Int, _ related: Bool) async {
        let id = "t\(number)", c = Clock(), b = FakeBrowser(reading(2, on: 1))
        let m = CounterModel([.init(name: "Music", tabs: [number])]), app = organizer(b, m, c)
        if number == 1 { await app.check(.manual) { present } } else { await app.check(.refresh) { present } }
        await b.replace(reading(3, on: number))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.phase == .reading(group: "Music"))
        let earlier = await m.reviews.count
        // It goes on playing in the background while the person opens more tabs.
        await b.replace(reading(6, on: 2))
        await b.ready(Readiness(unavailable: [id]))
        await m.reply(related ? [.init(name: "Trip", tabs: [3, 4])] : [])
        await browse(app, c)
        #expect(await m.reviews.count == earlier + 1)
        #expect(await m.reviews.last?.tabs.contains { $0.id == id } == false)
        #expect(await b.live.groups.map(\.name) == (related ? ["Music", "Trip"] : ["Music"]))
        #expect(app.phase == .held && app.waitingToMove == 1 && app.allBusy)
        // Once it's quiet, it goes where Luna said the first time.
        await b.ready(Readiness())
        await browse(app, c)
        #expect(await b.live.groups[0].members == ["t90", "t91", id])
        #expect(await m.reviews.count == earlier + 1)
    }

    /// One plays on in the background, the other is the page they went to.
    @Test func twoOfThemCanWaitAtOnce() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = await looked(b, m, c)
        await b.replace(reading(4))
        await b.ready(Readiness(unavailable: ["t3"]))
        await m.reply([.init(name: "Music", tabs: [3])])
        await browse(app, c)
        #expect(await m.reviews.map { $0.tabs.map(\.id) } == [["t1", "t2", "t3"], ["t1", "t2", "t4"]])
        // The first one goes as soon as it's quiet, whatever tab they're on. So that's what the menu is about.
        #expect(app.phase == .held && app.waitingToMove == 1 && app.allBusy && app.pending == 0)
        #expect(app.memory.history.map(\.message) == [found, found])
        await b.replace(reading(4, on: 1))
        await browse(app, c, minutes: 3)
        #expect(await b.live.groups[0].members == ["t90", "t91", "t4"])
        #expect(app.phase == .held && app.waitingToMove == 1 && app.allBusy)
        // Each has its own line, and only the one that is settled says so.
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", found])
        await b.ready(Readiness())
        await browse(app, c)
        #expect(await b.live.groups[0].members == ["t90", "t91", "t4", "t3"])
        #expect(await m.reviews.count == 2 && app.memory.history.map(\.message) == ["Grouped 1 tab", "Grouped 1 tab"])
        #expect(app.phase == .ready && app.memory.watches.values.allSatisfy(\.pending.isEmpty))
    }

    /// Luna placed it too, but it was loading when the others moved. The one in use doesn't take its place in line.
    @Test func aBusyTabKeepsItsPlaceInLine() async {
        for leaves in [true, false] {
            let b = FakeBrowser(reading(1)), c = Clock()
            let m = CounterModel([.init(name: "Music", tabs: [2, 3, 4])]) { await b.ready(Readiness(unavailable: ["t2"])) }
            let app = await looked(b, m, c, 4, on: 3)
            #expect(await b.live.groups[0].members == ["t90", "t91", "t4"])
            #expect(app.phase == .queued && app.fresh == ["t2"])
            await b.ready(Readiness())
            if leaves { await b.replace(await b.live.looking(at: "t1")) }
            await browse(app, c, minutes: 0.5)
            #expect(await b.live.groups[0].members.contains("t3") == leaves)
            #expect(app.phase == .queued && app.fresh == ["t2"])
        }
    }

    /// The new tab is what the request was about. The old one the person happens to be on belongs with it.
    @Test func anOldTabInUseFollowsANewOne() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [1, 3])])
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(reading(3, on: 1))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t3"])
        #expect(app.phase == .reading(group: "Music"))
        await b.replace(await b.live.looking(at: "t2"))
        c.seconds += 10
        await app.check(.automatic) { present }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t3", "t1"])
        #expect(await m.reviews.count == 1)
    }

    /// Ardia goes silent after the others have moved, and the person changes something before it answers again.
    @Test func itStaysAfterAPauseEvenIfTheOthersHaveMoved() async {
        for pause in [true, false] {
            let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [2, 3])])
            await b.miss(3, afterWriting: true)
            let app = await looked(b, m, c)
            #expect(await b.writes.count == 1)
            app.configure { if pause { $0.enabled = false } else { $0.preferences = "By color" } }
            c.seconds += 10
            await app.check(.refresh) { present }
            #expect(app.memory.history.map(\.message) == ["Grouped 1 tab"] && app.canUndo)
            #expect(app.phase == (pause ? .paused : .queued) && app.pending == 1)
            app.configure { $0.enabled = true }
            await b.replace(await b.live.looking(at: "t1"))
            c.seconds += 10
            await app.check(.automatic) { present }
            #expect(await b.writes.count == 1)
        }
    }

    /// The tabs usually move in less than a second. That's when someone reaches for Pause.
    @Test(arguments: [FakeBrowser.Moment.moving, .checking], [true, false]) func aChangeOfMindCountsWhileTheTabsMove(_ moment: FakeBrowser.Moment, _ pause: Bool) async {
        for refused in [false, true] {
            let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [2, 3])])
            if refused { await b.stopAfter(0) }
            let app = await looked(b, m, c) { app in
                await b.during(moment) { await MainActor.run { _ = app.configure { if pause { $0.enabled = false } else { $0.excluded = ["other.example"] } } } }
            }
            #expect(await b.writes.count == 1)
            #expect(app.waitingToMove == 0 && app.phase == (pause ? .paused : .queued))
            #expect(app.memory.history.map(\.message) == [!refused ? "Grouped 1 tab" : pause ? "Paused before the tabs could move" : "Your settings changed before the tabs could move"])
            #expect(app.canUndo == !refused)
            await b.stopAfter(nil)
            app.configure { $0.enabled = true }
            await b.replace(await b.live.looking(at: "t1"))
            await browse(app, c, minutes: 2)
            #expect(await b.writes.count == 1)
            #expect(await m.reviews.count == 1)
        }
    }

    // MARK: By hand

    @Test func theAnswerToAClickSaysWhatHappensNext() async {
        for (tabs, moved) in [([3], [String]()), ([2, 3], ["t2"])] {
            let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: tabs)])
            let app = organizer(b, m, c)
            await app.check(.manual) { present }
            #expect(await b.live.groups[0].members == ["t90", "t91"] + moved)
            #expect(app.note == "The tab you’re on joins “Music” when you go to another tab or expand that group.")
            #expect(app.memory.history.map(\.message) == [moved.isEmpty ? found : "Grouped 1 tab"])
            // Clicking again costs no second request.
            for _ in 1...3 { await app.check(.manual) { present } }
            #expect(await m.reviews.count == 1)
            #expect(app.note == Organizer.follows("Music") && app.memory.history.count == 1)
            // The person asked for this one, so not even a pause changes that.
            app.configure { $0.enabled = false }
            #expect(app.phase == .reading(group: "Music") && app.owesMoves)
            await b.replace(await b.live.looking(at: "t1"))
            c.seconds = 86400
            await app.check(.automatic) { present }
            #expect(await b.live.groups[0].members == ["t90", "t91"] + moved + ["t3"])
            #expect(await m.reviews.count == 1)
            #expect(app.phase == .paused && !app.owesMoves && app.note == nil)
            #expect(app.memory.history.allSatisfy { $0.trigger == .manual && $0.moved == 1 } && app.memory.history.count == moved.count + 1)
        }
    }

    /// The screen locks while Luna thinks. Nothing is busy then, and one line in the activity list is enough.
    @Test func aLockedScreenOnlyDelaysTheAnswer() async {
        let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])]) { await MainActor.run { c.presence = locked } }
        let app = organizer(b, m, c)
        await app.check(.manual) { c.presence }
        #expect(app.phase == .reading(group: "Music") && app.waitingToMove == 0 && !app.allBusy)
        #expect(app.memory.history.map(\.message) == ["Found a group for 1 tab"])
        c.presence = present
        c.seconds = 60
        await app.check(.automatic) { c.presence }
        #expect(app.phase == .reading(group: "Music") && app.note == Organizer.follows("Music"))
        #expect(app.memory.history.map(\.message) == [found])
        #expect(await m.reviews.count == 1)
    }

    /// Ardia goes silent just as the last tab follows the others. The request already has its line.
    @Test func aLostReplyAboutTheLastTabAddsNoLine() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [2, 3])])
        let app = await looked(b, m, c)
        await b.replace(await b.live.looking(at: "t1"))
        await b.miss(3, afterWriting: true)
        c.seconds += 10
        await app.check(.automatic) { present }
        #expect(await b.writes.count == 2)
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab"])
        c.seconds += 10
        await app.check(.refresh) { present }
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", "Grouped 1 tab"] && app.memory.undos.count == 2)
    }

    /// What was promised by hand holds while other tabs get their look, whatever Luna says about those.
    @Test func openingMoreTabsDoesNotBreakThePromise() async {
        for answer in [[Suggestion](), [.init(name: "Trip", tabs: [3, 4])], [.init(name: "Music", tabs: [3, 4])]] {
            let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
            let app = organizer(b, m, c)
            await app.check(.manual) { present }
            await b.replace(await b.live.adding(tab(4)).adding(tab(5)))
            await m.reply(answer)
            await browse(app, c)
            // Luna isn't asked about that tab again.
            #expect(await m.reviews.map { $0.tabs.map(\.id) } == [["t1", "t2", "t3"], ["t1", "t2", "t4", "t5"]])
            #expect(app.phase == .reading(group: "Music") && app.owesMoves)
            app.configure { $0.enabled = false }
            await b.replace(await b.live.looking(at: "t1"))
            await browse(app, c, minutes: 2)
            #expect(await b.live.groups[0].members.contains("t3"))
            #expect(await m.reviews.count == 2)
        }
    }

    /// One of the tabs they asked for starts to play while Luna thinks. It used to be left behind without a word.
    @Test(arguments: [Mode.manual, .automatic]) func aBusyTabAskedForByHandFollowsTheOthers(_ mode: Mode) async {
        let b = FakeBrowser(reading(3)), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: [1, 2, 3])]) { await b.ready(Readiness(unavailable: ["t2"])) }
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t1"])
        #expect(app.phase == .held && app.waitingToMove == 1 && app.allBusy && app.owesMoves)
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab"])
        // Another click doesn't make it any quieter. Luna has said where it goes, so it doesn't cost anything either.
        for seconds in [30.0, 40] {
            c.seconds = seconds
            await app.check(mode) { present }
            #expect(app.waitingToMove == 1 && app.allBusy && app.note == Organizer.follows("Music"))
        }
        await b.ready(Readiness())
        c.seconds = 60
        await app.check(mode) { present }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t1", "t2"])
        // The one they're on still waits, and the answer goes on saying so.
        #expect(app.phase == .reading(group: "Music") && app.note == Organizer.follows("Music"))
        #expect(await m.reviews.count == 1)
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", "Grouped 1 tab"])
    }

    /// They undo the grouping, or change what Luna is told, before the last tab of it is quiet.
    @Test(arguments: [true, false]) func aBusyTabStaysIfThePersonChangesTheirMind(_ undone: Bool) async {
        let b = FakeBrowser(reading(3)), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: [1, 2])]) { await b.ready(Readiness(unavailable: ["t2"])) }
        let app = organizer(b, m, c)
        if !undone { await b.during(.moving) { await MainActor.run { _ = app.configure { $0.excluded = ["other.example"] } } } }
        await app.check(.manual) { present }
        #expect(await b.live.groups[0].members == ["t90", "t91", "t1"])
        #expect(app.owesMoves == undone)
        if undone { await app.undo { present } }
        await b.ready(Readiness())
        for seconds in [60.0, 70] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups[0].members == (undone ? ["t90", "t91"] : ["t90", "t91", "t1"]))
        #expect(app.phase == .ready && !app.owesMoves)
    }

    /// Luna finds something for other tabs later on. The tab they asked about still follows, so the answer goes on saying so.
    @Test func aLaterGroupingLeavesTheAnswerAboutTheTabInUse() async {
        let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.note == Organizer.follows("Music"))
        await b.replace(await b.live.adding(tab(4)).adding(tab(5)))
        await m.reply([.init(name: "Trip", tabs: [3, 4])])
        for seconds in [900.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups.map(\.name) == ["Music", "Trip"])
        #expect(app.note == Organizer.follows("Music"))
        await b.replace(await b.live.looking(at: "t1"))
        c.seconds = 3720
        await app.check(.automatic) { present }
        #expect(app.note == nil)
    }

    /// Ardia goes quiet after Luna has answered. Only then does something still come of the click.
    @Test func anAnswerSaysWhetherAnythingComesOfTheClick() async {
        let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])]) { await b.miss(1) }
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.phase == .issue("No answer") && app.note == Organizer.follows("Music"))
        await app.check(.refresh) { present }
        #expect(app.phase == .reading(group: "Music") && app.note == Organizer.follows("Music"))
        // The next click doesn't even get to read the tabs. The old plan is no answer to that.
        await b.miss(1)
        await app.check(.manual) { present }
        #expect(app.note == "Ardia didn’t answer, so nothing moved. Try again in a moment.")
        // More tabs than fit into the request stay part of the answer.
        let many = FakeBrowser(space(70)), model = CounterModel([.init(name: "Docs", tabs: [1, 2])]) { await many.miss(1) }
        let other = organizer(many, model, c)
        await other.check(.manual) { present }
        #expect(other.note == "6 more tabs didn’t fit into this request. Organize again to include them.")
    }

    /// A click has left two plans: one for the tab in use, and one for a tab that played. Now both can go ahead.
    private func twoLeft(_ c: Clock) async -> (FakeBrowser, CounterModel, Organizer) {
        let b = FakeBrowser(reading(5, on: 1))
        let m = CounterModel([.init(name: "Music", tabs: [1]), .init(name: "Docs", tabs: [2, 3, 4])]) { await b.ready(Readiness(unavailable: ["t4"])) }
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(await b.live.groups.map(\.members) == [["t90", "t91"], ["t2", "t3"]])
        #expect(app.note == Organizer.follows("Music") && app.waitingToMove == 1)
        await b.replace(await b.live.looking(at: "t5"))
        await b.ready(Readiness())
        c.seconds = 5
        return (b, m, app)
    }

    /// The next click moves both, but Ardia goes quiet on the way. The answer used to be that nothing had moved, even if something had.
    @Test(arguments: [1, 3, 4]) func aClickIsHonestWhenArdiaGoesQuiet(_ answers: Int) async {
        let c = Clock(), (b, m, app) = await twoLeft(c)
        // Ardia is asked before the click, before and after the first plan, then before and after the second one.
        await b.miss(3, after: answers)
        await app.check(.manual) { present }
        #expect(await b.live.groups.map(\.members) == [["t90", "t91"] + (answers > 1 ? ["t1"] : []), ["t2", "t3"] + (answers > 3 ? ["t4"] : [])])
        #expect(app.note == [1: "Ardia didn’t answer, so nothing moved. Try again in a moment.",
                             4: "Ardia stopped answering before Tabfold could check the result. It looks again as soon as it can."][answers])
        #expect(app.phase == .issue("No answer"))
        await b.miss(0)
        for seconds in [25.0, 45] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups.map(\.members) == [["t90", "t91", "t1"], ["t2", "t3", "t4"]])
        #expect(app.note == nil && !app.owesMoves && app.memory.undos.count == 3)
        #expect(await m.reviews.count == 1)
    }

    /// They change their wishes while the first one moves. The second one was dropped and came right back.
    @Test func aChangeOfMindDuringAClickEndsTheOtherPlan() async {
        let c = Clock(), (b, _, app) = await twoLeft(c)
        await b.during(.moving) { await MainActor.run { _ = app.configure { $0.preferences = "Keep them apart" } } }
        await app.check(.manual) { present }
        #expect(app.note == nil && !app.owesMoves)
        for seconds in [25.0, 45] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups.map(\.members) == [["t90", "t91", "t1"], ["t2", "t3"]])
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", "Grouped 2 tabs"])
    }

    /// Ardia went quiet before Tabfold could check the last grouping. What is left of it, or has to be tried again, is no answer to
    /// a click that got nowhere.
    @Test(arguments: [true, false]) func whatIsLeftOfAnOlderGroupingDoesNotAnswerAClick(_ byHand: Bool) async {
        let b = FakeBrowser(space(0)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [1]), .init(name: "Docs", tabs: [2, 3])])
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(reading(5, on: 1))
        await b.miss(3, afterWriting: true)
        if byHand { await app.check(.manual) { present } } else {
            await b.stopAfter(0)
            for seconds in [100.0, 3700] {
                c.seconds = seconds
                await app.check(.automatic) { present }
            }
        }
        #expect(await b.writes.count == 1)
        c.seconds += 60
        await b.hideState(true)
        await app.check(.manual) { present }
        #expect(await m.reviews.count == 1)
        #expect(app.note == "Ardia didn’t answer, so nothing moved. Try again in a moment.")
        #expect(app.waitingToMove == (byHand ? 0 : 2))
    }

    /// While the plan waits, they close tabs that didn't fit into the request, or Luna sees the last one by herself.
    @Test(arguments: [false, true]) func whatDidNotFitOnlyCountsWhileItIsTrue(_ groups: Bool) async {
        let b = FakeBrowser(space(67)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1, 2])]) { await b.ready(Readiness(unavailable: ["t1", "t2"])) }
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.note == "3 more tabs didn’t fit into this request. Organize again to include them.")
        await b.replace(await b.live.excluding(["site66.example", "site67.example"]))
        await app.check(.refresh) { present }
        #expect(app.note == "1 more tab didn’t fit into this request. Organize again to include it.")
        // The plan that waited goes ahead. That changes nothing about the last one.
        await b.ready(Readiness())
        c.seconds = 300
        await app.check(.automatic) { present }
        #expect(await b.live.groups.map(\.members) == [["t1", "t2"]])
        #expect(app.note == "1 more tab didn’t fit into this request. Organize again to include it.")
        // A new tab brings the next look an hour later, and this time there's room for both.
        await m.reply(groups ? [.init(name: "Trip", tabs: [1, 64])] : [])
        await b.replace(await b.live.adding(tab(70)))
        for seconds in [320.0, 4000] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.last?.ids.isSuperset(of: ["t65", "t70"]) == true)
        #expect(app.memory.history.first?.message == (groups ? "Grouped 2 tabs" : "No clear matches") && app.memory.history.first?.trigger == .hourly)
        #expect(app.note == nil)
    }

    /// The rest of a large window is no news anymore once they have read it, or once something newer has happened.
    @Test(arguments: ["they close the menu", "Ardia is silent", "a grouping"]) func whatDidNotFitIsOnlyNewsOnce(_ then: String) async {
        let b = FakeBrowser(space(140)), c = Clock(), m = CounterModel(), app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.note == "Luna found no clear matches among 64 tabs. 76 more tabs didn’t fit into this request. Organize again to include them.")
        switch then {
        case "they close the menu": app.clearNote()
        case "Ardia is silent":
            await b.miss(1)
            await app.check(.manual) { present }
        default:
            await b.replace(await b.live.adding(tab(150)))
            await m.reply([.init(name: "Trip", tabs: [1, 64])])
            for seconds in [20.0, 4000] {
                c.seconds = seconds
                await app.check(.automatic) { present }
            }
            #expect(app.memory.history.first?.message == "Grouped 2 tabs")
        }
        #expect(app.note == (then == "Ardia is silent" ? "Ardia didn’t answer, so nothing moved. Try again in a moment." : nil))
    }

    /// The plan has to wait, and there were more tabs than fit into the request. Only the newest request knows how many.
    @Test func aPlanThatWaitsStillSaysWhatDidNotFit() async {
        let b = FakeBrowser(space(100)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1, 2])]) { await b.ready(Readiness(unavailable: ["t1", "t2"])) }
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.phase == .held && app.allBusy)
        #expect(app.note == "36 more tabs didn’t fit into this request. Organize again to include them.")
        // Luna has seen the others, so the next request starts with the ones that didn't fit.
        #expect(app.fresh == ["t1", "t2"])
        await m.reply([])
        c.seconds = 10
        await app.check(.manual) { present }
        #expect(await m.reviews.last?.tabs.map(\.id).suffix(36) == (65...100).map { "t\($0)" })
        #expect(app.note == "Luna found no clear matches among 64 tabs. 2 tabs were still loading or playing.")
        await b.ready(Readiness())
        c.seconds = 20
        await app.check(.automatic) { present }
        #expect(await b.live.groups.map(\.members) == [["t1", "t2"]])
        #expect(app.note == nil && app.pending == 0)
        #expect(await m.reviews.count == 2)
    }

    /// With music on in the background, each further click used to be a new request about the same tabs.
    @Test func aClickWithMusicOnAsksOnlyOnce() async {
        let b = FakeBrowser(reading(4, on: 3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        await b.ready(Readiness(unavailable: ["t4"]))
        let app = organizer(b, m, c)
        for click in 1...4 {
            c.seconds += 5
            await app.check(.manual) { present }
            #expect(app.note == "1 tab was still loading or playing. " + Organizer.follows("Music"), "\(click)")
        }
        #expect(await m.reviews.count == 1)
        // It's quiet now, and Luna hasn't seen it yet.
        await b.ready(Readiness())
        await app.check(.manual) { present }
        #expect(await m.reviews.map { $0.tabs.count } == [3, 4])
    }

    /// The sentence about the tab they're on is only part of the answer while it's true.
    @Test(arguments: ["skip", "wishes", "page", "site", "tab", "expand", "close", "private"]) func theAnswerStopsWhenItIsNoLongerTrue(_ change: String) async {
        let b = FakeBrowser(reading(4)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3, 4])])
        let app = organizer(b, m, c)
        await b.stopAfter(0)
        await app.check(.manual) { present }
        // One more thing to say, which stays true.
        #expect(app.note == "Ardia didn’t confirm any moves. Check your sidebar.")
        await b.stopAfter(nil)
        await app.check(.manual) { present }
        #expect(app.note == Organizer.follows("Music"))
        var live = await b.live
        switch change {
        case "skip": app.configure { $0.excluded = ["site4.example"] }
        case "wishes": app.configure { $0.preferences = "By color" }
        case "page": await b.turnPage("t4")
        case "site": live.tabs[live.tabs.count-1].site = "other.example"; await b.replace(live)
        case "tab": await b.replace(live.looking(at: "t1"))
        case "expand": live.groups[0].collapsed = false; await b.replace(live)
        case "close": app.park(.waiting)
        default: live.focused = false; await b.replace(live)
        }
        if change != "close" { await app.check(.refresh) { background } }
        #expect(app.note == (change == "private" ? Organizer.follows("Music", elsewhere: true) : nil))
        #expect(app.note?.contains("The tab you’re on") != true)
    }

    @Test func aClickHoursLaterIsANewQuestion() async {
        let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        c.seconds = 7200
        await app.check(.manual) { present }
        #expect(await m.reviews.count == 2)
        #expect(app.phase == .reading(group: "Music"))
        // So is one after they have gone on to another page in that tab.
        var live = reading(3)
        live.tabs[2].title = "Another page"
        live.tabs[2].identity = "another page"
        await b.replace(live)
        await m.reply([])
        await app.check(.manual) { present }
        #expect(await m.reviews.count == 3)
        #expect(app.note == "Luna found no clear matches among 3 tabs." && app.phase == .ready)
    }

    // MARK: When it can't follow anymore

    @Test func anotherPageOnThatSiteGetsItsOwnLook() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = await looked(b, m, c)
        var live = reading(3)
        live.tabs[2].title = "Another page"
        live.tabs[2].identity = "another page"
        await b.replace(live)
        for _ in 1...300 {
            await browse(app, c, minutes: 0.5)
            guard app.phase == .reading(group: nil) else { Issue.record("\(app.phase) at \(c.seconds)"); break }
        }
        #expect(await m.reviews.count == 1)
        // Back on the first page, the old answer is good again.
        await b.replace(reading(3))
        await app.check(.refresh) { present }
        #expect(app.phase == .reading(group: "Music"))
        await b.replace(live.looking(at: "t1"))
        await browse(app, c, minutes: 1.5)
        #expect(await m.reviews.count == 2)
        #expect(await b.live.groups[0].members == ["t90", "t91", "t3"])
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", "The tabs changed before they could move"])
    }

    /// The menu promises another look, so the tab has to be in line for one, new or not.
    @Test(arguments: [true, false]) func anotherPageInAnOldTabGetsItsOwnLookToo(_ byHand: Bool) async {
        let b = FakeBrowser(reading(byHand ? 3 : 2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: byHand ? [1] : [1, 3])])
        let app = byHand ? organizer(b, m, c) : await looked(b, m, c, on: 1)
        if byHand { await app.check(.manual) { present } }
        #expect(app.phase == .reading(group: "Music"))
        await b.turnPage("t1")
        await browse(app, c, minutes: 150)
        #expect(app.phase == .reading(group: nil) && app.pending == 0)
        #expect(await m.reviews.count == 1)
        await b.replace(await b.live.looking(at: "t2"))
        await app.check(.refresh) { present }
        // The old plan is no good for this page, so nothing is about to move.
        #expect(app.waitingToMove == 0 && app.phase == .queued && app.pending == 1)
        await m.reply([.init(name: "Music", tabs: [1])])
        await browse(app, c)
        #expect(await m.reviews.count == 2)
        #expect(await b.live.groups[0].members.contains("t1"))
    }

    /// Nobody looks at it again during a pause, or after the person has taken it out of a group.
    @Test(arguments: [true, false]) func theMenuPromisesNoLookThatWontCome(_ paused: Bool) async {
        let b = FakeBrowser(space(2, groups: [group("g", "Music", [tab(90), tab(91), tab(3)], collapsed: true)])), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: [3])]), app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(reading(3))
        await app.check(.manual) { present }
        #expect(app.phase == .reading(group: "Music"))
        if paused { app.configure { $0.enabled = false } }
        await b.turnPage("t3")
        await browse(app, c, minutes: 0.5)
        #expect(app.phase == (paused ? .paused : .ready) && app.pending == 0 && app.note == nil)
        await b.replace(await b.live.looking(at: "t1"))
        await browse(app, c, minutes: 150)
        #expect(await m.reviews.count == 1)
        #expect(await b.live.order == ["t1", "t2", "t3", "g"])
    }

    enum Change: CaseIterable { case renamed, pinned, removed, closed, closedWindow, wishes, skipped, paused }

    @Test(arguments: Change.allCases, [false, true]) func aPlanWithNowhereToGoIsDropped(_ change: Change, _ partly: Bool) async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock()
        let m = CounterModel(partly ? [.init(name: "Music", tabs: [2, 3])] : [.init(name: "Music", tabs: [3])])
        let app = await looked(b, m, c)
        #expect(app.phase == .reading(group: "Music"))
        let before = await b.live
        var live = before
        switch change {
        case .renamed: live.groups[0].name = "Songs"
        case .pinned: live.groups[0].ordinary = false; live.groups[0].available = false
        case .removed: live.groups = []; live.order.removeAll { $0 == "g" }
        case .closed: live.tabs.removeAll { $0.id == "t3" }; live.order.removeAll { $0 == "t3" }
        case .closedWindow: live = Space(window: "w2", profile: "p1", tabs: [tab(40, active: true)])
        case .wishes: app.configure { $0.preferences = "By color" }
        case .skipped: app.configure { $0.excluded = ["site3.example"] }
        case .paused: app.configure { $0.enabled = false }
        }
        await b.replace(live.looking(at: live.tabs[0].id))
        c.seconds += 10
        await app.check(.automatic) { present }
        let reason = switch change {
        case .closedWindow: "The window closed before the tabs could move"
        case .wishes, .skipped: "Your settings changed before the tabs could move"
        case .paused: "Paused before the tabs could move"
        default: "The tabs changed before they could move"
        }
        // If the others have moved already, the activity list has a line about this request.
        #expect(app.memory.history.map(\.message) == [partly ? "Grouped 1 tab" : reason])
        #expect(await b.writes.count == (partly ? 1 : 0))
        // The tab can still get a new look if it's there. So can the one in the new window.
        let gone = [.closed, .skipped].contains(change)
        #expect(app.waitingToMove == 0 && app.pending == (gone ? 0 : 1))
        #expect(app.phase == (change == .paused ? .paused : gone ? .ready : .queued))
    }

    /// Luna's answer comes while the person is in another app. The menu used to promise that the tab moves when they come back.
    @Test(arguments: [true, false]) func comingBackIsNotEnoughForTheTabInUse(_ alone: Bool) async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: alone ? [3] : [2, 3])]) { await MainActor.run { c.presence = background } }
        let app = await looked(b, m, c)
        #expect(await b.writes.isEmpty)
        #expect(app.phase == (alone ? .reading(group: "Music") : .held) && app.waitingToMove == (alone ? 0 : 1) && (!alone || app.pending == 0))
        c.presence = present
        await browse(app, c, minutes: 5)
        #expect(await b.live.groups[0].members == ["t90", "t91"] + (alone ? [] : ["t2"]))
        #expect(app.phase == .reading(group: "Music") && app.waitingToMove == 0)
        await b.replace(await b.live.looking(at: "t1"))
        await browse(app, c, minutes: 1)
        #expect(await b.live.groups[0].members.contains("t3"))
        #expect(await m.reviews.count == 1)
    }

    /// Luna has placed two more tabs, and they only wait for something else. The menu used to say that Luna still has to look at them.
    @Test(arguments: [true, false]) func aFinishedPlanForOtherTabsIsTheNews(_ leaves: Bool) async {
        let b = FakeBrowser(reading(3)), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: [3])]) {
            guard await MainActor.run(body: { c.seconds > 1000 }) else { return }
            if leaves { await MainActor.run { c.presence = background } } else { await b.ready(Readiness(unavailable: ["t4", "t5"])) }
        }
        let app = organizer(b, m, c)
        await app.check(.manual) { c.presence }
        #expect(app.phase == .reading(group: "Music"))
        await b.replace(await b.live.adding(tab(4)).adding(tab(5)))
        await m.reply([.init(name: "Trip", tabs: [3, 4])])
        for seconds in [900.0, 3700, 3710] {
            c.seconds = seconds
            await app.check(.automatic) { c.presence }
        }
        #expect(await m.reviews.count == 2)
        #expect(app.phase == .held && app.waitingToMove == 2 && app.allBusy == !leaves)
        // The answer to their click is still true.
        #expect(app.note == Organizer.follows("Music"))
        c.presence = present
        await b.ready(Readiness())
        c.seconds += 10
        await app.check(.automatic) { present }
        #expect(await b.live.groups.map(\.name) == ["Music", "Trip"])
        #expect(app.phase == .reading(group: "Music"))
        #expect(await m.reviews.count == 2)
    }

    @Test(arguments: [true, false]) func aRestartOnlyCostsANewLook(_ byHand: Bool) async throws {
        let b = FakeBrowser(reading(byHand ? 3 : 2, on: byHand ? 3 : 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let first = byHand ? organizer(b, m, c) : await looked(b, m, c)
        if byHand { await first.check(.manual) { present } }
        #expect(first.phase == .reading(group: "Music"))
        let app = organizer(b, m, c, initial: try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(first.memory)))
        await browse(app, c, minutes: 0.5)
        #expect(app.pending == 1 && app.phase == .queued)
        #expect(app.memory.history.map(\.message) == [found])
        await b.replace(reading(3, on: 1))
        await browse(app, c)
        #expect(await m.reviews.count == 2)
        #expect(await b.live.groups[0].members == ["t90", "t91", "t3"])
        #expect(app.memory.history.map(\.message) == ["Grouped 1 tab", found])
    }

    /// Ardia puts the tab back but doesn't say so. The last tab of that grouping used to move all the same, and the line still counted.
    @Test(arguments: [true, false]) func anUndoWithoutAReplyIsSettledLater(_ worked: Bool) async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place), b = FakeBrowser(reading(2, on: 1)), c = Clock()
        let m = CounterModel([.init(name: "Music", tabs: [2, 3])]), app = await looked(b, m, c, store: store)
        if !worked { await b.stopAfter(0) }
        await b.miss(3, afterWriting: true)
        await app.undo { present }
        #expect(app.note == "Ardia didn’t confirm the undo. Check your sidebar before trying again.")
        #expect(app.canUndo && app.memory.history.map(\.undone) == [nil])
        // While it restarts, Ardia has no windows for a moment. That says nothing about the tabs.
        let live = await b.live
        await b.replace(Space(window: "w2", profile: "p1", tabs: [tab(40, active: true)]))
        await app.check(.refresh) { present }
        #expect(app.note == "Ardia didn’t confirm the undo. Check your sidebar before trying again." && app.memory.undos.count == 1)
        await b.replace(live)
        await app.check(.refresh) { present }
        #expect(app.note == (worked ? "Put 1 tab back." : "Ardia left the tabs where they were. Check your sidebar before trying again."))
        #expect(app.canUndo == !worked && app.memory.history.map(\.undone) == [worked ? true : nil])
        // Quitting now doesn't bring the button back.
        #expect(try store.read().undos.count == (worked ? 0 : 1))
        // Either way, they don't want the rest of it.
        await b.stopAfter(nil)
        await b.replace(live.looking(at: "t1"))
        await browse(app, c)
        #expect(await b.live.groups[0].members == ["t90", "t91"] + (worked ? [] : ["t2"]))
        #expect(await m.reviews.count == 1)
    }

    /// Nothing seems to have happened, so they press Undo again.
    @Test(arguments: [true, false]) func aSecondPressKnowsWhatBecameOfTheFirst(_ worked: Bool) async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place), b = FakeBrowser(space(5)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1, 2])])
        let app = organizer(b, m, c, store: store)
        await app.check(.manual) { present }
        await m.reply([.init(name: "Trip", tabs: [1, 2])])
        c.seconds = 10
        await app.check(.manual) { present }
        let entry = try #require(app.latest?.entry)
        if !worked { await b.stopAfter(0) }
        await b.miss(3, afterWriting: true)
        await app.undo(entry) { present }
        #expect(app.note == "Ardia didn’t confirm the undo. Check your sidebar before trying again.")
        await b.stopAfter(nil)
        await app.undo(entry) { present }
        #expect(app.note == "Put 2 tabs back.")
        #expect(await b.live.groups.map(\.name) == ["Docs"])
        #expect(await b.writes.count == (worked ? 3 : 4))
        #expect(app.memory.history.map(\.undone) == [true, nil])
        // Another line's button is about that line, whatever happened to the one before.
        await b.miss(3, afterWriting: true)
        let older = try #require(app.latest?.entry)
        await app.undo(older) { present }
        await app.undo(entry) { present }
        #expect(app.note == "Those tabs have already moved or closed.")
        #expect(try store.read().history.map(\.undone) == [true, true])
    }

    /// New tabs are still loading beside the one that has its group already. The menu says when their look comes.
    @Test func busyTabsBesideTheTabInUseHaveATimeToo() async {
        let b = FakeBrowser(reading(3)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [3])])
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await app.check(.manual) { present }
        #expect(app.phase == .reading(group: "Music") && app.upcoming == nil && !app.allBusy)
        await b.replace(await b.live.adding(tab(4)).adding(tab(5)))
        await b.ready(Readiness(unavailable: ["t4", "t5"]))
        for seconds in [1000.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.count == 1)
        #expect(app.pending == 2 && app.allBusy && app.upcoming != nil)
        await b.ready(Readiness())
        c.seconds = 3720
        await app.check(.automatic) { present }
        #expect(await m.reviews.map { $0.tabs.map(\.id) } == [["t1", "t2", "t3"], ["t1", "t2", "t4", "t5"]])
    }

    /// Someone who undoes a grouping doesn't want to find the last tab of it in that group an hour later.
    @Test func anUndoAlsoCountsForTheTabThatWasToFollow() async {
        let b = FakeBrowser(reading(2, on: 1)), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [2, 3])])
        let app = await looked(b, m, c)
        #expect(app.phase == .reading(group: "Music"))
        await app.undo { present }
        #expect(app.phase == .ready && app.note == "Put 1 tab back.")
        await b.replace(reading(4, on: 1))
        await m.reply([.init(name: "Music", tabs: [2])])
        await browse(app, c)
        #expect(await m.reviews.last?.tabs.map(\.id) == ["t1", "t4"])
        #expect(await b.live.groups[0].members == ["t90", "t91", "t4"])
    }
}

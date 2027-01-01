import Foundation
import Testing
@testable import TabfoldCore

/// Every status the menu would have shown.
@MainActor private final class StatusLog {
    private let app: Organizer
    var phases: [Phase] = []
    init(_ app: Organizer) { self.app = app; follow() }
    private func follow() {
        withObservationTracking { _ = app.phase } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.phases.append(self.app.phase)
                self.follow()
            }
        }
    }
}

@Suite("End-to-end activity gate") @MainActor
struct OrganizerTests {
    @Test func fullDayAwayNoScansNoAI() async {
        let b = FakeBrowser(space(2)), m = CounterModel(), c = Clock()
        let app = organizer(b, m, c)
        await app.check(.refresh) { background }
        await b.replace(space(7))
        c.seconds = 100
        await app.check(.automatic) { present }
        #expect(app.pending == 5)
        let initialReads = await b.reads
        for i in 1...8640 {
            c.seconds = 100 + Double(i*10)
            await app.check(.automatic) { i.isMultiple(of: 2) ? absent : background }
        }
        #expect(await b.reads == initialReads)
        #expect(await m.reviews.isEmpty)
        #expect(await b.writes.isEmpty)
        #expect(app.memory.attempts.isEmpty)
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
        #expect(app.pending == 0)
        c.seconds += 7200
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
    }

    @Test func aFullDayOfUnchangedActivityDoesNotCallLuna() async {
        let b = FakeBrowser(space(10)), m = CounterModel(), c = Clock()
        let app = organizer(b, m, c)
        for h in 0...24 {
            c.seconds = Double(h * 3600)
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.isEmpty)
        #expect(await b.writes.isEmpty)
    }

    @Test func noCallsDuringPlaybackEvenIfEngaged() async {
        let b = FakeBrowser(space(2)), m = CounterModel(), c = Clock()
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        c.seconds = 100
        await app.check(.automatic) { present }
        for (offset, block) in [Readiness.Block.playing, .fullScreen, .loading, .hidden].enumerated() {
            await b.ready(Readiness(block))
            c.seconds = 4000 + Double(offset)
            await app.check(.automatic) { present }
            #expect(app.phase == .blocked(block))
        }
        #expect(await m.reviews.isEmpty)
        #expect(app.pending == 4)
        await b.ready(Readiness())
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
        #expect(app.memory.history.first?.trigger == .burst)
    }

    @Test func pausedAndRefreshingCannotCallAI() async {
        let b = FakeBrowser(space(2)), m = CounterModel(), c = Clock()
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(10))
        for seconds in [5000.0, 5300] {
            c.seconds = seconds
            await app.check(.refresh) { present }
        }
        app.configure { $0.enabled = false }
        await app.check(.automatic) { present }
        #expect(app.phase == .paused)
        #expect(await m.reviews.isEmpty)
    }

    /// Reading the sidebar takes a moment. Someone who leaves in that moment is away.
    @Test func leavingAtTheLastMomentCounts() async {
        nonisolated(unsafe) var here = present
        for (left, byHand, asks) in [(background, false, false), (absent, false, false), (locked, false, false), (locked, true, false), (background, true, true)] {
            here = present
            let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
            let app = organizer(b, m, c)
            await app.check(.refresh) { here }
            await b.replace(space(6))
            c.seconds = 100
            await app.check(.automatic) { here }
            c.seconds = 130
            await b.whenAsked { here = left }
            await app.check(byHand ? .manual : .automatic) { here }
            #expect(await m.reviews.isEmpty != asks)
            #expect(app.memory.attempts.isEmpty != asks)
        }
        // The same goes for the moment before the tabs move.
        for left in [background, locked] {
            here = present
            let b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel([.init(name: "Docs", tabs: [1,3])]) { await b.whenAsked { here = left } }
            let app = organizer(b, m, c)
            await app.check(.refresh) { here }
            await b.replace(space(6))
            for seconds in [100.0, 130] {
                c.seconds = seconds
                await app.check(.automatic) { here }
            }
            #expect(await m.reviews.count == 1)
            #expect(await b.writes.isEmpty)
            #expect(app.phase == .held && app.waitingToMove == 2)
        }
    }

    // MARK: Plans that have to wait

    /// In 1.1 a finished answer was thrown away as soon as the person looked away. Two of eight went that way.
    @Test func aFinishedPlanWaitsForThePersonToComeBack() async {
        let c = Clock(), b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await MainActor.run { c.presence = background } }
        let app = organizer(b, m, c)
        await app.check(.refresh) { c.presence }
        await b.replace(space(3))
        c.seconds = 100
        await app.check(.automatic) { c.presence }
        c.seconds = 3600
        await app.check(.automatic) { c.presence }
        #expect(await b.writes.isEmpty)
        #expect(app.phase == .held)
        #expect(app.waitingToMove == 2)
        // Still away: nothing happens, and nothing is asked again.
        c.seconds = 3700
        await app.check(.automatic) { c.presence }
        #expect(await b.writes.isEmpty)
        // Back, with one more tab open by now.
        await b.replace(space(4))
        c.seconds = 3800
        c.presence = present
        await app.check(.automatic) { c.presence }
        #expect(await m.reviews.count == 1)
        #expect(await b.live.groups.map(\.name) == ["SDK"])
        #expect(app.phase == .queued && app.waitingToMove == 0 && app.pending == 1)
        #expect(app.memory.history.first?.trigger == .hourly)
    }

    /// The menu counts every request and leads to the activity list, so none may be missing there.
    @Test func aWaitingPlanHasItsLine() async throws {
        // A full list doesn't grow, so its length says nothing about whether there's something to save.
        let older = (1...Memory.historyLimit).map { _ in Entry("No clear matches", when: time(-9000), trigger: .manual) }
        for (groups, words, before) in [([Suggestion(name: "SDK", tabs: [1, 3])], "Found a group for 2 tabs", [Entry]()),
                                        ([.init(name: "SDK", tabs: [1, 3]), .init(name: "Trip", tabs: [2, 4])], "Found groups for 4 tabs", older)] {
            let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: place) }
            let store = LocalStore(directory: place)
            var memory = Memory()
            memory.history = before
            try store.save(memory)
            func lines(_ app: Organizer) -> [Entry] { app.memory.history.filter { $0.trigger == .hourly } }
            let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel(groups) { await MainActor.run { c.presence = background } }
            let app = organizer(b, m, c, store: store)
            await app.check(.refresh) { c.presence }
            await b.replace(space(4))
            for seconds in [100.0, 3700, 3710] {
                c.seconds = seconds
                await app.check(.automatic) { c.presence }
            }
            #expect(lines(app).map(\.message) == [words] && lines(app).map(\.groups) == [groups.map(\.name)])
            // After a restart it's still there, and the new tabs in it are in line for another look.
            let next = organizer(b, m, c, store: store)
            #expect(lines(next).map(\.message) == [words] && next.memory.attempts.count == 1)
            await next.check(.refresh) { background }
            #expect(next.fresh == (groups.count == 1 ? ["t3"] : ["t3", "t4"]))
            c.presence = present
            c.seconds = 3720
            await app.check(.automatic) { c.presence }
            #expect(lines(app).map(\.message) == [groups.count == 1 ? "Grouped 2 tabs" : "Grouped 4 tabs"])
        }
    }

    /// The older request used to vanish without a word.
    @Test func aNewerAnswerEndsAnOlderPlan() async {
        for byHand in [true, false] {
            let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1, 3])]) { await b.ready(Readiness(unavailable: ["t1", "t3"])) }
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            await b.replace(space(3))
            for seconds in [100.0, 3700] {
                c.seconds = seconds
                await app.check(byHand && seconds > 100 ? .manual : .automatic) { present }
            }
            #expect(app.waitingToMove == 2 && app.memory.history.map(\.message) == ["Found a group for 2 tabs"])
            // One more tab, and the person asks for everything at once.
            await b.replace(space(4))
            await b.ready(Readiness())
            await m.reply([.init(name: "Docs", tabs: [2, 3])])
            c.seconds += 10
            await app.check(.manual) { present }
            #expect(await m.reviews.count == 2)
            #expect(app.waitingToMove == 2 && app.memory.history.map(\.message) == ["Found a group for 2 tabs", "A newer answer came before the tabs could move"])
            #expect(app.memory.history.map(\.trigger) == [.manual, byHand ? .manual : .hourly])
            // The answer is about the new request, not about the old one. The status says what it waits for.
            #expect(app.note == nil && app.phase == .held && app.allBusy)
            await b.ready(Readiness())
            c.seconds += 10
            await app.check(.automatic) { present }
            #expect(await b.live.groups.map(\.members) == [["t2", "t3"]])
            #expect(app.memory.history.map(\.message) == ["Grouped 2 tabs", "A newer answer came before the tabs could move"])
        }
    }

    /// The screen locks before the second answer. What became of the first plan is no answer to the second click.
    @Test func theEndOfAnOldPlanIsNotTheAnswer() async {
        for outdated in [true, false] {
            let c = Clock(), b = FakeBrowser(space(3)), m = CounterModel([.init(name: "SDK", tabs: [1, 3])]) { await MainActor.run { c.presence = locked } }
            let app = organizer(b, m, c)
            await app.check(.manual) { c.presence }
            #expect(app.waitingToMove == 2)
            var live = space(4)
            if outdated { live.tabs[2].site = "elsewhere.example" }
            await b.replace(live)
            c.presence = present
            c.seconds = 10
            await app.check(.manual) { c.presence }
            #expect(await m.reviews.count == 2)
            #expect(app.phase == .held && app.note == nil)
            #expect(app.memory.history.map(\.message) == ["Found a group for 2 tabs", outdated ? "The tabs changed before they could move" : "A newer answer came before the tabs could move"])
        }
    }

    /// While a plan is stuck on tabs that play, Luna isn't asked about the next ones. In another window she is.
    @Test func aWaitingPlanOnlyHoldsUpItsOwnWindow() async {
        for elsewhere in [false, true] {
            let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1, 3])]) { await b.ready(Readiness(unavailable: ["t1", "t3"])) }
            var other = Space(window: "w2", profile: "p1", active: "t20", tabs: [tab(20, active: true), tab(21)])
            other.focused = false
            await b.replace(space(2), others: [other])
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            var first = space(3)
            other = other.adding(tab(22))
            await b.replace(first, others: [other])
            for seconds in [100.0, 3700] {
                c.seconds = seconds
                await app.check(.automatic) { present }
            }
            #expect(app.waitingToMove == 2 && app.allBusy)
            await m.reply([])
            first = space(8)
            if elsewhere {
                (first.focused, other.focused) = (false, true)
                await b.replace(other, others: [first])
            } else { await b.replace(first, others: [other]) }
            for i in 1...50 {
                c.seconds = 3700 + Double(i) * 30
                await app.check(.automatic) { present }
            }
            #expect(await m.reviews.map(\.space.window) == (elsewhere ? ["w1", "w2"] : ["w1"]))
            #expect(app.waitingToMove == (elsewhere ? 0 : 2))
        }
    }

    @Test func aPlanWaitsForAVideoAndExpiresAfterHalfAnHour() async {
        for (delay, moves) in [(600.0, true), (1900, false)] {
            let c = Clock(), b = FakeBrowser(space(2))
            let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await b.ready(Readiness(.playing)) }
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            await b.replace(space(3))
            c.seconds = 3600
            await app.check(.automatic) { present }
            c.seconds = 3630
            await app.check(.automatic) { present }
            #expect(app.phase == .blocked(.playing) && app.waitingToMove == 2)
            await b.ready(Readiness())
            c.seconds = 3630 + delay
            await app.check(.automatic) { present }
            #expect(await b.writes.isEmpty != moves)
            // An old answer isn't used, so the tabs get a new look.
            #expect(await m.reviews.count == (moves ? 1 : 2))
            #expect(app.memory.history.contains { $0.message == "The plan expired before the tabs could move" } != moves)
            #expect(app.waitingToMove == (moves ? 0 : 2))
        }
    }

    /// The hour starts when Luna answers. It used to start once her plan was done, so the time in the menu jumped.
    @Test(arguments: ["goes ahead", "expires", "no longer fits"]) func aPlanThatWaitsDoesNotMoveTheNextLook(_ end: String) async {
        let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await MainActor.run { c.presence = background } }
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { c.presence }
        }
        await b.replace(space(4))
        c.seconds = 3800
        await app.check(.refresh) { c.presence }
        #expect(app.phase == .held && app.upcoming == Upcoming(trigger: .hourly, at: time(7300)))
        let next = Upcoming(trigger: .hourly, at: time(end == "goes ahead" ? 7300 : 4300))
        if end == "no longer fits" { await b.turnPage("t1") }
        c.seconds = end == "expires" ? 5600 : 3900
        await app.check(.refresh) { background }
        // If nothing comes of the plan, its tabs only wait the usual ten minutes between two requests.
        #expect(app.phase == (end == "goes ahead" ? .held : .background) && app.upcoming == next)
        c.presence = present
        c.seconds += 10
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == (end == "expires" ? 2 : 1))
        if end != "expires" { #expect(app.phase == .queued && app.upcoming == next) }
    }

    /// Two plans in a row come to nothing. The second one remembered the look of the first, which had just been taken back.
    @Test func twoPlansThatComeToNothingGiveTheHourBack() async {
        let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1, 3])]) { await b.ready(Readiness(unavailable: ["t1", "t3"])) }
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        await b.ready(Readiness())
        c.seconds = 3800
        await app.check(.manual) { present }
        #expect(await m.reviews.count == 2)
        c.seconds = 5700
        await app.check(.refresh) { present }
        #expect(app.memory.history.map(\.message) == ["The plan expired before the tabs could move", "A newer answer came before the tabs could move"])
        #expect(app.memory.watches[space(3).key]?.lastReview == time(0))
    }

    /// The hour goes back only as long as nobody has looked since.
    @Test func anExpiredPlanDoesNotUndoANewerLook() async throws {
        let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1,2])]) { await b.ready(Readiness(unavailable: ["t1", "t2"])) }
        let app = organizer(b, m, c)
        c.seconds = 100
        await app.check(.manual) { present }
        await b.replace(space(4))
        await m.reply([])
        c.seconds = 200
        await app.check(.manual) { present }
        #expect(await m.reviews.map { $0.tabs.map(\.id) } == [["t1", "t2"], ["t3", "t4"]])
        c.seconds = 2000
        await app.check(.refresh) { present }
        #expect(app.memory.history.map(\.message) == ["The plan expired before the tabs could move", "No clear matches"])
        #expect(app.memory.watches[space(4).key]?.lastReview == time(200))
    }

    /// A plan goes ahead while another look is due. That look has to see the sidebar the way it is after the move.
    @Test func aLookWaitsUntilThePlanHasMoved() async {
        let c = Clock(), b = FakeBrowser(space(2)), m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await MainActor.run { c.presence = background } }
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { c.presence }
        }
        await b.replace(space(8))
        c.seconds = 3800
        await app.check(.refresh) { background }
        await m.reply([])
        c.presence = present
        c.seconds = 4400
        await app.check(.automatic) { c.presence }
        #expect(await b.live.groups.map(\.members) == [["t1", "t3"]])
        #expect(await m.reviews.count == 1)
        c.presence = present
        c.seconds = 4420
        await app.check(.automatic) { c.presence }
        #expect(await m.reviews.map { $0.tabs.map(\.id) } == [["t1", "t2", "t3"], ["t2", "t4", "t5", "t6", "t7", "t8"]])
    }

    @Test func aPlanOnlyCountsInItsOwnWindow() async {
        let c = Clock(), b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await MainActor.run { c.presence = background } }
        let app = organizer(b, m, c)
        await app.check(.refresh) { c.presence }
        await b.replace(space(3))
        c.seconds = 100
        await app.check(.automatic) { c.presence }
        c.seconds = 3600
        await app.check(.automatic) { c.presence }
        #expect(app.phase == .held && app.waitingToMove == 2)
        // The person comes back to a different window. Nothing is about to move in that one.
        var first = space(3), other = Space(window: "w2", profile: "p1", active: "t10", tabs: [tab(10, active: true)])
        first.focused = false
        await b.replace(other, others: [first])
        c.seconds = 3610
        c.presence = present
        await app.check(.automatic) { c.presence }
        #expect(app.waitingToMove == 0 && app.phase != .held)
        #expect(await b.writes.isEmpty)
        // Back in the first one, the plan goes ahead without a second request.
        first.focused = true
        other.focused = false
        await b.replace(first, others: [other])
        c.seconds = 3620
        await app.check(.automatic) { c.presence }
        #expect(await b.live.groups.map(\.name) == ["SDK"])
        #expect(await m.reviews.count == 1)
    }

    /// Someone who takes tabs out of a group wants them loose. A plan made before that doesn't know, unless they asked for it.
    @Test func aWaitingPlanRespectsTabsThatWereUngroupedMeanwhile() async {
        for byHand in [false, true] {
            let c = Clock(), b = FakeBrowser(space(2))
            let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await b.ready(Readiness(.playing, unavailable: ["t1", "t3"])) }
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            await b.replace(space(3))
            for seconds in [100.0, 3700] {
                c.seconds = seconds
                await app.check(byHand && seconds > 100 ? .manual : .automatic) { present }
            }
            #expect(app.waitingToMove == 2)
            for live in [space(1, groups: [group("h", "Mine", [tab(2), tab(3)])]), space(3)] {
                await b.replace(live)
                c.seconds += 10
                await app.check(.refresh) { present }
            }
            await b.ready(Readiness())
            c.seconds += 10
            await app.check(.automatic) { present }
            #expect(await b.live.groups.map(\.members) == (byHand ? [["t1", "t3"]] : []))
            #expect(app.memory.history.map(\.message) == [byHand ? "Grouped 2 tabs" : "The tabs changed before they could move"])
            #expect(app.waitingToMove == 0 && app.pending == 0)
        }
    }

    /// A plan can wait for a while. What a tab shows by then is something Luna hasn't seen.
    @Test func aTabThatChangedMeanwhileStillGetsItsLook() async {
        let c = Clock(), b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await b.ready(Readiness(.playing)) }
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(4))
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.waitingToMove == 2)
        // The person goes to another site in a tab that was in the request but not in the plan.
        var live = space(4).looking(at: "t4")
        live.tabs[3].site = "elsewhere.example"
        live.tabs[3].title = "Something else"
        await b.replace(live)
        c.seconds = 3800
        await app.check(.automatic) { present }
        await b.ready(Readiness())
        c.seconds = 3900
        await app.check(.automatic) { present }
        #expect(await b.live.groups.map(\.members) == [["t1", "t3"]])
        #expect(app.pending == 1 && app.fresh == ["t4"])
    }

    /// Ardia goes silent right after it was asked to move the tabs. By the time it answers, the plan is out of date.
    @Test func movesThatFailedAreNotTriedAgainAfterAPauseOrNewWishes() async {
        for (pause, done) in [(true, false), (false, false), (true, true), (false, true)] {
            let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel([.init(name: "SDK", tabs: [1,3])])
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            await b.replace(space(3))
            c.seconds = 100
            await app.check(.automatic) { present }
            if !done { await b.stopAfter(0) }
            await b.miss(4, afterWriting: true)
            c.seconds = 3700
            await app.check(.automatic) { present }
            #expect(await b.writes.count == 1)
            app.configure { if pause { $0.enabled = false } else { $0.preferences = "By color" } }
            await b.stopAfter(nil)
            for mode in [Mode.refresh, .refresh] {
                c.seconds += 10
                await app.check(mode) { present }
            }
            #expect(app.waitingToMove == 0 && app.phase == (pause ? .paused : done ? .ready : .queued))
            app.configure { $0.enabled = true }
            c.seconds += 10
            await app.check(.automatic) { present }
            #expect(await b.writes.count == 1)
            // What did go through is on record all the same.
            #expect(app.memory.history.map(\.message) == [done ? "Grouped 2 tabs" : pause ? "Paused before the tabs could move" : "Your settings changed before the tabs could move"])
            #expect(app.canUndo == done)
        }
    }

    /// Each refusal used to cost another request, every ten minutes for as long as Ardia said no.
    @Test func movesArdiaRefusesDontCostNewRequests() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel([.init(name: "SDK", tabs: [1,3])])
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        await b.stopAfter(0)
        for i in 0..<2880 {
            c.seconds = 100 + Double(i) * 10
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.count == 1)
        #expect(await b.writes.count == 3)
        #expect(app.memory.history.map(\.message) == ["Ardia didn’t confirm any moves. Check your sidebar."])
        #expect(app.pending == 0 && app.phase == .ready && app.note == nil)
        // A tab that opens later still gets its look.
        await b.stopAfter(nil)
        await b.replace(space(4))
        c.seconds += 10
        await app.check(.automatic) { present }
        c.seconds += 3600
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 2)
    }

    /// Ardia may be busy just when a promise is due. That used to end it, although a plan of Tabfold's own gets three tries.
    @Test(arguments: [1, 9]) func aPromiseGetsThreeTries(_ refusals: Int) async {
        let c = Clock(), b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await MainActor.run { c.presence = locked } }
        let app = organizer(b, m, c)
        await app.check(.manual) { c.presence }
        c.presence = present
        await b.stopAfter(0)
        for attempt in 1...6 {
            if attempt > refusals { await b.stopAfter(nil) }
            c.seconds += 20
            await app.check(.automatic) { present }
        }
        #expect(await b.writes.count == (refusals == 1 ? 2 : 3))
        let message = refusals == 1 ? "Grouped 2 tabs" : "Ardia didn’t confirm any moves. Check your sidebar."
        #expect(app.memory.history.map(\.message) == [message] && app.memory.history[0].trigger == .manual)
        #expect(app.note == (refusals == 1 ? nil : message) && !app.owesMoves)
        #expect(await m.reviews.count == 1)
    }

    /// Macs correct their clock now and then, usually by less than a second.
    @Test func aClockSetBackDoesNotEndAPlan() async {
        let c = Clock(), b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await MainActor.run { c.presence = locked } }
        let app = organizer(b, m, c)
        c.seconds = 100
        await app.check(.manual) { c.presence }
        c.seconds = 99
        c.presence = present
        await app.check(.automatic) { c.presence }
        #expect(await b.live.groups.map(\.name) == ["Docs"])
    }

    /// The menu used to promise three tabs after two of them had been closed.
    @Test func theCountFollowsTheTabsThatAreLeft() async {
        let c = Clock(), b = FakeBrowser(space(4))
        let m = CounterModel([.init(name: "Docs", tabs: [1,2,3])]) { await MainActor.run { c.presence = locked } }
        let app = organizer(b, m, c)
        await app.check(.manual) { c.presence }
        #expect(app.phase == .held && app.waitingToMove == 3)
        for (left, moving) in [([2, 3, 4], 2), ([3, 4], 0)] {
            await b.replace(Space(window: "w1", profile: "p1", active: "t4", tabs: left.map { tab($0) }))
            await app.check(.refresh) { background }
            #expect(app.waitingToMove == moving, "\(left)")
        }
        // One tab alone makes no group, so the menu stops talking about it.
        #expect(app.phase == .background)
        c.presence = present
        await app.check(.automatic) { c.presence }
        #expect(await b.writes.isEmpty)
        #expect(app.memory.history.map(\.message) == ["The tabs changed before they could move"])
    }

    @Test func changesMeanwhileOnlyCostTheTabsThatChanged() async {
        let b = FakeBrowser(space(3))
        let m = CounterModel([.init(name: "Docs", tabs: [1,2,3])]) {
            var live = space(4)
            live.tabs[1].site = "elsewhere.example"
            live.tabs[1].title = "Something else"
            await b.replace(live)
        }
        let app = organizer(b, m)
        await app.check(.manual) { present }
        #expect(await b.live.groups.first?.members == ["t1", "t3"])
        #expect(app.latest?.count == 2 && app.note == nil)
    }

    @Test func nothingMovesWhenEveryTabChanged() async {
        let b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "Docs", tabs: [1,2])]) {
            var live = space(4)
            for i in 0...1 { live.tabs[i].site = "elsewhere\(i).example" }
            await b.replace(live)
        }
        let app = organizer(b, m)
        await app.check(.manual) { present }
        #expect(await b.writes.isEmpty)
        #expect(app.memory.undo == nil)
        #expect(app.note == "The tabs changed before they could move.")
        #expect(app.memory.history.map(\.message) == ["The tabs changed before they could move"])
    }

    /// The request was spent, so it leaves a line. The next one used to follow a minute later.
    @Test func aRunThatComesToNothingLeavesALineAndKeepsThePause() async {
        for closes in [false, true] {
            let b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel([.init(name: "Docs", tabs: [1,3])]) {
                var live = space(3)
                if closes { live.window = "w2" }
                for i in 0...2 { live.tabs[i].site = "elsewhere\(i).example" }
                await b.replace(live)
            }
            let app = organizer(b, m, c)
            await app.check(.refresh) { present }
            await b.replace(space(6))
            for i in 0...55 {
                c.seconds = 100 + Double(i) * 10
                await app.check(.automatic) { present }
            }
            #expect(await m.reviews.count == 1)
            #expect(app.memory.history.map(\.message) == [closes ? "The window closed before the tabs could move" : "The tabs changed before they could move"])
            #expect(app.memory.history.first?.trigger == .burst && app.note == nil)
        }
    }

    // MARK: Plans asked for by hand

    /// Each of these used to throw the answer away, although the person had asked for it.
    @Test func aPlanAskedForByHandAlwaysGetsItsTurn() async {
        enum Snag: CaseIterable { case locked, silent, busy, hidden }
        for snag in Snag.allCases {
            let b = FakeBrowser(space(3)), c = Clock()
            let m = CounterModel([.init(name: "Docs", tabs: [1,2])]) {
                switch snag {
                case .locked: await MainActor.run { c.presence = locked }
                case .silent: await b.miss(1)
                case .busy: await b.ready(Readiness(unavailable: ["t1", "t2"]))
                case .hidden:
                    var live = space(3)
                    live.shown = false
                    await b.replace(live)
                }
            }
            let app = organizer(b, m, c)
            await app.check(.manual) { c.presence }
            #expect(await b.writes.isEmpty)
            #expect(app.owesMoves && app.waitingToMove == 2)
            #expect(app.phase == (snag == .silent ? .issue("No answer") : .held))
            // The status says what the plan waits for, unless that's the window it's about.
            #expect(app.note == (snag == .hidden ? "Show that window and profile again, and the tabs move." : nil))
            #expect(app.allBusy == (snag == .busy))
            // A pause stops what is automatic. This isn't.
            app.configure { $0.enabled = false }
            #expect(app.owesMoves)
            c.presence = present
            await b.ready(Readiness())
            await b.replace(space(3))
            c.seconds = 60
            await app.check(.automatic) { c.presence }
            #expect(await b.live.groups.map(\.name) == ["Docs"])
            #expect(await m.reviews.count == 1)
            #expect(app.phase == .paused && !app.owesMoves)
            #expect(app.memory.history.map(\.trigger) == [.manual])
        }
    }

    /// Plans aren't saved, because they hold tab titles. The tabs in this one aren't new, so nothing would ever have looked at them again.
    @Test func aRestartWhileAPlanByHandWaitsCostsOneLook() async throws {
        let b = FakeBrowser(space(3)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await b.ready(Readiness(unavailable: ["t1", "t2"])) }
        let first = organizer(b, m, c)
        await first.check(.manual) { present }
        #expect(first.phase == .held && first.waitingToMove == 2)
        await b.ready(Readiness())
        let next = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, next, c, initial: try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(first.memory)))
        for _ in 1...140 {
            c.seconds += 30
            await app.check(.automatic) { present }
        }
        #expect(await b.live.groups.map(\.members) == [["t1", "t2"]])
        #expect(await next.reviews.count == 1)
        #expect(app.memory.history.map(\.message) == ["Grouped 2 tabs", "Found a group for 2 tabs"])
    }

    @Test func askingAgainForAWaitingPlanCostsNothing() async {
        let b = FakeBrowser(space(3)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m, c)
        await b.ready(Readiness(unavailable: ["t1"]))
        // The first look already leaves out the tab that is playing.
        await app.check(.manual) { present }
        #expect(await m.reviews.map { $0.tabs.count } == [2])
        #expect(await b.live.groups.first?.members == ["t2", "t3"])
        await app.undo { present }
        await b.ready(Readiness())
        c.seconds = 10
        c.presence = present
        let slow = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await b.ready(Readiness(unavailable: ["t1", "t2"])) }
        let again = organizer(b, slow, c)
        await again.check(.manual) { present }
        await again.check(.manual) { present }
        #expect(again.note == nil && again.waitingToMove == 2 && again.allBusy)
        #expect(await slow.reviews.count == 1)
        // With another tab open there is something new to ask. If that fails, the old plan is still there.
        await b.replace(space(4))
        await slow.fail(.model("Limit", wait: 600))
        await again.check(.manual) { present }
        #expect(await slow.reviews.count == 2)
        #expect(again.waitingToMove == 2 && again.trouble?.kind == .model)
        await b.ready(Readiness())
        c.seconds = 20
        await again.check(.automatic) { present }
        #expect(await b.live.groups.map(\.members) == [["t1", "t2"]])
        #expect(await slow.reviews.count == 2)
    }

    @Test func aPauseDropsAutomaticPlansAndNewWishesDropAll() async {
        for pause in [true, false] {
            let b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) { await MainActor.run { c.presence = background } }
            let app = organizer(b, m, c)
            await app.check(.refresh) { c.presence }
            await b.replace(space(6))
            for seconds in [100.0, 130] {
                c.seconds = seconds
                await app.check(.automatic) { c.presence }
            }
            #expect(app.phase == .held)
            app.configure { if pause { $0.enabled = false } else { $0.preferences = "By color" } }
            #expect(app.waitingToMove == 0 && app.phase == (pause ? .paused : .background))
            #expect(app.memory.history.first?.message == (pause ? "Paused before the tabs could move" : "Your settings changed before the tabs could move"))
        }
    }

    // MARK: Grouping, undo and what is remembered

    @Test func groupThenUndoAndRemember() async {
        let b = FakeBrowser(space(2)), c = Clock()
        let m = CounterModel([.init(name: "Docs", tabs: [1,3], icon: .reading)])
        let app = organizer(b, m, c)
        var announcements: [String] = []
        app.didGroup = { announcements.append($0) }
        await app.check(.refresh) { background }
        await b.replace(space(3))
        c.seconds = 15
        await app.check(.automatic) { present }
        c.seconds = 3600
        await app.check(.automatic) { present }
        #expect(app.canUndo)
        let entry = app.memory.history.first
        #expect(entry?.moved == 2 && entry?.trigger == .hourly)
        #expect(entry?.changes == [GroupChange(name: "Docs", icon: .reading, count: 2, created: true)])
        #expect(await b.live.groups.first?.icon == .custom("symbol:book.fill"))
        #expect(announcements == ["Grouped 2 tabs"])
        #expect(await b.live.active == "t1")
        #expect(app.note == nil)
        await app.check(.refresh) { present }
        let reviewed = app.memory.watches[space(3).key]?.lastReview
        c.seconds = 3700
        await app.undo { present }
        #expect(!app.canUndo)
        #expect(app.note == "Put 2 tabs back.")
        #expect(app.memory.history.first?.undone == true && app.memory.history.count == 1)
        #expect(await b.live.order == ["t1","t2","t3"])
        #expect(app.memory.watches[space(3).key]?.protected == ["t1","t3"])
        #expect(app.memory.watches[space(3).key]?.lastReview == reviewed)
        #expect(app.pending == 0)
        let restarted = organizer(b, m, c, initial: app.memory)
        restarted.didGroup = { announcements.append($0) }
        c.seconds += 3900
        await restarted.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
        #expect(await b.writes.count == 2)
        #expect(announcements == ["Grouped 2 tabs"])
    }

    @Test func eachRunCanBeUndoneOnItsOwn() async throws {
        let b = FakeBrowser(space(4)), c = Clock()
        let m = CounterModel([.init(name: "First", tabs: [1,2])])
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        c.seconds = 60
        await m.reply([.init(name: "Second", tabs: [1,2])])
        await app.check(.manual) { present }
        #expect(await b.live.groups.map(\.name) == ["First", "Second"])
        #expect(app.memory.undos.count == 2)
        let first = try #require(app.memory.history.last)
        await app.undo(first.id) { present }
        #expect(await b.live.groups.map(\.name) == ["Second"])
        #expect(await b.live.order == ["t1", "t2", "g-Second"])
        #expect(app.memory.history.map(\.undone) == [nil, true])
        #expect(app.memory.undos.count == 1)
        await app.undo(first.id) { present }
        #expect(await b.live.groups.count == 1)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3", "t4"])
    }

    /// The second grouping never saw the tabs of the first one outside their group.
    @Test func theOrderOfUndosDoesntMatter() async throws {
        for newestFirst in [true, false] {
            let b = FakeBrowser(space(6)), c = Clock(), m = CounterModel([.init(name: "First", tabs: [2,4])])
            let app = organizer(b, m, c)
            await app.check(.manual) { present }
            c.seconds = 60
            await m.reply([.init(name: "Second", tabs: [2,3])])
            await app.check(.manual) { present }
            #expect(await b.live.order == ["t1", "g-First", "g-Second", "t6"])
            let entries = app.memory.undos.map(\.entry)
            for entry in newestFirst ? entries : entries.reversed() { await app.undo(entry) { present } }
            #expect(await b.live.order == ["t1", "t2", "t3", "t4", "t5", "t6"])
        }
    }

    /// A newer group holds the tabs that used to come next, so it marks the place.
    @Test func anUndoneTabGoesInFrontOfTheGroupWithItsOldNeighbors() async {
        let b = FakeBrowser(space(3, groups: [group("g", "Music", [tab(90)])])), c = Clock(), m = CounterModel([.init(name: "Music", tabs: [1])])
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        c.seconds = 60
        await m.reply([.init(name: "New", tabs: [1,2])])
        await app.check(.manual) { present }
        #expect(await b.live.order == ["g-New", "g"])
        await app.undo(app.memory.history.last?.id) { present }
        #expect(await b.live.order == ["t1", "g-New", "g"])
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3", "g"])
    }

    @Test func threeGroupingsCanBeUndoneInAnyOrder() async {
        for turns in [[0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]] {
            var start = space(5)
            start.groups = [group("g", "Music", [tab(90)])]
            start.order = ["t1", "t2", "t3", "g", "t4", "t5"]
            let b = FakeBrowser(start), c = Clock(), m = CounterModel()
            let app = organizer(b, m, c)
            // One tab joins a group, two get a new one, and the tab between them joins that.
            for (name, tabs) in [("Music", [1]), ("New", [2,3]), ("New", [1])] {
                await m.reply([.init(name: name, tabs: tabs)])
                c.seconds += 60
                await app.check(.manual) { present }
            }
            #expect(await b.live.order == ["g-New", "g", "t5"])
            let entries = app.memory.history.map(\.id)
            for turn in turns { await app.undo(entries[turn]) { present } }
            #expect(await b.live.order == start.order, "\(turns)")
            #expect(!app.canUndo)
        }
    }

    /// Films stands past the tabs of the first grouping. Undoing that one first used to leave t8 in front of t7 for good.
    @Test func tabsThatNeverMovedDecideWhereAnUndoneOneGoes() async {
        let b = FakeBrowser(space(10)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        for answer in [[Suggestion(name: "First", tabs: [1,5,7])],
                       [.init(name: "Work", tabs: [1,3]), .init(name: "Films", tabs: [6]), .init(name: "Films", tabs: [4])],
                       [.init(name: "First", tabs: [1,2])]] {
            await m.reply(answer)
            c.seconds += 60
            await app.check(.manual) { present }
        }
        #expect(await b.live.order == ["g-First", "g-Work", "g-Films", "t10"])
        let entries = app.memory.history.map(\.id)
        // Each record knows which groups were Tabfold's own at the time, and that survives a restart.
        #expect(app.memory.undos.map(\.made) == [["g-First", "g-Work", "g-Films"], ["g-First"], nil])
        let saved = try? JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(app.memory))
        let restarted = organizer(b, m, c, initial: saved ?? Memory())
        for turn in [2, 0, 1] { await restarted.undo(entries[turn]) { present } }
        #expect(await b.live.order == space(10).order)
    }

    @Test func undoReachesGroupsInSeveralWindows() async throws {
        for showing in [true, false] {
            let b = FakeBrowser(space(5)), m = CounterModel([.init(name: "First", tabs: [1,2]), .init(name: "Second", tabs: [3,4])])
            let app = organizer(b, m)
            await app.check(.manual) { present }
            // The person drags the second group into a window of its own.
            var here = await b.live, there = here
            here.groups.removeLast()
            here.order.removeAll { $0 == "g-Second" }
            there.window = "w2"
            there.focused = false
            there.shown = showing
            there.tabs = []
            there.groups.removeFirst()
            there.order = ["g-Second"]
            await b.replace(here, others: [there])
            await app.check(.refresh) { present }
            #expect(app.canUndo && app.space?.window == "w1")
            await app.undo { present }
            #expect(await b.live.order == ["t1", "t2", "t5"])
            #expect(await b.others[0].order == (showing ? ["t3", "t4"] : ["g-Second"]))
            #expect(app.space?.window == "w1" && app.canUndo == !showing)
            #expect(app.memory.history.first?.undone == (showing ? true : nil))
            #expect(app.note == (showing ? "Put 4 tabs back." : "Put 2 tabs back. 2 more are in a window or profile that isn’t showing."))
            #expect(app.memory.watches[there.key]?.pending.isEmpty == true)
            // Luna leaves tabs alone that an undo has put back, in whatever window they are.
            #expect(app.memory.watches[there.key]?.protected.isSuperset(of: showing ? ["t3", "t4"] : []) == true)
            if !showing {
                there.shown = true
                await b.replace(await b.live, others: [there])
                await app.undo { present }
                #expect(app.note == "Put 2 tabs back." && !app.canUndo)
                #expect(app.memory.history.first?.undone == true)
            }
        }
    }

    /// A look only follows the window in front, so nobody has noticed yet that the group is in the other one.
    @Test func undoneTabsAreLeftAloneInEveryWindow() async {
        var there = Space(window: "w2", profile: "p1", focused: false, tabs: [tab(8), tab(9)])
        let b = FakeBrowser(space(4), others: [there]), app = organizer(b, CounterModel([.init(name: "Docs", tabs: [1,2])]))
        await app.check(.manual) { present }
        var here = await b.live
        there.groups = here.groups
        there.order.append("g-Docs")
        here.groups = []
        here.order.removeAll { $0 == "g-Docs" }
        await b.replace(here, others: [there])
        await app.check(.refresh) { present }
        await app.undo { present }
        #expect(app.note == "Put 2 tabs back.")
        #expect(app.memory.watches[there.key]?.protected == ["t1", "t2"])
        #expect(app.memory.watches[there.key]?.pending.isEmpty == true)
    }

    /// They undo a grouping and drag one of its tabs into the window behind. Tabfold used to take it for a new tab there.
    @Test(arguments: [true, false]) func anUndoneTabStaysUndoneInAnotherWindow(_ looksInBetween: Bool) async {
        let there = Space(window: "w2", profile: "p1", focused: false, active: "t20", tabs: [tab(20), tab(21)])
        let b = FakeBrowser(space(4), others: [there]), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        await app.undo { present }
        var here = await b.live
        here.tabs.removeAll { $0.id == "t2" }
        here.order.removeAll { $0 == "t2" }
        var target = there.adding(tab(2))
        target.focused = false
        await b.replace(here, others: [target])
        c.seconds = 20
        if looksInBetween { await app.check(.automatic) { present } }
        here.focused = false
        target.focused = true
        await b.replace(target, others: [here])
        for _ in 1...140 {
            c.seconds += 30
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.count == 1)
        #expect(app.pending == 0 && app.memory.watches[target.key]?.protected == ["t2"])
    }

    @Test func undoSaysWhatStandsInItsWay() async {
        let b = FakeBrowser(space(3)), app = organizer(b, CounterModel([.init(name: "Docs", tabs: [1,2])]))
        await app.check(.manual) { present }
        let sorted = await b.live
        var pinned = sorted
        pinned.groups[0].ordinary = false
        await b.replace(pinned)
        await app.undo { present }
        #expect(app.note == "Those tabs are in a pinned, shared or split group now, so Tabfold leaves them alone.")
        await b.replace(sorted)
        await b.miss(1)
        await app.undo { present }
        #expect(app.note == "Ardia didn’t answer, so nothing moved. Try again in a moment.")
        await b.stopAfter(0)
        await app.undo { present }
        #expect(app.note == "Ardia left the tabs where they were. Check your sidebar before trying again.")
        #expect(app.canUndo && app.trouble == nil)
        await b.stopAfter(nil)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3"])
    }

    @Test func undoFindsTheTabsInAReopenedWindow() async {
        let b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m)
        await app.check(.manual) { present }
        var moved = await b.live
        moved.window = "w9"
        var hidden = moved
        hidden.shown = false
        var stranger = space(1)
        stranger.tabs = [tab(40)]
        stranger.order = ["t40"]
        await b.replace(stranger, others: [hidden])
        await app.undo { present }
        #expect(app.note?.contains("Show the Ardia window") == true)
        #expect(app.canUndo)
        await b.replace(moved)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3"])
        #expect(!app.canUndo)
        // With its window closed, the grouping is no longer on show, but its way back is kept.
        await app.check(.manual) { present }
        #expect(app.canUndo && app.latest?.count == 2)
        let entry = app.memory.history[0], sorted = await b.live
        await b.replace(space(0))
        await app.check(.refresh) { present }
        #expect(app.latest == nil && app.hasUndo(entry))
        await app.undo { present }
        #expect(app.note == "The window with those tabs is closed. Reopen it, then undo again.")
        #expect(app.hasUndo(entry))
        await b.replace(sorted)
        await app.check(.refresh) { present }
        #expect(app.latest?.entry == entry.id)
        // Once the tabs themselves are gone, there is nothing left to offer.
        var empty = space(0)
        empty.window = sorted.window
        await b.replace(empty)
        await app.undo { present }
        #expect(app.note == "Those tabs have already moved or closed.")
        #expect(!app.canUndo && !app.hasUndo(entry))
    }

    @Test func undoPutsBackWhatItMayAndNamesTheRest() async {
        let b = FakeBrowser(space(5)), app = organizer(b, CounterModel([.init(name: "First", tabs: [1,2]), .init(name: "Second", tabs: [3,4])]))
        await app.check(.manual) { present }
        var live = await b.live
        live.groups[1].ordinary = false
        await b.replace(live)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "g-Second", "t5"])
        #expect(app.note == "Put 2 tabs back. 2 more are in a pinned, shared or split group now and will stay there.")
        // If that group turns ordinary again, so does its way back.
        #expect(app.canUndo && app.memory.history[0].undone == nil)
        live = await b.live
        live.groups[0].ordinary = true
        await b.replace(live)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3", "t4", "t5"])
        #expect(app.note == "Put 2 tabs back." && !app.canUndo && app.memory.history[0].undone == true)
    }

    /// Someone opens the menu, sees a grouping and undoes it. A newer one that turns up at that moment isn't the one they meant.
    @Test func undoMeansTheGroupingThePersonSaw() async throws {
        let b = FakeBrowser(space(6)), c = Clock(), m = CounterModel([.init(name: "Seen", tabs: [1,2])])
        let app = organizer(b, m, c)
        var announced = 0
        app.didGroup = { _ in announced += 1 }
        await app.check(.manual) { present }
        let seen = try #require(app.latest?.entry)
        await m.reply([.init(name: "Late", tabs: [1,2])])
        await b.miss(3, afterWriting: true)
        c.seconds = 60
        await app.check(.manual) { present }
        #expect(app.memory.undos.count == 1 && announced == 1)
        await app.undo(seen) { present }
        #expect(await b.live.groups.map(\.name) == ["Late"])
        #expect(app.memory.history.map(\.undone) == [nil, true])
        // The late result goes on record, but the answer is about the undo.
        #expect(app.note == "Put 2 tabs back." && announced == 1 && app.canUndo)
    }

    @Test func reusedGroupGetsAnIconInOneRequestAndUndoRespectsEdits() async throws {
        for changeIcon in [false, true] {
            let b = FakeBrowser(space(2, groups: [group("v", "Videos", [tab(8)])]))
            let m = CounterModel([.init(name: "Videos", tabs: [1], icon: .video)])
            let app = organizer(b, m)
            var announcements: [String] = []
            app.didGroup = { announcements.append($0) }
            await app.check(.manual) { background }
            #expect(announcements == ["Grouped 1 tab"])
            #expect(await m.reviews.count == 1)
            #expect(await b.writes.count == 1)
            var live = await b.live
            #expect(live.groups[0].icon == .custom("symbol:play.rectangle.fill"))
            #expect(app.memory.undo?.addedIcons == ["v": "symbol:play.rectangle.fill"])
            if changeIcon {
                live.groups[0].icon = .custom("symbol:star")
                await b.replace(live)
            }
            let saved = try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(app.memory))
            let restarted = organizer(b, m, initial: saved)
            restarted.didGroup = { announcements.append($0) }
            await restarted.check(.refresh) { present }
            await restarted.undo { present }
            let final = await b.live
            #expect(final.groups[0].members == ["t8"])
            #expect(final.groups[0].icon == (changeIcon ? .custom("symbol:star") : .standard))
            #expect(announcements.count == 1)
        }
    }

    @Test func noAlertForEmptyOrFailedRuns() async {
        for suggestions in [[], [Suggestion(name: "News", tabs: [1,2], icon: .news)]] {
            let b = FakeBrowser(space(2))
            await b.stopAfter(0)
            let app = organizer(b, CounterModel(suggestions))
            app.didGroup = { _ in Issue.record("Unconfirmed grouping triggered an alert") }
            await app.check(.manual) { present }
            #expect(app.memory.history.first?.moved == 0)
            #expect(app.note?.isEmpty == false)
        }
    }

    @Test func partialMovesOfferPartialUndo() async {
        let b = FakeBrowser(space(5))
        await b.stopAfter(1)
        let m = CounterModel([.init(name: "News", tabs: [1,3]), .init(name: "Music", tabs: [2,5])])
        let app = organizer(b, m)
        app.didGroup = { _ in Issue.record("Partial batch triggered a success alert") }
        await app.check(.manual) { background }
        #expect(app.memory.undo?.targets.count == 2)
        #expect(app.memory.history.first?.message.contains("2 of 4") == true)
        #expect(app.canUndo)
    }

    /// Only the sidebar shows what happened. A missing confirmation doesn't turn a success into a failure.
    @Test func theSidebarCountsNotTheReply() async {
        for lost in [false, true] {
            let b = FakeBrowser(space(2, groups: [group("g", "Docs", [tab(9)])]))
            // Either the icon is refused after the move, or everything works and the reply gets lost.
            if lost { await b.loseReplies() } else { await b.stopAfter(1) }
            let app = organizer(b, CounterModel([.init(name: "Docs", tabs: [1], icon: .code)]))
            var said: [String] = []
            app.didGroup = { said.append($0) }
            await app.check(.manual) { present }
            #expect(await b.writes.map(\.count) == [2])
            #expect(said == [lost ? "Grouped 1 tab" : "Grouped 1 tab. Ardia didn’t confirm every group icon."])
            #expect(app.note == (lost ? nil : said.first))
            #expect(app.canUndo && app.memory.history.first?.moved == 1)
        }
    }

    @Test func aCrowdedWindowIsReadInTurns() async {
        let b = FakeBrowser(space(100)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        #expect(app.request == nil)
        await app.check(.manual) { present }
        #expect(app.note == "Luna found no clear matches among 64 tabs. 36 more tabs didn’t fit into this request. Organize again to include them.")
        c.seconds = 60
        await app.check(.manual) { present }
        #expect(app.note == "Luna found no clear matches among 64 tabs.")
        var asked = await m.reviews.map { $0.tabs.map(\.id) }
        #expect(asked[0] == (1...64).map { "t\($0)" })
        #expect(asked[1] == (1...28).map { "t\($0)" } + (65...100).map { "t\($0)" })
        // The page in Privacy shows the same tabs the next request would hold.
        #expect(app.request?.tabs.map(\.site) == (1...64).map { "site\($0).example" })
        // A tab that just opened never has to wait for its turn.
        await b.replace(space(101))
        c.seconds = 100
        await app.check(.automatic) { present }
        c.seconds = 3700
        await app.check(.automatic) { present }
        asked = await m.reviews.map { $0.tabs.map(\.id) }
        #expect(asked.count == 3 && asked.last?.count == 64 && asked.last?.last == "t101")
    }

    @Test func colorsAreOnlyUsedWhenAskedFor() async {
        for wanted in [false, true] {
            let b = FakeBrowser(space(2)), app = organizer(b, CounterModel([.init(name: "Code", tabs: [1,2], icon: .code)]))
            app.configure { $0.colorsGroups = wanted }
            await app.check(.manual) { present }
            #expect(await b.writes == [[.create(name: "Code", tabs: ["t1","t2"], before: nil, icon: .code, color: wanted ? .blue : nil)]])
        }
    }

    @Test func excludedTabsStayWhereTheyAre() async {
        let b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m)
        app.configure { $0.excluded = ["site1.example"] }
        await app.check(.manual) { present }
        #expect(await m.reviews.first?.tabs.map(\.id) == ["t2", "t3"])
        #expect(await b.live.order == ["t1", "g-Docs"])
    }

    // MARK: Timing

    @Test func organizeNowLeavesTheAutomaticPauseAlone() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.memory.lastAttempt == nil && app.memory.attempts.count == 1)
        await b.replace(space(6))
        c.seconds = 60
        await app.check(.automatic) { present }
        #expect(app.upcoming == Upcoming(trigger: .burst, at: time(85)))
        c.seconds = 85
        await app.check(.automatic) { present }
        #expect(await m.reviews.map(\.trigger) == [.manual, .burst])
        #expect(app.memory.lastAttempt == time(85))
    }

    @Test func aWindowThatOpensLaterIsNoticed() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.automatic) { present }
        var other = space(0)
        other.window = "w2"
        other.active = "t10"
        other.tabs = (10...13).map { tab($0) }
        other.order = other.tabs.map(\.id)
        var first = space(2)
        first.focused = false
        await b.replace(other, others: [first])
        c.seconds = 30
        await app.check(.automatic) { present }
        #expect(app.pending == 4)
        c.seconds = 60
        await app.check(.automatic) { present }
        #expect(await m.reviews.map(\.trigger) == [.burst])
        // After a restart, a window without a history is taken as it is.
        let restarted = organizer(b, m, c)
        await restarted.check(.automatic) { present }
        #expect(restarted.pending == 0)
    }

    /// Looking at the menu reads the tabs too, and used to swallow the credit for focused work.
    @Test func openingTheMenuKeepsFocusCredit() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        for i in 0...30 {
            c.seconds = Double(i) * 20
            await app.check(.automatic) { present }
        }
        await b.replace(space(3))
        c.seconds = 605
        await app.check(.refresh) { background }
        #expect(app.upcoming?.trigger == .focus)
    }

    // MARK: Trouble

    @Test func ardiaMayMissABeat() async {
        let b = FakeBrowser(space(2)), app = organizer(b, CounterModel())
        await app.check(.refresh) { present }
        await b.miss(2)
        for _ in 1...3 {
            await app.check(.automatic) { present }
            #expect(app.trouble == nil && app.phase == .ready)
        }
        await b.miss(3)
        for _ in 1...3 { await app.check(.automatic) { present } }
        #expect(app.trouble?.kind == .ardia && app.phase == .issue("No answer"))
        await app.check(.automatic) { present }
        #expect(app.trouble == nil && app.phase == .ready)
        #expect(app.memory.history.isEmpty)
        // Someone who asked for it hears about it right away.
        await b.miss(1)
        await app.check(.manual) { present }
        #expect(app.phase == .issue("No answer"))
        #expect(app.note == "Ardia didn’t answer, so nothing moved. Try again in a moment.")
    }

    /// Until Ardia has answered, nobody knows whether it has a regular window.
    @Test func noAnswerYetIsNotTheSameAsNoWindow() async {
        let b = FakeBrowser(space(2)), app = organizer(b, CounterModel())
        await b.miss(2)
        await app.check(.refresh) { present }
        #expect(app.phase == .connecting && app.trouble == nil)
        // The person looks at another app meanwhile.
        app.park(.background)
        #expect(app.phase == .connecting)
        await app.check(.refresh) { present }
        #expect(app.phase == .connecting)
        await app.check(.refresh) { present }
        #expect(app.phase == .ready)
        // An answer without a regular window is an answer.
        var hidden = space(0)
        hidden.shown = false
        await b.replace(hidden)
        await app.check(.refresh) { present }
        #expect(app.phase == .waiting)
        app.park(.waiting)
        #expect(app.phase == .waiting)
        await b.miss(1)
        await app.check(.refresh) { present }
        #expect(app.phase == .connecting)
    }

    /// Reading the tabs for the menu used to wipe the reason, so it said a check was due while a video was on.
    @Test func lookingAtTheMenuKeepsTheReasonForWaiting() async {
        let b = FakeBrowser(space(2)), c = Clock(), app = organizer(b, CounterModel(), c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        await b.ready(Readiness(.playing))
        for seconds in [100.0, 130] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.phase == .blocked(.playing))
        await app.check(.refresh) { present }
        #expect(app.phase == .blocked(.playing))
        await b.ready(Readiness(.fullScreen))
        await app.check(.refresh) { present }
        #expect(app.phase == .blocked(.fullScreen))
        // With a private window in front, it isn't the page they're looking at.
        var behind = space(6)
        behind.focused = false
        await b.replace(behind)
        await app.check(.refresh) { present }
        #expect(app.phase == .queued && app.elsewhere)
        await b.replace(space(6))
        await b.ready(Readiness())
        await app.check(.refresh) { present }
        #expect(app.phase == .queued)
    }

    /// A private or small window in front used to look like no window at all.
    @Test func theLastRegularWindowStaysOnShow() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.automatic) { present }
        #expect(!app.elsewhere)
        var behind = space(6)
        behind.focused = false
        await b.replace(behind)
        for seconds in [100.0, 130, 4000] {
            c.seconds = seconds
            await app.check(.automatic) { present }
            #expect(app.elsewhere && app.pending == 4 && app.phase == .queued)
        }
        #expect(await m.reviews.isEmpty)
        await b.replace(space(6))
        c.seconds = 4010
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 1 && !app.elsewhere)
        await b.replace(space(0), others: [])
        var gone = space(0)
        gone.shown = false
        await b.replace(gone)
        await app.check(.automatic) { present }
        #expect(app.phase == .waiting && app.space == nil)
    }

    /// Someone who signs in again shouldn't have to wait, and someone who hasn't should still see why nothing happens.
    @Test func signingInAgainEndsTheWarning() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel(failure: .model("Signed out", wait: 600))
        await m.sign(in: false)
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        for seconds in [100.0, 130] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.phase == .issue("Signed out"))
        var questions = await m.questions
        for i in 1...12 {
            c.seconds = 130 + Double(i) * 10
            await app.check(.automatic) { present }
        }
        #expect(await m.questions - questions == 2)
        c.seconds = 9000
        await app.check(.refresh) { background }
        #expect(app.phase == .issue("Signed out"))
        questions = await m.reviews.count
        await m.sign(in: true)
        await m.reply([.init(name: "Docs", tabs: [1,2,3])])
        await app.check(.refresh) { present }
        #expect(app.trouble == nil && app.memory.retryAfter == nil && app.phase == .queued)
        #expect(await m.reviews.count == questions)
        await app.check(.automatic) { present }
        #expect(app.latest?.count == 3)
    }

    /// Neither Codex nor the memory file needs Ardia, so a solved problem shouldn't wait for it to open.
    @Test func aProblemElsewhereEndsWithoutArdia() async throws {
        let b = FakeBrowser(space(2)), m = CounterModel(failure: .model("Signed out", wait: 600))
        await m.sign(in: false)
        let app = organizer(b, m)
        await app.check(.manual) { present }
        app.park(.waiting)
        let reads = await b.reads
        await app.recheck()
        #expect(app.phase == .issue("Signed out"))
        await m.sign(in: true)
        await app.recheck()
        #expect(app.trouble == nil && app.phase == .waiting && app.memory.retryAfter == nil)

        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        try store.save(memory)
        let good = try Data(contentsOf: store.file)
        try Data("not json".utf8).write(to: store.file)
        let other = organizer(b, m, store: store)
        await other.recheck()
        #expect(other.unreadable)
        try good.write(to: store.file)
        await other.recheck()
        #expect(!other.unreadable && other.phase == .waiting && other.memory.settings.excluded == ["bank.example"])
        // All of that without a word to Ardia or Luna.
        #expect(await b.reads == reads)
        #expect(await m.reviews.count == 1)
    }

    /// Reading the tabs can work while the question about their state doesn't. Nobody was told about that.
    @Test func halfAnAnswerFromArdiaIsNotEnough() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        c.seconds = 100
        await app.check(.automatic) { present }
        await b.hideState(true)
        for miss in 1...3 {
            c.seconds = 120 + Double(miss) * 10
            await app.check(.automatic) { present }
            #expect((app.trouble?.kind == .ardia) == (miss == 3))
        }
        // The list alone doesn't clear the warning. The missing answer does.
        await app.check(.refresh) { present }
        #expect(app.phase == .issue("No state"))
        await b.hideState(false)
        await app.check(.refresh) { present }
        #expect(app.trouble == nil && app.phase == .queued)
        // Someone who asked for it hears about it right away.
        await b.hideState(true)
        await app.check(.manual) { present }
        #expect(app.phase == .issue("No state"))
        #expect(await m.reviews.isEmpty)
    }

    @Test func tabsThatAreAllBusyAreNotAboutToBeChecked() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        await b.ready(Readiness(unavailable: ["t3"]))
        c.seconds = 100
        await app.check(.automatic) { present }
        #expect(app.pending == 1 && !app.allBusy)
        c.seconds = 3600
        await app.check(.automatic) { present }
        #expect(app.pending == 1 && app.allBusy)
        #expect(await m.reviews.isEmpty)
        await b.ready(Readiness())
        c.seconds = 3610
        await app.check(.automatic) { present }
        #expect(app.pending == 0 && !app.allBusy)
        #expect(await m.reviews.count == 1)
    }

    /// The menu names the time of the next look even if something else has to happen first. It used to promise one right after that.
    /// A radio plays in the only other tab. "Once it's done playing" would send the person to the silent one.
    @Test func aSilentTabWaitsForAnotherOne() async {
        let b = FakeBrowser(space(1)), c = Clock(), m = CounterModel([.init(name: "Radio", tabs: [1, 2])]) { await b.ready(Readiness(unavailable: ["t1"])) }
        let app = organizer(b, m, c)
        await b.ready(Readiness(unavailable: ["t1"]))
        await app.check(.refresh) { present }
        #expect(!app.allBusy && !app.othersBusy)
        await b.replace(space(2))
        for (busy, others) in [(["t1"], true), (["t2"], false), (["t1", "t2"], false)] as [(Set<String>, Bool)] {
            await b.ready(Readiness(unavailable: busy))
            c.seconds += 10
            await app.check(.refresh) { present }
            #expect(app.fresh == ["t2"] && app.allBusy && app.othersBusy == others, "\(busy)")
        }
        // Once Luna has put the two together, neither of them is another one.
        await b.ready(Readiness())
        for seconds in [100.0, 3700] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.waitingToMove == 2 && app.allBusy && !app.othersBusy)
    }

    @Test(arguments: ["loads", "one of two loads", "another page"]) func theNextLookComesWhenTheMenuSaysSo(_ first: String) async throws {
        let c = Clock(), m = CounterModel()
        let music = group("g", "Music", [tab(90), tab(91)], collapsed: true)
        let pages = [tab(3, site: "strings.example", title: "Capo chart"), tab(4, site: "strings.example", title: "Capo positions")]
        let b = FakeBrowser(first == "one of two loads" ? space(0) : space(2, groups: [music])), app = organizer(b, m, c)
        await app.check(.refresh) { present }
        switch first {
        case "loads":
            await b.replace(space(3, groups: [music]))
            await b.ready(Readiness(unavailable: ["t3"]))
        case "one of two loads":
            await b.replace(Space(window: "w1", profile: "p1", tabs: pages))
            await b.ready(Readiness(unavailable: ["t4"]))
        default:
            await b.replace(space(2, groups: [music]).looking(at: "t2"))
            await m.reply([.init(name: "Music", tabs: [2])])
            await app.check(.manual) { present }
            await m.reply([])
            await b.turnPage("t2")
        }
        let before = await m.reviews.count
        c.seconds = 5
        await app.check(.refresh) { present }
        #expect(app.allBusy == (first != "another page") && (app.phase == .reading(group: nil)) == (first == "another page"))
        let next = try #require(app.upcoming)
        #expect(next.at == (first == "one of two loads" ? time(30) : time(3600)))
        // Nothing happens before the way is clear, even if it's time.
        while c.seconds < 4000 {
            c.seconds += 10
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.count == before)
        #expect(app.upcoming == next)
        await b.ready(Readiness())
        await b.replace(await b.live.looking(at: "t1"))
        for _ in 1...2 {
            c.seconds += 10
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.count == before + 1)
    }

    /// Four tabs that never finish loading once turned every later tab into "several new tabs".
    @Test func stuckTabsAreNoReasonToLook() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        app.configure { $0.focus = false }
        await app.check(.refresh) { present }
        await b.ready(Readiness(unavailable: ["t3", "t4", "t5", "t6"]))
        for i in 0...720 {
            c.seconds = 100 + Double(i) * 20
            await b.replace(space(6 + i / 60))
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.map(\.trigger) == [.hourly, .hourly, .hourly, .hourly])
        #expect(await m.reviews.allSatisfy { !$0.tabs.contains { ["t3", "t4", "t5", "t6"].contains($0.id) } })
        // By hand, the reason is named.
        await b.replace(space(1))
        await b.ready(Readiness(unavailable: ["t1"]))
        await app.check(.manual) { present }
        #expect(app.note == "Open two related tabs, or one that fits an existing group.")
        await b.replace(space(2))
        await app.check(.manual) { present }
        #expect(app.note == "1 tab was still loading or playing. Try again in a moment.")
        await b.ready(Readiness(separate: ["t1"]))
        await app.check(.manual) { present }
        #expect(app.note?.contains("container") == true)
    }

    /// A tab in a container has its own sign-in and never moves, so waiting for it would never end.
    @Test func tabsInAContainerStopWaiting() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(3))
        await b.ready(Readiness(separate: ["t3"]))
        c.seconds = 100
        await app.check(.automatic) { present }
        #expect(app.pending == 1)
        c.seconds = 3600
        await app.check(.automatic) { present }
        #expect(app.pending == 0 && !app.allBusy && app.phase == .ready)
        #expect(await m.reviews.isEmpty)
        await app.check(.manual) { present }
        #expect(await m.reviews.first?.tabs.map(\.id) == ["t1", "t2"])
    }

    /// The Privacy pane shows what Luna would get, so these tabs have no place there or in any count.
    @Test func tabsInAContainerAreNeverOffered() async throws {
        let b = FakeBrowser(space(4)), m = CounterModel()
        let app = organizer(b, m)
        await b.ready(Readiness(separate: ["t2"]))
        await app.check(.refresh) { present }
        #expect(app.request?.tabs.map(\.site) == ["site1.example", "site3.example", "site4.example"])
        // The list still shows them, with the others that stay put.
        #expect(app.space?.fixed.map(\.id) == ["t2"] && app.space?.ungrouped.map(\.id) == ["t1", "t2", "t3", "t4"])
        // Ardia only has to say so once for each tab.
        for _ in 1...5 { await app.check(.refresh) { present } }
        #expect(await b.questions == 1)
        await b.ready(Readiness(separate: ["t2", "t5"]))
        await b.replace(space(6))
        for _ in 1...5 { await app.check(.refresh) { present } }
        #expect(await b.questions == 2)
        #expect(app.fresh == ["t6"])
        let shown = try #require(app.request)
        #expect(shown.tabs.count == 4)
        await app.check(.manual) { present }
        #expect(await m.reviews.map(\.request) == [shown])
        // A skipped site doesn't bring them back.
        app.configure { $0.excluded = ["site3.example"] }
        #expect(app.request?.tabs.map(\.site) == ["site1.example", "site4.example", "site6.example"])
        await b.replace(space(2))
        await app.check(.refresh) { present }
        #expect(app.obstacle == "A new group needs two loose tabs.")
    }

    @Test func afterATurnDownLunaIsLeftAloneForLongerEachTime() async {
        let b = FakeBrowser(space(2)), c = Clock()
        let m = CounterModel(failure: .model("Limit", wait: 600))
        let app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        c.seconds = 10
        await app.check(.automatic) { present }
        var asked: [Double] = []
        while c.seconds < 9000 {
            c.seconds += 20
            let before = await m.reviews.count
            await app.check(.automatic) { present }
            if await m.reviews.count > before { asked.append(c.seconds) }
            if before > 0 { #expect(app.phase == .issue("Limit")) }
        }
        #expect(asked == [50, 650, 1850, 4250, 7850])
        #expect(app.memory.history.count == 1 && app.memory.history[0].times == 5)
        // Asking by hand always goes through, and one good answer clears it.
        await m.reply([])
        await app.check(.manual) { present }
        #expect(app.trouble == nil && app.phase == .ready && app.memory.retryAfter == nil)
    }

    @Test func temporaryTroubleGoesAwayByItself() async {
        for lasting in [false, true] {
            let b = FakeBrowser(space(3)), c = Clock(), m = CounterModel(failure: .model("No", wait: 600))
            await m.sign(in: !lasting)
            let app = organizer(b, m, c)
            await app.check(.manual) { present }
            #expect(app.trouble?.kind == .model)
            c.seconds = 599
            await app.check(.refresh) { present }
            #expect(app.phase == .issue("No"))
            c.seconds = 601
            await app.check(.refresh) { present }
            #expect(app.phase == (lasting ? .issue("No") : .ready))
        }
        // A closed Ardia isn't one that fails to answer.
        let b = FakeBrowser(space(1)), app = organizer(b, CounterModel())
        await b.miss(1)
        await app.check(.manual) { present }
        #expect(app.trouble?.kind == .ardia)
        app.park(.waiting)
        #expect(app.trouble == nil && app.phase == .waiting)
    }

    @Test func theLatestGroupingIsDescribedFromTheLiveSidebar() async throws {
        let b = FakeBrowser(space(4, groups: [group("g", "Reading", [tab(9)])])), c = Clock()
        let app = organizer(b, CounterModel([.init(name: "Reading", tabs: [2], icon: .reading), .init(name: "Work", tabs: [3,4], icon: .work)]), c)
        #expect(app.latest == nil)
        await app.check(.manual) { present }
        let latest = try #require(app.latest)
        #expect(latest.count == 3 && latest.when == beginning)
        #expect(latest.parts.map(\.label) == ["Reading", "Work"])
        #expect(latest.parts.map(\.titles) == [["Page 2"], ["Page 3", "Page 4"]])
        #expect(latest.parts.map(\.created) == [false, true])
        #expect(app.hasUndo(app.memory.history[0]))
        // Renaming a group shows its new name.
        var live = await b.live
        live.groups[1].name = "Office"
        live.groups[1].label = "Office"
        await b.replace(live)
        await app.check(.refresh) { present }
        #expect(app.latest?.parts.map(\.label) == ["Reading", "Office"])
    }

    @Test func theUndoOf11IsLinkedToItsLine() {
        var memory = Memory()
        memory.record(Entry("Grouped 1 tab", when: time(-7200), trigger: .hourly, moved: 1, groups: ["Old"]))
        memory.record(Entry("Grouped 2 tabs", when: time(1), trigger: .hourly, moved: 2, groups: ["Reading"]))
        memory.record(Entry("No clear matches", when: time(2), trigger: .hourly))
        memory.undo = UndoRecord(when: time(0), key: "k", order: ["t1"], targets: ["t1": "g"], names: ["Reading"], addedIcons: nil)
        let app = organizer(FakeBrowser(space(1)), CounterModel(), initial: memory)
        #expect(app.memory.history.map { app.hasUndo($0) } == [false, true, false])
    }

    @Test func aLostReplyIsCheckedOnceArdiaAnswersAgain() async {
        let b = FakeBrowser(space(3)), c = Clock()
        let app = organizer(b, CounterModel([.init(name: "Docs", tabs: [1,2])]), c)
        var announced = 0
        app.didGroup = { _ in announced += 1 }
        await b.miss(4, afterWriting: true)
        await app.check(.manual) { present }
        #expect(app.phase == .issue("No answer"))
        // Nobody knows yet whether they moved, but the request is on record.
        #expect(app.memory.history.map(\.message) == ["Found a group for 2 tabs"] && !app.canUndo && announced == 0)
        c.seconds = 30
        await app.check(.refresh) { present }
        #expect(app.phase == .issue("No answer"))
        await app.check(.refresh) { present }
        #expect(app.trouble == nil && app.canUndo && announced == 1)
        #expect(app.memory.history.map(\.message) == ["Grouped 2 tabs"])
        #expect(app.memory.history.first?.when == beginning)
        await app.undo { present }
        #expect(await b.live.order == ["t1", "t2", "t3"])
    }

    @Test func aWindowThatClosesRightAfterTheMoveLeavesOneLine() async {
        let b = FakeBrowser(space(3)), app = organizer(b, CounterModel([.init(name: "Docs", tabs: [1,2])]))
        await b.miss(3, afterWriting: true)
        await app.check(.manual) { present }
        #expect(app.memory.history.map(\.message) == ["Found a group for 2 tabs"])
        await b.replace(Space(window: "w2", profile: "p1", tabs: [tab(10, active: true)]))
        await app.check(.refresh) { present }
        #expect(app.memory.history.map(\.message) == ["The window closed before Tabfold could check the groups."])
        #expect(!app.canUndo && app.note == app.memory.history.first?.message)
    }

    /// By the time an older result can be checked, the person has asked for something else.
    @Test func aLateResultIsNoAnswerToTheNextRequest() async {
        let b = FakeBrowser(space(5)), c = Clock(), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m, c)
        var announced: [String] = []
        app.didGroup = { announced.append($0) }
        await b.miss(3, afterWriting: true)
        await app.check(.manual) { present }
        #expect(app.note == "Ardia stopped answering before Tabfold could check the result. It looks again as soon as it can.")
        await m.reply([])
        c.seconds = 30
        await app.check(.manual) { present }
        #expect(app.note == "Luna found no clear matches among 3 tabs." && announced.isEmpty)
        #expect(app.memory.history.map(\.message) == ["No clear matches", "Grouped 2 tabs"])
        #expect(app.latest?.count == 2)
    }

    /// The settings change while Ardia moves the tabs, and then it goes silent. Nobody can say that nothing moved.
    @Test func anUncheckedMoveIsNeverCalledStopped() async {
        let b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])]), app = organizer(b, m)
        await b.miss(3, afterWriting: true)
        await b.during(.moving) { await MainActor.run { _ = app.configure { $0.excluded = ["other.example"] } } }
        await app.check(.manual) { present }
        #expect(app.note == "Ardia stopped answering before Tabfold could check the result. It looks again as soon as it can.")
        await app.check(.refresh) { present }
        #expect(app.memory.history.map(\.message) == ["Grouped 2 tabs"] && app.canUndo && app.note == nil)
    }

    @Test func anUnreadableMemoryFileIsKeptAndCanBeReplaced() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        try store.save(Memory())
        let good = try Data(contentsOf: store.file)
        try Data("not json".utf8).write(to: store.file)
        let b = FakeBrowser(space(2)), m = CounterModel()
        let app = organizer(b, m, store: store)
        #expect(app.unreadable && !app.canOrganize)
        app.configure { $0.enabled = false }
        await app.check(.manual) { present }
        #expect(await b.reads == 0)
        #expect(try Data(contentsOf: store.file) == Data("not json".utf8))
        // A repaired file is picked up without a restart.
        try good.write(to: store.file)
        await app.check(.refresh) { present }
        #expect(!app.unreadable && app.phase == .ready)
        // And one that can't be repaired moves aside.
        try Data("not json".utf8).write(to: store.file)
        let again = organizer(b, m, store: store)
        again.startFresh()
        #expect(!again.unreadable)
        let files = try FileManager.default.contentsOfDirectory(atPath: place.path).sorted()
        #expect(files.count == 2 && files[0].hasPrefix("memory-unreadable-"))
        #expect(try store.read().history.isEmpty)
        // Nobody knows which sites it left out, so nothing runs until the person has looked. A restart doesn't make them know.
        #expect(again.lost && !again.memory.settings.enabled)
        let restarted = organizer(b, m, store: store)
        #expect(restarted.trouble?.kind == .lost && restarted.phase == .issue(restarted.trouble?.message ?? ""))
        restarted.clearNote()
        #expect(!restarted.lost && restarted.phase == .paused)
        #expect(!organizer(b, m, store: store).lost)
    }

    /// Organize Now used to wipe the news that the skipped sites were gone, right after it had sent them.
    @Test(arguments: [true, false]) func lostSettingsStayNewsUntilThePersonHasSeenThem(_ resumes: Bool) async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        try store.save(Memory())
        try Data("not json".utf8).write(to: store.file)
        let b = FakeBrowser(space(3)), m = CounterModel(), c = Clock(), app = organizer(b, m, c, store: store)
        app.startFresh()
        await app.check(.manual) { present }
        #expect(app.lost && app.note == "Luna found no clear matches among 3 tabs.")
        await app.undo { present }
        #expect(app.lost)
        // A limit is less important, and it's over at some point.
        await m.fail(.model("ChatGPT reached a usage limit.", wait: 600))
        await app.check(.manual) { present }
        #expect(app.trouble?.kind == .lost)
        c.seconds = 700
        // Skipping a site again is a start, but there may be more.
        app.configure { $0.excluded = ["bank.example"] }
        #expect(app.lost)
        if resumes { app.configure { $0.enabled = true } } else { app.clearNote() }
        #expect(!app.lost && app.trouble == nil && app.phase == (resumes ? .ready : .paused))
        #expect(try store.read().lost == nil && store.read().settings.excluded == ["bank.example"])
    }

    /// The menu can only show one problem, and a full disk comes first. Closing it says nothing about the other one.
    @Test func lostSettingsWaitBehindAFullDisk() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        try store.save(Memory())
        try Data("not json".utf8).write(to: store.file)
        let app = organizer(FakeBrowser(space(2)), CounterModel(), store: store)
        app.startFresh()
        try FileManager.default.removeItem(at: place)
        try Data().write(to: place)
        app.configure { $0.focus = false }
        #expect(app.trouble?.kind == .storage)
        app.clearNote()
        try FileManager.default.removeItem(at: place)
        await app.check(.refresh) { present }
        #expect(app.trouble?.kind == .lost)
        app.clearNote()
        #expect(app.trouble == nil)
        #expect(try store.read().lost == nil)
    }

    /// Tabfold suggests repairing the file in Finder. While it's away, nobody knows which sites it left out.
    @Test func aMemoryFileTakenAwayLeavesAPause() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        try store.save(Memory())
        try Data("not json".utf8).write(to: store.file)
        let b = FakeBrowser(space(6)), m = CounterModel(), app = organizer(b, m, store: store)
        try FileManager.default.removeItem(at: store.file)
        await app.check(.refresh) { present }
        #expect(!app.unreadable && app.lost)
        #expect(app.trouble?.kind == .lost && !app.memory.settings.enabled)
        let saved = try store.saved()
        let paused = try #require(saved)
        #expect(paused.lost == true && !paused.settings.enabled)
        #expect(await m.reviews.isEmpty)
    }

    /// A folder Tabfold may not open once looked like an empty one, and its file was about to be replaced.
    @Test func aClosedFolderIsNotAnEmptyOne() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        func open(_ mode: Int) { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: place.path) }
        defer { open(0o700); try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        try store.save(memory)
        open(0)
        let b = FakeBrowser(space(2)), app = organizer(b, CounterModel(), store: store)
        await app.check(.manual) { present }
        #expect(app.unreadable)
        #expect(await b.reads == 0)
        open(0o700)
        await app.check(.refresh) { present }
        #expect(!app.unreadable && app.memory.settings.excluded == ["bank.example"])
    }

    @Test func startingFreshKeepsTheSettingsItCanStillRead() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        memory.settings.shareTitles = false
        try store.save(memory)
        let text = try String(contentsOf: store.file, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "\"history\" : [", with: "\"history\" : [ 7").utf8).write(to: store.file)
        let app = organizer(FakeBrowser(space(2)), CounterModel(), store: store)
        #expect(app.unreadable)
        app.startFresh()
        #expect(app.memory.settings == memory.settings && app.note == nil && app.phase == .waiting)
        #expect(try store.read().settings.excluded == ["bank.example"])
    }

    @Test func aFullDiskStopsTheRequestAndCountsNothing() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let b = FakeBrowser(space(2)), m = CounterModel()
        let app = organizer(b, m, store: LocalStore(directory: place))
        await app.check(.refresh) { present }
        await b.whenAsked {
            try? FileManager.default.removeItem(at: place)
            try? Data().write(to: place)
        }
        await app.check(.manual) { present }
        #expect(await m.reviews.isEmpty)
        #expect(app.memory.attempts.isEmpty && app.trouble?.kind == .storage)
    }

    @Test func savingComesBackByItself() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        // A file in the way of the folder.
        try Data().write(to: place)
        let b = FakeBrowser(space(2)), m = CounterModel()
        let app = organizer(b, m, store: LocalStore(directory: place))
        app.configure { $0.focus = false }
        #expect(app.trouble?.kind == .storage)
        await app.check(.manual) { present }
        #expect(await m.reviews.isEmpty)
        try FileManager.default.removeItem(at: place)
        await app.check(.manual) { present }
        #expect(app.trouble == nil && !app.memory.settings.focus)
        #expect(await m.reviews.count == 1)
    }

    // MARK: Status

    @Test func onlyRealWorkShowsAsWork() async {
        let b = FakeBrowser(space(3)), m = CounterModel([.init(name: "Docs", tabs: [1,2])])
        let app = organizer(b, m)
        await app.check(.refresh) { present }
        let status = StatusLog(app)
        for _ in 1...5 { await app.check(.automatic) { present } }
        await app.check(.refresh) { background }
        for _ in 1...20 { await Task.yield() }
        #expect(status.phases == [.background])
        await app.check(.manual) { background }
        #expect(app.phase == .background && app.latest?.count == 2)
    }

    @Test func organizeNowSaysWhyItCannotRun() async {
        let b = FakeBrowser(space(1)), app = organizer(b, CounterModel())
        #expect(app.obstacle == "Open a regular Ardia window first.")
        await app.check(.refresh) { present }
        #expect(app.obstacle == "A new group needs two loose tabs.")
        await b.replace(space(0, groups: [group("g", "Reading", [tab(9)])]))
        await app.check(.refresh) { present }
        #expect(app.obstacle == "Every tab is in a group.")
        var pinned = space(0)
        pinned.total = 2
        await b.replace(pinned)
        await app.check(.refresh) { present }
        #expect(app.obstacle == "Tabfold leaves the loose tabs here alone.")
        await b.replace(space(0))
        await app.check(.refresh) { present }
        #expect(app.obstacle == "This window has no loose tabs.")
        // Nobody knows yet whether there's a window.
        app.park(.waiting)
        await b.miss(1)
        await app.check(.refresh) { present }
        #expect(app.obstacle == "Ardia hasn’t answered yet.")
        await b.replace(space(1, groups: [group("g", "Reading", [tab(9)])]))
        await app.check(.refresh) { present }
        #expect(app.canOrganize)
    }

    @Test func onlyRelevantSettingsStopARequest() async {
        let b = FakeBrowser(space(2)), c = Clock()
        var stops: [Bool] = []
        nonisolated(unsafe) var app: Organizer!
        let edits: [@Sendable (inout Settings) -> Void] = [
            { $0.focus.toggle() }, { $0.colorsGroups = true }, { $0.enabled = false }, { $0.enabled = true },
            { $0.shareTitles = false }, { $0.preferences = "By color" }, { $0.excluded = ["site9.example"] }
        ]
        nonisolated(unsafe) var answers: [Bool] = []
        let m = CounterModel([.init(name: "Docs", tabs: [1,2])]) {
            await MainActor.run { for edit in edits { answers.append(app.configure(edit)) } }
        }
        app = organizer(b, m, c)
        await app.check(.manual) { present }
        stops = answers
        #expect(stops == [false, false, false, false, true, true, true])
        #expect(await b.writes.isEmpty)
        #expect(app.note == "Stopped. Your tabs haven’t moved.")
        #expect(app.memory.history.map(\.message) == ["Stopped before Luna answered"])
        #expect(!app.phase.working)
    }

    @Test func aPauseStopsAnAutomaticRequest() async {
        nonisolated(unsafe) var app: Organizer!, stopped = false
        let b = FakeBrowser(space(2)), c = Clock()
        let m = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await MainActor.run { stopped = app.configure { $0.enabled = false } } }
        app = organizer(b, m, c)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        for seconds in [100.0, 130] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(stopped && app.phase == .paused)
        #expect(await b.writes.isEmpty)
        #expect(app.memory.history.map(\.message) == ["Stopped before Luna answered"])
    }

    /// Nothing runs after quitting, so the request that was already counted gets its line right then.
    @Test func quittingWhileLunaThinksLeavesALine() async {
        nonisolated(unsafe) var app: Organizer!
        let m = CounterModel { await MainActor.run { app.quit() } }
        app = organizer(FakeBrowser(space(2)), m)
        app.quit()
        #expect(app.memory.history.isEmpty)
        let work = Task { await app.check(.manual) { present } }
        await work.value
        #expect(app.memory.history.map(\.message).last == "Stopped before Luna answered" && app.memory.history.last?.trigger == .manual)
    }

    /// The Privacy pane promises to show exactly this.
    @Test(arguments: [true, false]) func whatPrivacyShowsIsWhatLunaGets(_ titles: Bool) async throws {
        let b = FakeBrowser(space(3, groups: [group("g", "Reading", [tab(8), tab(9)])])), m = CounterModel()
        let app = organizer(b, m)
        app.configure { $0.shareTitles = titles; $0.excluded = ["site2.example"] }
        await app.check(.refresh) { present }
        // The person takes a tab out of its group. Automatic looks leave it alone, a request by hand doesn't.
        await b.replace(space(3, groups: [group("g", "Reading", [tab(9)])]).adding(tab(8)))
        await app.check(.refresh) { present }
        #expect(app.memory.watches[space(1).key]?.protected == ["t8"])
        let shown = try #require(app.request)
        await app.check(.manual) { present }
        let sent = try #require(await m.reviews.first)
        #expect(shown.tabs.map(\.site) == ["site1.example", "site3.example", "site8.example"])
        #expect(shown.tabs.map(\.title) == (titles ? ["Page 1", "Page 3", "Page 8"] : [nil, nil, nil]))
        #expect(shown.existing.map(\.name) == ["Reading"])
        #expect(sent.request.existing == shown.existing && sent.request.tabs.map(\.site) == shown.tabs.map(\.site))
        #expect(sent.request.tabs.map(\.title) == shown.tabs.map(\.title))
    }

    @Test func skippingASiteShowsAtOnce() async {
        let b = FakeBrowser(space(2)), app = organizer(b, CounterModel())
        await app.check(.refresh) { present }
        await b.replace(space(4))
        await app.check(.refresh) { present }
        #expect(app.pending == 2)
        app.configure { $0.excluded = ["site2.example", "site4.example"] }
        #expect(app.request?.tabs.map(\.site) == ["site1.example", "site3.example"])
        #expect(app.pending == 1 && app.space?.skipped.map(\.id) == ["t2", "t4"])
        app.configure { $0.excluded = [] }
        #expect(app.request?.tabs.count == 4 && app.pending == 2)
    }

    @Test func anOldAnswerDoesntStandBesideANewGrouping() async {
        let b = FakeBrowser(space(2)), c = Clock(), m = CounterModel()
        let app = organizer(b, m, c)
        await app.check(.manual) { present }
        #expect(app.note?.contains("no clear matches") == true)
        await m.reply([.init(name: "Docs", tabs: [1,3])])
        await b.replace(space(6))
        for seconds in [100.0, 130] {
            c.seconds = seconds
            await app.check(.automatic) { present }
        }
        #expect(app.latest?.count == 2 && app.note == nil)
    }

    @Test func theWeekAddsUp() async {
        var memory = Memory()
        let day: Double = 86400
        memory.attempts = [time(0), time(60), time(-day), time(-6 * day), time(-9 * day)]
        memory.record(Entry("Grouped 3 tabs", when: time(-day), trigger: .hourly, moved: 3))
        memory.record(Entry("Grouped 2 tabs", when: time(0), trigger: .hourly, moved: 2))
        memory.history[0].undone = true
        memory.record(Entry("Grouped 4 tabs", when: time(30), trigger: .manual, moved: 4))
        let app = organizer(FakeBrowser(space(1)), CounterModel(), initial: memory)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let week = app.week(calendar)
        #expect(week.count == 7)
        #expect(week.map(\.runs) == [1, 0, 0, 0, 0, 1, 2])
        #expect(week.map(\.moved) == [0, 0, 0, 0, 0, 3, 4])
    }

    @Test func aTabCanBeShown() async {
        let b = FakeBrowser(space(2)), app = organizer(b, CounterModel())
        #expect(await app.show("t2"))
        #expect(await b.focused == ["t2"])
    }
}

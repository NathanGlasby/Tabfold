import Foundation
import Testing
@testable import TabfoldCore

private actor FakeBrowser: BrowserClient {
    var live: Space
    var state = Readiness()
    var reads = 0
    var writes: [[BrowserOperation]] = []
    var refuseAfter: Int?

    init(_ space: Space) { live = space }
    func replace(_ input: Space) { live = input }
    func readiness(_ space: Space) -> Readiness { state }
    func suspendPlayback(_ blocked: Bool) { state = Readiness(blocked: blocked) }
    func stopAfter(_ count: Int) { refuseAfter = count }
    func workspace() -> Workspace { reads += 1; return Workspace(spaces: [live]) }
    func apply(_ operations: [BrowserOperation]) -> Bool {
        writes.append(operations)
        for (offset, op) in operations.enumerated() {
            if let refuseAfter, offset >= refuseAfter { return false }
            switch op {
            case .create(let name, let tabs, let before, let icon):
                let group = TabGroup(id: "g-\(name)", name: name, members: tabs, icon: .custom(icon.ardiaValue))
                live.groups.append(group)
                live.order.removeAll { tabs.contains($0) }
                live.tabs.removeAll { tabs.contains($0.id) }
                live.order.insert(group.id, at: before.flatMap { live.order.firstIndex(of: $0) } ?? live.order.count)
            case .move(let tabs, let group):
                guard let i = live.groups.firstIndex(where: { $0.id == group }) else { return false }
                live.groups[i].members.append(contentsOf: tabs)
                live.order.removeAll { tabs.contains($0) }
                live.tabs.removeAll { tabs.contains($0.id) }
            case .setIcon(let group, let icon):
                guard let i = live.groups.firstIndex(where: { $0.id == group }) else { return false }
                live.groups[i].icon = icon.map { .custom($0.ardiaValue) } ?? .standard
            case .restore(let id, let before):
                for i in live.groups.indices {
                    live.groups[i].members.removeAll { $0 == id }
                }
                let empty = live.groups.filter { $0.members.isEmpty }.map(\.id)
                live.groups.removeAll { empty.contains($0.id) }
                live.order.removeAll { empty.contains($0) }
                live.order.insert(id, at: before.flatMap { live.order.firstIndex(of: $0) } ?? live.order.count)
                live.tabs.append(tab(Int(id.dropFirst())!, active: live.active == id))
            }
        }
        return true
    }
}

private actor CounterModel: Classifier {
    var reviews: [Review] = []
    let answer: Answer
    let effect: (@Sendable () async -> Void)?
    init(_ groups: [Suggestion] = [], effect: (@Sendable () async -> Void)? = nil) {
        self.answer = Answer(groups: groups)
        self.effect = effect
    }
    func suggest(_ review: Review) async throws -> Answer {
        reviews.append(review)
        await effect?()
        return answer
    }
}

@MainActor private final class Clock {
    var seconds: Double = 0
    var now: Date { time(seconds) }
    var presence = present
}

@Suite("End-to-end activity gate") @MainActor
struct OrganizerTests {
    @Test func fullDayAwayNoScansNoAI() async {
        let b = FakeBrowser(space(2))
        let m = CounterModel()
        let c = Clock()
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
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
        let b = FakeBrowser(space(10))
        let m = CounterModel()
        let c = Clock()
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
        for h in 0...24 {
            c.seconds = Double(h * 3600)
            await app.check(.automatic) { present }
        }
        #expect(await m.reviews.isEmpty)
        #expect(await b.writes.isEmpty)
    }

    @Test func noCallsDuringPlaybackEvenIfEngaged() async {
        let b = FakeBrowser(space(2))
        let m = CounterModel()
        let c = Clock()
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
        await app.check(.refresh) { present }
        await b.replace(space(6))
        await b.suspendPlayback(true)
        c.seconds = 100
        await app.check(.automatic) { present }
        c.seconds = 4000
        await app.check(.automatic) { present }
        #expect(app.phase == .playback)
        #expect(await m.reviews.isEmpty)
        #expect(app.pending == 4)
        await b.suspendPlayback(false)
        await app.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
        #expect(app.memory.history.first?.trigger == .burst)
    }

    @Test func pausedAndRefreshingCannotCallAI() async {
        let b = FakeBrowser(space(2))
        let m = CounterModel()
        let c = Clock()
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
        await app.check(.refresh) { present }
        await b.replace(space(10))
        c.seconds = 5000
        await app.check(.refresh) { present }
        c.seconds += 300
        await app.check(.refresh) { present }
        app.configure { $0.enabled = false }
        await app.check(.automatic) { present }
        #expect(app.phase == .paused)
        #expect(await m.reviews.isEmpty)
    }

    @Test func userLeavesWhileModelIsWorking() async {
        let c = Clock()
        let b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "SDK", tabs: [1,3])]) {
            await MainActor.run { c.presence = absent }
        }
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
        await app.check(.refresh) { c.presence }
        await b.replace(space(3))
        c.seconds = 100
        await app.check(.automatic) { c.presence }
        c.seconds = 3600
        await app.check(.automatic) { c.presence }
        #expect(await m.reviews.count == 1)
        #expect(await b.writes.isEmpty)
        #expect(app.phase == .idle)
        #expect(app.pending == 1)
    }

    @Test func stalenessAndCancellation() async {
        let b = FakeBrowser(space(2))
        let m = CounterModel([.init(name: "Docs", tabs: [1,2])]) { await b.replace(space(4)) }
        let app = Organizer(browser: b, classifier: m, store: nil)
        await app.check(.manual) { present }
        #expect(await b.writes.isEmpty)
        #expect(app.memory.undo == nil)
        #expect(app.note?.contains("changed") == true)
    }

    @Test func groupThenUndoAndRemember() async {
        let b = FakeBrowser(space(2))
        let c = Clock()
        let m = CounterModel([.init(name: "Docs", tabs: [1,3], icon: .reading)])
        let app = Organizer(browser: b, classifier: m, store: nil, now: { c.now })
        var announcements: [String] = []
        app.didGroup = { announcements.append($0) }
        await app.check(.refresh) { background }
        await b.replace(space(3))
        c.seconds = 15
        await app.check(.automatic) { present }
        c.seconds = 3600
        await app.check(.automatic) { present }
        #expect(app.canUndo)
        #expect(app.memory.history.first?.moved == 2)
        #expect(app.memory.history.first?.trigger == .hourly)
        #expect(await b.live.groups.first?.icon == .custom("symbol:book.fill"))
        #expect(announcements == ["Grouped 2 tabs"])
        #expect(await b.live.active == "t1")
        await app.check(.refresh) { present }
        await app.undo { present }
        #expect(!app.canUndo)
        #expect(await b.live.order == ["t1","t2","t3"])
        #expect(app.memory.watches[space(3).key]?.protected == ["t1","t3"])
        #expect(app.pending == 0)
        let restarted = Organizer(browser: b, classifier: m, store: nil, initial: app.memory, now: { c.now })
        restarted.didGroup = { announcements.append($0) }
        c.seconds += 3900
        await restarted.check(.automatic) { present }
        #expect(await m.reviews.count == 1)
        #expect(await b.writes.count == 2)
        #expect(announcements == ["Grouped 2 tabs"])
    }

    @Test func reusedGroupGetsAnIconInOneRequestAndUndoRespectsEdits() async throws {
        for changeIcon in [false, true] {
            let b = FakeBrowser(space(2, groups: [.init(id: "v", name: "Videos", members: ["t8"])]))
            let m = CounterModel([.init(name: "Videos", tabs: [1], icon: .video)])
            let app = Organizer(browser: b, classifier: m, store: nil)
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
            let restarted = Organizer(browser: b, classifier: m, store: nil, initial: saved)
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
            let app = Organizer(browser: b, classifier: CounterModel(suggestions), store: nil)
            app.didGroup = { _ in Issue.record("Unconfirmed grouping triggered an alert") }
            await app.check(.manual) { present }
            #expect(app.memory.history.first?.moved == 0)
        }
    }

    @Test func partialMovesOfferPartialUndo() async {
        let b = FakeBrowser(space(5))
        await b.stopAfter(1)
        let m = CounterModel([.init(name: "News", tabs: [1,3]), .init(name: "Music", tabs: [2,5])])
        let app = Organizer(browser: b, classifier: m, store: nil)
        app.didGroup = { _ in Issue.record("Partial batch triggered a success alert") }
        await app.check(.manual) { background }
        #expect(app.memory.undo?.targets.count == 2)
        #expect(app.memory.history.first?.message.contains("2 of 4") == true)
        #expect(app.canUndo)
    }
}

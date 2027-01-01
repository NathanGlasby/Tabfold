import Foundation
import Testing
@testable import TabfoldCore

/// The default suite takes a small, fixed sample. To repeat a campaign or one failing seed:
/// TABFOLD_SESSION_START=1 TABFOLD_SESSIONS=2000 swift test --filter BrowsingSimulationTests
@Suite("Simulated browsing") @MainActor
struct BrowsingSimulationTests {
    private var seeds: Range<Int> {
        let env = ProcessInfo.processInfo.environment
        let start = max(1, Int(env["TABFOLD_SESSION_START"] ?? "") ?? 1)
        let count = max(1, Int(env["TABFOLD_SESSIONS"] ?? "") ?? 4)
        return start..<(start + count)
    }

    @Test func browsingSessions() async throws {
        var totals = Totals()
        for seed in seeds {
            try await Session(seed: seed).run(&totals)
        }
        if seeds.count > 4 { print("Browsing sessions \(seeds) \(totals)") }
    }

    /// Every grouping sees the results of the previous ones. Even when the oldest
    /// one is undone first, the final sidebar should match the original exactly.
    @Test func undoInAnyOrder() async throws {
        var rounds = 0
        for seed in seeds {
            var random = Choices(state: UInt64(seed))
            var initial = space(5 + random.next(17), groups: [group("existing", "Existing", [tab(90)])])
            let row = initial.order.removeLast()
            initial.order.insert(row, at: random.next(initial.order.count + 1))
            let browser = FakeBrowser(initial), model = CounterModel(), clock = Clock()
            let app = organizer(browser, model, clock)
            for step in 0...random.next(7) {
                let front = await browser.live
                if front.tabs.isEmpty { break }
                var loose = Array(1...front.tabs.count)
                let existing = random.next(3) != 0 || loose.count < 2
                let name = existing ? random.pick(front.groups).name : "New \(step)"
                var tabs: [Int] = []
                let minimum = existing ? 1 : 2
                let count = minimum + random.next(min(3, loose.count - minimum + 1))
                for _ in 0..<count { tabs.append(loose.remove(at: random.next(loose.count))) }
                await model.reply([.init(name: name, tabs: tabs)])
                clock.seconds += 10
                await app.check(.manual) { present }
                try #require(app.memory.undos.count == step + 1, "Seed \(seed), grouping \(step)")
                rounds += 1
            }
            var entries = app.memory.undos.compactMap(\.entry)
            while !entries.isEmpty {
                let entry = entries.remove(at: random.next(entries.count))
                await app.undo(entry) { present }
            }
            let final = await browser.live
            try #require(final.order == initial.order, "Seed \(seed)")
            try #require(!app.canUndo, "Seed \(seed)")
        }
        if seeds.count > 4 { print("Undo sessions \(seeds), \(rounds) groupings restored") }
    }
}

/// Deliberately independent of the system random generator and dictionary iteration order.
private struct Choices {
    var state: UInt64
    mutating func next(_ count: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % count
    }
    mutating func pick<T>(_ items: [T]) -> T { items[next(items.count)] }
}

private struct Totals {
    var steps = 0, automatic = 0, manual = 0, refresh = 0, undos = 0
    var requests = 0, fallbacks = 0, interrupted = 0, restarts = 0
    var batches = 0, grouped = 0, restored = 0
    var hourly = 0, related = 0, bursts = 0, focused = 0
}

private struct Mismatch: Error, CustomStringConvertible {
    var description: String
}

/// Model answers are intentionally imperfect. They mix new and existing groups, duplicate
/// numbers, and references to tabs that don't exist. A user action can interrupt each answer.
@MainActor private final class SimulatedModel: Classifier {
    var requests: [Review] = []
    var pattern = 0
    var interrupt: ((Review) async -> Void)?

    func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer {
        requests.append(review)
        if let work = interrupt { interrupt = nil; await work(review) }
        if pattern == 0 || (pattern == 1 && model == .luna) {
            throw TabfoldError.model("Try later", wait: 300)
        }
        if pattern == 2 { return Answer(groups: []) }
        let numbers = review.tabs.indices.map { $0 + 1 }
        let even = numbers.filter { ($0 + pattern).isMultiple(of: 2) }
        let odd = numbers.filter { !($0 + pattern).isMultiple(of: 2) }
        let existing = review.available.first?.name ?? "Atlas \(review.space.window)"
        return Answer(groups: [
            .init(name: existing, tabs: Array(even.prefix(3)) + [0, 999], icon: .travel),
            .init(name: "Guitar \(review.space.window)", tabs: Array(odd.prefix(4)) + [1, -1], icon: .music)
        ])
    }
}

@MainActor private final class Session {
    let seed: Int
    var random: Choices
    let clock = Clock(), model = SimulatedModel(), browser: FakeBrowser
    var nextTab = 100
    var lastAutomatic: Date?
    var protected: [String: String] = [:]
    var step = 0

    init(seed: Int) {
        self.seed = seed
        var choices = Choices(state: UInt64(seed))
        let trip = group("trip", "Atlas", [tab(80)], collapsed: choices.next(2) == 0)
        let work = group("work", "Work", [tab(81)], icon: .custom("personal"))
        let count = seed.isMultiple(of: 41) ? Watch.limit + 5 : 3 + choices.next(12)
        var initial = space(count, groups: [trip, work])
        initial.fixed = [tab(82, site: "")]
        initial.order.insert("t82", at: 1)
        initial.total += 1
        let other = Space(window: "w2", profile: "p2", focused: false, active: "t90",
                          tabs: [tab(90, active: true), tab(91)])
        browser = FakeBrowser(initial, others: [other])
        random = choices
    }

    func run(_ totals: inout Totals) async throws {
        func launch(_ memory: Memory) -> Organizer {
            Organizer(browser: browser, classifier: model, store: nil, initial: memory, now: { [clock] in clock.now })
        }
        var initial = Memory()
        initial.settings.excluded = ["skip.example"]
        initial.settings.shareTitles = random.next(2) == 0
        initial.settings.second = Model("alternate")
        var app = launch(initial)
        await app.check(.refresh) { present }
        if seed.isMultiple(of: 8) {
            // A long read, then the person opens another page in the same window.
            for _ in 1...31 {
                clock.seconds += 20
                await app.check(.automatic) { present }
            }
            try require(model.requests.isEmpty, "Ran the model before anything changed")
            await browser.replace(await browser.live.adding(tab(83)), others: await browser.others)
            clock.seconds += 20
            await app.check(.automatic) { present }
            clock.seconds += 30
            model.pattern = 2
            await app.check(.automatic) { present }
            try require(model.requests.map(\.trigger) == [.focus], "Missed the first tab after focused work")
            totals.steps += 33
            totals.automatic += 33
            totals.requests += 1
            totals.focused += 1
            lastAutomatic = clock.now
        }
        for index in 1...64 {
            step = index
            totals.steps += 1
            clock.seconds += random.pick([20, 20, 30, 60, 180, 600, 1200, 3600])
            clock.presence = random.pick([present, present, present, present, present, absent, background, locked])
            var front = await browser.live, other = await browser.others[0]
            switch random.next(18) {
            case 0:
                swap(&front, &other)
                front.focused = true
                other.focused = false
            case 1:
                app.configure { $0.enabled.toggle() }
            case 2:
                app.configure { $0.shareTitles.toggle() }
            case 3:
                let encoder = JSONEncoder(), decoder = JSONDecoder()
                encoder.dateEncodingStrategy = .iso8601
                decoder.dateDecodingStrategy = .iso8601
                app = launch(try decoder.decode(Memory.self, from: encoder.encode(app.memory)))
                totals.restarts += 1
            default:
                edit(&front)
            }
            await browser.replace(front, others: [other])
            let separate = Set(front.tabs.filter { $0.site == "container.example" }.map(\.id))
            let blocked: Readiness.Block? = random.pick([nil, nil, nil, nil, nil, nil, nil, .hidden, .fullScreen, .loading, .playing])
            var busy = Set<String>()
            if !front.tabs.isEmpty, random.next(4) == 0 { busy.insert(random.pick(front.tabs).id) }
            if let active = front.active, blocked == .playing || blocked == .loading { busy.insert(active) }
            let state = Readiness(blocked, unavailable: busy, separate: separate)
            await browser.ready(state)
            await browser.stopAfter(random.next(16) == 0 ? random.next(3) : nil)
            if random.next(30) == 0 { await browser.miss(1) }
            if random.next(50) == 0 { await browser.loseReplies() }
            if random.next(8) == 0, !app.memory.undos.isEmpty {
                totals.undos += 1
                let record = random.pick(app.memory.undos)
                await app.undo(record.entry) { self.clock.presence }
                try await validateUndo([front, other], record: record, totals: &totals)
            } else {
                let mode: Mode = random.pick([.manual, .automatic, .automatic, .automatic, .automatic, .refresh])
                try await check(app, mode, front: front, other: other, state: state, totals: &totals)
            }
            try require(!app.busy && !app.phase.working && app.asking == 0, "Stuck at \(app.phase)")
            try require(app.memory.undos.count <= Memory.undoLimit, "Undo history grew past its limit")
        }
    }

    /// Someone browses, moves a tab, changes their mind about a group, or stops to read.
    func edit(_ space: inout Space) {
        switch random.next(10) {
        case 0...2:
            for _ in 0...random.next(5) {
                let site = random.pick(["guide.example", "guide.example", "music.example", "news.example",
                                        "mail.skip.example", "container.example"])
                let page = tab(nextTab, site: site, asleep: random.next(4) == 0)
                nextTab += 1
                space.tabs.append(page)
                space.order.append(page.id)
                space.total += 1
            }
        case 3 where !space.tabs.isEmpty:
            space = space.looking(at: random.pick(space.tabs).id)
        case 4 where !space.tabs.isEmpty:
            let index = random.next(space.tabs.count)
            let id = space.tabs[index].id
            let site = "page\(step).example"
            space.tabs[index] = Tab(id: id, site: site, title: "Another site", active: id == space.active)
            protected[id] = nil
        case 5 where !space.tabs.isEmpty:
            let id = space.tabs.remove(at: random.next(space.tabs.count)).id
            space.order.removeAll { $0 == id }
            space.total -= 1
            if space.active == id {
                let next = space.tabs.first?.id ?? space.groups.first?.members.first ?? space.fixed.first?.id
                if let next { space = space.looking(at: next) } else { space.active = nil }
            }
        case 6 where !space.groups.isEmpty:
            let index = random.next(space.groups.count)
            space.groups[index].collapsed.toggle()
        case 7 where !space.groups.isEmpty:
            let index = random.next(space.groups.count)
            space.groups[index].ordinary.toggle()
            space.groups[index].available = space.groups[index].ordinary
        case 8 where !space.groups.isEmpty:
            let index = random.next(space.groups.count)
            guard space.groups[index].members.count > 1 else { return }
            let tab = space.groups[index].tabs.removeLast()
            space.groups[index].members.removeLast()
            space.tabs.append(tab)
            space.order.append(tab.id)
            protected[tab.id] = tab.site
        default: break
        }
    }

    func check(_ app: Organizer, _ mode: Mode, front: Space, other: Space, state: Readiness, totals: inout Totals) async throws {
        switch mode {
        case .automatic: totals.automatic += 1
        case .manual: totals.manual += 1
        case .refresh: totals.refresh += 1
        }
        let enabled = app.memory.settings.enabled
        let canAsk = mode == .manual ? clock.presence.awake
            : mode == .automatic && enabled && clock.presence.engaged && state.block == nil
        let before = await browser.writes.count
        var expected = front, final = state
        var changed: String?
        model.pattern = random.next(12)
        model.requests = []
        let interruption = random.next(10)
        model.interrupt = { [browser, clock, step] review in
            if interruption == 0 { clock.presence = absent }
            if interruption == 1 {
                final = Readiness(.playing, unavailable: state.unavailable, separate: state.separate)
                await browser.ready(final)
            }
            if interruption == 2, let id = review.tabs.first?.id {
                changed = id
                if let index = expected.tabs.firstIndex(where: { $0.id == id }) {
                    expected.tabs[index].title = "Another page \(step)"
                    expected.tabs[index].identity = "another page \(step)"
                    await browser.replace(expected, others: [other])
                }
            }
            if interruption == 3 { app.configure { $0.shareTitles.toggle() } }
        }
        await app.check(mode) { self.clock.presence }
        model.interrupt = nil
        let after = await browser.live
        let writes = await browser.writes.count - before
        totals.batches += writes
        if !model.requests.isEmpty {
            totals.requests += model.requests.count
            totals.fallbacks += model.requests.count - 1
            if interruption <= 3 { totals.interrupted += 1 }
            if interruption == 3 { try require(writes == 0, "Used an answer after privacy settings changed") }
            try require(canAsk, "Model ran during \(mode) while unavailable")
            switch model.requests[0].trigger {
            case .hourly: totals.hourly += 1
            case .burst: totals.bursts += 1
            case .focus: totals.focused += 1
            case .related: totals.related += 1
            case .manual: break
            }
            if mode == .automatic {
                try require(lastAutomatic.map { clock.now.timeIntervalSince($0) >= Watch.spacing } ?? true,
                            "Consecutive automatic runs too close")
                lastAutomatic = clock.now
            }
            for review in model.requests {
                let eligible = front.tabs.filter { !$0.site.hasSuffix("skip.example") && !state.unavailable.contains($0.id) }
                try require(review.space.key == front.key && review.ids.isSubset(of: eligible.map(\.id)),
                            "Sent a tab from another window, a container, a skipped site or a busy page")
                try require(review.ids.count == review.tabs.count && review.tabs.count <= Watch.limit,
                            "Repeated or oversized request")
                if mode == .automatic {
                    try require(!review.ids.isDisjoint(with: review.fresh), "Nothing new to review")
                    try require(review.tabs.allSatisfy { protected[$0.id] != $0.site }, "Asked again about an ungrouped tab")
                }
            }
        }
        if mode == .refresh || (mode == .automatic && (!clock.presence.engaged || final.block != nil)) {
            try require(writes == 0, "Moved tabs while away, blocked or refreshing")
        }
        try require(await browser.others[0] == other, "Changed a different window")
        try validatePages(expected, after)
        let moved = Set(expected.tabs.map(\.id)).subtracting(after.tabs.map(\.id))
        guard !moved.isEmpty else { return }
        totals.grouped += moved.count
        try require(Set(app.memory.undo?.targets.keys.map { $0 } ?? []) == moved, "Undo does not match the actual result")
        try require(moved.isDisjoint(with: final.unavailable), "Moved a busy tab or container")
        try require(!expected.tabs.contains { moved.contains($0.id) && $0.site.hasSuffix("skip.example") },
                    "Moved an excluded site")
        if let changed { try require(!moved.contains(changed), "Moved \(changed) after a page change") }
        if let active = expected.active, moved.contains(active) {
            try require(!after.groups.contains { $0.collapsed && $0.members.contains(active) }, "Hid the active tab")
        }
        for id in moved { protected[id] = nil }
        for group in expected.groups {
            let current = after.groups.first { $0.id == group.id }
            try require(current?.members.starts(with: group.members) == true, "Disturbed existing group members")
            if group.icon != .standard { try require(current?.icon == group.icon, "Overwrote a custom icon") }
        }
        for group in after.groups where !expected.order.contains(group.id) {
            try require(group.members.count >= 2, "Created a singleton group")
        }
    }

    func validateUndo(_ before: [Space], record: UndoRecord, totals: inout Totals) async throws {
        let after = await [browser.live] + browser.others
        for (old, current) in zip(before, after) {
            try validatePages(old, current)
            let existing = Set(old.tabs.map(\.id))
            let restored = current.tabs.filter { !existing.contains($0.id) }
            totals.restored += restored.count
            for tab in restored {
                try require(old.groups.contains {
                    $0.id == record.targets[tab.id] && $0.ordinary && $0.members.contains(tab.id)
                }, "Undo crossed into someone else's group")
                protected[tab.id] = tab.site
            }
        }
    }

    func validatePages(_ before: Space, _ after: Space) throws {
        func pages(_ space: Space) -> [Tab] {
            (space.ungrouped + space.groups.flatMap(\.tabs)).sorted { $0.id < $1.id }
        }
        try require(before.active == after.active && pages(before) == pages(after), "Lost, duplicated or changed a tab")
        let shared = Set(before.order).intersection(after.order)
        try require(before.order.filter(shared.contains) == after.order.filter(shared.contains), "Reordered stationary rows")
        for group in before.groups where !group.ordinary {
            try require(after.groups.contains(group), "Changed a pinned or shared group")
        }
    }

    func require(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Mismatch(description: "Seed \(seed), step \(step): \(reason)") }
    }
}

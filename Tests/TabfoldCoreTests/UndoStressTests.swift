import Foundation
import Testing
@testable import TabfoldCore

/// Set TABFOLD_UNDO_SESSIONS=4096 for a longer run. Replay a single case with
/// TABFOLD_UNDO_START=42 TABFOLD_UNDO_SESSIONS=1 swift test --jobs 2 --filter UndoStressTests
@Suite("Interrupted Undo histories") @MainActor
struct UndoStressTests {
    @Test func undoAcrossWindowsAndRestarts() async throws {
        let env = ProcessInfo.processInfo.environment
        let start = UInt64(env["TABFOLD_UNDO_START"] ?? "") ?? 0
        let count = max(1, Int(env["TABFOLD_UNDO_SESSIONS"] ?? "") ?? 4)
        var groupings = 0
        for offset in 0..<count {
            groupings += try await replay(seed: start &+ UInt64(offset))
        }
        if count > 4 {
            print("Undo from seed \(start), \(count) histories, \(groupings) groupings, \(groupings + count) attempts, \(2 * count) restarts")
        }
    }

    private func replay(seed: UInt64) async throws -> Int {
        var random = UndoShuffle(state: seed)
        let rounds = 3 + random.pick(8)
        let sizes = [3] + (1..<rounds).map { _ in 2 + random.pick(3) }
        let desk = group("desk", "Desk", [tab(90)]), keep = group("keep", "Keep", [tab(91)])
        var start = space(sizes.reduce(2 + random.pick(5), +), groups: [desk, keep])
        start.order = start.tabs.map(\.id)
        for id in [desk.id, keep.id] { start.order.insert(id, at: random.pick(start.order.count + 1)) }
        let browser = FakeBrowser(start), model = CounterModel(), clock = Clock()
        var app = organizer(browser, model, clock)
        var entries: [UUID] = [], targets: [[String: String]] = []
        var loose = start.tabs.map(\.id), members = [desk.id: desk.members, keep.id: keep.members]

        // Build the expected membership from our choices, independently of the receipts and undo plans.
        for (turn, size) in sizes.enumerated() {
            let sample = random.shuffled(Array(loose.indices))
            let here = sample.prefix(size).sorted()
            let there = sample.dropFirst(size).prefix(turn == 0 ? 2 : 0).sorted()
            let name = turn == 0 || random.pick(3) == 0 ? desk.name : "Topic \(turn)"
            let destination = name == desk.name ? desk.id : "g-\(name)"
            var suggestions = [Suggestion(name: name, tabs: here.map { $0 + 1 }, icon: .reading)]
            var selected: [String: String] = [:]
            for i in here { selected[loose[i]] = destination }
            members[destination, default: []] += here.map { loose[$0] }
            if !there.isEmpty {
                suggestions.append(Suggestion(name: "Trip", tabs: there.map { $0 + 1 }))
                members["g-Trip"] = there.map { loose[$0] }
                for i in there { selected[loose[i]] = "g-Trip" }
            }
            loose.removeAll { selected[$0] != nil }
            await model.reply(suggestions)
            clock.seconds += 10
            await app.check(.manual) { present }
            let entry = try #require(app.memory.history.first, "Seed \(seed), grouping \(turn)")
            try #require(app.memory.undo?.targets == selected, "Seed \(seed), grouping \(turn)")
            entries.append(entry.id)
            targets.append(selected)
        }

        // Move one group to a hidden window, move a tab by hand and change an icon and name.
        var home = await browser.live
        let trip = try #require(home.groups.first { $0.id == "g-Trip" }, "Seed \(seed)")
        let remote = try #require(members[trip.id], "Seed \(seed)")
        try #require(trip.members == remote, "Seed \(seed)")
        home.groups.removeAll { $0.id == trip.id }
        home.order.removeAll { $0 == trip.id }
        home.total -= trip.members.count
        var away = Space(window: "w2", profile: "p1", focused: false, shown: false,
                         tabs: [tab(92), tab(93)], groups: [trip], order: ["t92", trip.id, "t93"])
        let source = try #require(home.groups.firstIndex { $0.id == desk.id }, "Seed \(seed)")
        let destination = try #require(home.groups.firstIndex { $0.id == keep.id }, "Seed \(seed)")
        let moved = try #require(home.groups[source].tabs.dropFirst().first, "Seed \(seed)")
        try #require(targets[0][moved.id] == desk.id, "Seed \(seed)")
        home.groups[source].tabs.removeAll { $0.id == moved.id }
        home.groups[source].members.removeAll { $0 == moved.id }
        home.groups[source].name = "Renamed"
        home.groups[source].icon = .custom("symbol:star")
        home.groups[destination].tabs.append(moved)
        home.groups[destination].members.append(moved.id)
        members[desk.id]?.removeAll { $0 == moved.id }
        members[keep.id]?.append(moved.id)
        targets[0][moved.id] = nil
        await browser.replace(home, others: [away])

        // Interrupt the oldest undo. Undo at least one newer grouping before retrying the rest.
        var turns = random.shuffled(Array(sizes.indices.dropFirst()))
        turns.insert(0, at: 1 + random.pick(turns.count))
        var restored = Set<String>()
        for (step, turn) in ([0] + turns).enumerated() {
            let context = "Seed \(seed), step \(step), grouping \(turn)"
            if step < 2 { app = try restart(app.memory, browser, model, clock) }
            if turn == 0 && step > 0 {
                away.shown = true
                await browser.replace(await browser.live, others: [away])
            }
            await browser.stopAfter(step == 0 ? 1 : nil)
            await app.undo(entries[turn]) { present }
            let here = await browser.live, there = try #require(await browser.others.first, "\(context)")
            let back = Set((here.tabs + there.tabs).map(\.id)).intersection(targets[turn].keys)
            try #require(back.count == (step == 0 ? 1 : targets[turn].count), "\(context)")
            for id in back {
                let destination = try #require(targets[turn][id], "\(context)")
                targets[turn][id] = nil
                members[destination]?.removeAll { $0 == id }
                if members[destination]?.isEmpty == true { members[destination] = nil }
            }
            restored.formUnion(back)

            // Project the original rows onto the tabs still in this window. No gap scoring or
            // learned positions from the implementation participate in the expected order.
            let absent = Set(members.values.joined()).union(remote)
            let expected = start.order.filter { !absent.contains($0) }
            try #require(here.order.filter(start.order.contains) == expected, "\(context)")
            try #require(here.tabs == start.tabs.filter { !absent.contains($0.id) }, "\(context)")
            let rows = here.tabs.map(\.id) + here.groups.map(\.id)
            try #require(here.order.sorted() == rows.sorted(), "\(context)")
            let groups = here.groups + there.groups
            try #require(groups.count == members.count && groups.allSatisfy { members[$0.id] == $0.members }, "\(context)")
            let renamed = here.groups.first { $0.id == desk.id }
            try #require(renamed?.name == "Renamed" && renamed?.icon == .custom("symbol:star"), "\(context)")
            if !away.shown {
                try #require(there == away, "\(context)")
            } else {
                try #require(there.order == ["t92"] + remote + ["t93"], "\(context)")
                try #require(there.tabs.map(\.id) == there.order, "\(context)")
                try #require(app.memory.watches[there.key]?.protected == Set(remote), "\(context)")
            }
            try #require(app.memory.watches[here.key]?.protected == restored.subtracting(remote), "\(context)")
            let pending = targets.indices.reversed().filter { !targets[$0].isEmpty }
            try #require(app.memory.undos.compactMap(\.entry) == pending.map { entries[$0] }, "\(context)")
            try #require(app.memory.undos.map(\.targets) == pending.map { targets[$0] }, "\(context)")
            try #require(app.memory.history.map { $0.undone == true } == targets.reversed().map(\.isEmpty), "\(context)")
        }
        return entries.count
    }

    // Match LocalStore's on-disk format without touching the user's memory file.
    private func restart(_ memory: Memory, _ browser: FakeBrowser, _ model: CounterModel, _ clock: Clock) throws -> Organizer {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        return organizer(browser, model, clock, initial: try decoder.decode(Memory.self, from: encoder.encode(memory)))
    }
}

private struct UndoShuffle {
    var state: UInt64
    mutating func pick(_ count: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % count
    }
    mutating func shuffled<T>(_ values: [T]) -> [T] {
        var result = values
        for i in result.indices.dropFirst().reversed() { result.swapAt(i, pick(i + 1)) }
        return result
    }
}

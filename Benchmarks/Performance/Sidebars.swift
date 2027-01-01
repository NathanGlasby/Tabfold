// Run from the project root with a recent macOS SDK.
// swiftc -swift-version 6 -O -whole-module-optimization -num-threads 3 -parse-as-library \
//   Sources/TabfoldCore/*.swift Benchmarks/Performance/Sidebars.swift -o /tmp/tabfold-sidebars
// /tmp/tabfold-sidebars 20 100 1000 2000
//
// The inputs are invented. The clock excludes fixture setup, browser I/O and model inference.
// Compare the same tab counts on the same Mac. Times are microseconds per operation.
import Foundation

@main
struct Sidebars {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func main() throws {
        let counts = CommandLine.arguments.dropFirst().compactMap(Int.init)
        print("tabs,loose,groups,operation,batch,median_us,p95_us,result")
        for count in counts.isEmpty ? [20, 100, 1000, 2000] : counts {
            precondition(count >= 20)
            try run(count)
        }
    }

    /// Warm up first. Batch short operations to reduce timer noise.
    @inline(never)
    static func measure(_ space: Space, _ operation: String, _ work: () throws -> Int) rethrows {
        let expected = try work()
        func sample(_ batch: Int) throws -> Double {
            var result = 0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<batch { result += try work() }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(result == batch * expected)
            return Double(elapsed) / (1_000 * Double(batch))
        }
        let first = try sample(1)
        let batch = min(1_000, max(1, Int(2_000 / max(1, first))))
        let sorted = try (0..<21).map { _ in try sample(batch) }.sorted()
        print("\(space.total),\(space.tabs.count),\(space.groups.count),\(operation),\(batch),\(sorted[10]),\(sorted[19]),\(expected)")
    }

    static func run(_ count: Int) throws {
        let payload = try sidebar(count)
        let space = try Workspace.decode(payload).spaces[0]
        let idle = Watch(space: space, now: now)
        let settings = Settings()
        let later = now.addingTimeInterval(30)
        try measure(space, "decode") { try Workspace.decode(payload).spaces[0].total }
        measure(space, "observe-new-window") {
            var watch = Watch(now: now)
            watch.observe(space, now: later, focusedWork: false)
            return watch.pending.count
        }
        measure(space, "observe-unchanged") {
            var watch = idle
            watch.observe(space, now: later, focusedWork: false)
            return watch.known.count
        }
        measure(space, "schedule-idle") {
            idle.upcoming(in: space, settings: settings, now: later, lastAttempt: nil) == nil ? 0 : 1
        }
        var pending = idle
        pending.pending[space.tabs.last!.id] = now
        var related = space
        related.tabs[related.tabs.count - 1].site = space.tabs[0].site
        for (operation, input) in [("schedule-unrelated", space), ("schedule-related", related)] {
            measure(space, operation) {
                pending.upcoming(in: input, settings: settings, now: later, lastAttempt: nil)?.trigger == .related ? 1 : 0
            }
        }

        // A window with tabs reviewed at different times, some still waiting for their first turn.
        var rotating = pending
        for offset in 0..<12 {
            let ids = stride(from: offset, to: space.tabs.count - 1, by: 16).map { space.tabs[$0].id }
            rotating.reviewed(Set(ids), at: now.addingTimeInterval(Double(offset)))
        }
        let chosen = rotating.candidates(in: space)
        let ids = Set(chosen.map(\.id))
        measure(space, "candidates") { rotating.candidates(in: space).count }
        measure(space, "reviewed") {
            var watch = rotating
            watch.reviewed(ids, at: later)
            return watch.pending.count
        }
        let review = Review(space: space, tabs: chosen, fresh: [], trigger: .manual, shareTitles: true)
        let answer = Answer(groups: stride(from: 0, to: chosen.count - 1, by: 4).map { start in
            let index = start / 4
            let name = index.isMultiple(of: 2) && index / 2 < space.groups.count
                ? space.groups[index / 2].name : "Stockholm \(index)"
            return Suggestion(name: name, tabs: Array((start + 1)...min(start + 4, chosen.count)))
        })
        let plan = review.plan(answer)
        precondition(plan.moves.count == answer.groups.count)
        let after = grouped(space, by: plan)
        let record = plan.receipt(after: after, now: later)!
        precondition(record.restorable(in: after).count == plan.ids.count)
        measure(space, "plan") { review.plan(answer).moves.count }
        measure(space, "refit") { plan.fitted(to: space)?.moves.count ?? 0 }
        measure(space, "write-operations") { plan.operations.count }
        measure(space, "receipt") { plan.receipt(after: after, now: later)?.targets.count ?? 0 }
        measure(space, "restorable") { record.restorable(in: after).count }
        measure(space, "undo-operations") { record.operations(in: after).count }
    }

    /// Six loose tabs and a group of four per ten tabs. The last loose tab has no match.
    static func sidebar(_ count: Int) throws -> Data {
        typealias Row = [String: Any]
        func tab(_ index: Int) -> Row {
            ["type": "tab", "id": "tab-\(index)", "pinned": false,
             "url": "https://station\(index).example/products/details/\(index)",
             "title": "Guide to workshop\(index) prices and reviews | Station\(index)"]
        }
        var rows: [Row] = []
        for number in 0..<(count / 10) {
            let start = number * 10
            let members = (start..<(start + 4)).map(tab)
            rows.append(["type": "group", "id": "g\(number)", "name": "São Paulo \(number)",
                         "pinned": false, "items": members])
            rows += ((start + 4)..<(start + 10)).map(tab)
        }
        rows += ((count - count % 10)..<count).map(tab)
        let space: Row = ["profile": "testing", "shown": true, "activeTab": "tab-4", "tabs": rows]
        let window: Row = ["kind": "normal", "id": "sample", "focused": true, "spaces": [space]]
        return try JSONSerialization.data(withJSONObject: ["windows": [window]])
    }

    static func grouped(_ space: Space, by plan: Plan) -> Space {
        var after = space
        let tabs = Dictionary(uniqueKeysWithValues: space.tabs.map { ($0.id, $0) })
        let moved = plan.ids
        after.tabs.removeAll { moved.contains($0.id) }
        for move in plan.moves {
            let pages = move.ids.compactMap { tabs[$0] }
            if let index = after.groups.firstIndex(where: { $0.id == move.target }) {
                after.groups[index].members += move.ids
                after.groups[index].tabs += pages
                after.groups[index].icon = .custom(move.icon.ardiaValue)
            } else {
                let group = TabGroup(id: "new-\(after.groups.count)", name: move.name,
                                     members: move.ids, tabs: pages, icon: .custom(move.icon.ardiaValue))
                after.groups.append(group)
                after.order.insert(group.id, at: after.order.firstIndex(of: move.ids[0])!)
            }
        }
        after.order.removeAll(where: moved.contains)
        return after
    }
}

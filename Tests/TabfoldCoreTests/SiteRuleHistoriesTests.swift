import Foundation
import Testing
@testable import TabfoldCore

@Suite("Site rules in crowded sidebars")
struct SiteRuleHistoriesTests {
    private func plan(_ rules: SiteRules, in space: Space, manual: Bool = false) -> Plan {
        var watch = Watch(now: beginning)
        watch.observe(space, now: beginning, focusedWork: false)
        let batch = watch.candidates(in: space, manual: manual, rules: rules)
        let review = Review(space: space, tabs: batch, fresh: Set(watch.pending.keys),
                            trigger: manual ? .manual : .hourly, shareTitles: false)
        return rules.plan(for: review, apart: [])
    }

    @Test func aBlockedDestinationCannotTakeTheWholeBatch() throws {
        let travel = try SiteRule(name: "Trip", sites: ["rail.example"])
        let books = try SiteRule(name: "Books", sites: ["books.example"])
        let rules = SiteRules([travel, books])
        let tabs = (1...70).map { tab($0, site: "rail.example") } + [tab(71, site: "books.example")]
        let blocked = group("a", "Trip", [tab(81, site: "unrelated.example")])
        let safe = group("b", "Books", [tab(82, site: "books.example")])
        let space = Space(window: "w", profile: "p", tabs: tabs, groups: [blocked, safe])
        #expect(rules.eligibleTabs(in: space).map(\.id) == ["t71"])
        #expect(rules.eligibleTabs(in: space, includingSingletons: true).map(\.id) == ["t71"])
        for manual in [true, false] {
            #expect(plan(rules, in: space, manual: manual).ids == ["t71"])
        }
    }

    @Test func onlyPlaceableTabsCountAgainstTheLimit() throws {
        let trip = try SiteRule(name: "Trip", sites: ["rail.example", "tickets.skip.example"])
        let reading = try SiteRule(name: "Reading", sites: ["books.example"])
        let art = try SiteRule(name: "Sketching", sites: ["art.example"])
        let disabled = try SiteRule(name: "Coding", sites: ["dev.example"], enabled: false)
        let rules = SiteRules([trip, reading, art, disabled], excluding: ["skip.example"])
        let sites = ["rail", "tickets.skip", "books", "books", "art", "dev", "dev", "art"]
        let tabs = sites.enumerated().map { tab($0.offset + 1, site: $0.element + ".example") }
        let s = Space(window: "w", profile: "p", tabs: tabs).excluding([], apart: ["t8"])
        #expect(rules.eligibleTabs(in: s).map(\.id) == ["t3", "t4"])
        #expect(rules.eligibleTabs(in: s, includingSingletons: true).map(\.id) == ["t1", "t3", "t4", "t5"])
        var watch = Watch(now: beginning)
        watch.observe(s, now: beginning, focusedWork: false)
        watch.protected = ["t3"]
        #expect(watch.candidates(in: s, rules: rules).isEmpty)
        #expect(watch.candidates(in: s, manual: true, rules: rules).map(\.id) == ["t3", "t4"])
    }

    @Test func oneSlotLeftCanTakeAnExistingGroupButCannotSplitANewPair() throws {
        let trip = try SiteRule(name: "Trip", sites: ["rail.example"])
        let books = try SiteRule(name: "Books", sites: ["books.example"])
        let bike = try SiteRule(name: "Bike", sites: ["bike.example"])
        let rules = SiteRules([trip, books, bike])
        let tabs = (1...63).map { tab($0, site: "rail.example") } +
            [tab(64, site: "books.example"), tab(65, site: "books.example"), tab(66, site: "bike.example")]
        let groups = [group("b", "Bike", [tab(67, site: "bike.example")])]
        let first = Space(window: "w", profile: "p", tabs: tabs, groups: groups)
        let rest = Space(window: "w", profile: "p", tabs: Array(tabs[63...64]), groups: groups)
        for manual in [true, false] {
            let moves = plan(rules, in: first, manual: manual).moves
            #expect(moves.map(\.ids) == [tabs.prefix(63).map(\.id), ["t66"]])
            #expect(plan(rules, in: rest, manual: manual).moves.map(\.ids) == [["t64", "t65"]])
        }
    }

    @Test func changedOrConflictingIDsBlockOnlyTheUnsafeMove() throws {
        let trip = try SiteRule(name: "Trip", sites: ["rail.example"])
        let books = try SiteRule(name: "Books", sites: ["books.example"])
        let rules = SiteRules([trip, books])
        let tabs = [tab(1, site: "rail.example"), tab(2, site: "books.example"), tab(3, site: "books.example")]
        let original = Space(window: "w", profile: "p", tabs: tabs,
                             groups: [group("g", "Trip", [tab(80, site: "rail.example")])])
        let both = plan(rules, in: original)
        #expect(both.moves.count == 2)
        let expected = Set(["t2", "t3"])
        for id in ["g", "t80", "t1"] {
            var ambiguous = original
            ambiguous.groups.append(group(id, "Unknown", [tab(90)]))
            #expect(plan(rules, in: ambiguous).ids == expected)
            #expect(rules.fitted(both, to: ambiguous, apart: [])?.ids == expected)
        }
        var duplicate = original
        duplicate.tabs.append(tabs[0])
        #expect(plan(rules, in: duplicate).ids == expected)
        #expect(rules.fitted(both, to: duplicate, apart: [])?.ids == expected)
    }

    /// Replay a history with TABFOLD_RULE_START=42 TABFOLD_RULE_SESSIONS=1 swift test --filter SiteRuleHistoriesTests.
    @Test func crowdedWindows() async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = UInt64(environment["TABFOLD_RULE_START"] ?? "") ?? 1
        let count = max(1, Int(environment["TABFOLD_RULE_SESSIONS"] ?? "") ?? 4)
        var total = 0, batches = 0
        for offset in 0..<count {
            let seed = start &+ UInt64(offset)
            var random = Sequence(state: seed)
            let files = try SiteRule(name: "Filing", sites: ["files.example", "team.skip.example"])
            let books = try SiteRule(name: "Reading", sites: ["books.example", "journal.example"])
            let conflicts = try [
                SiteRule(name: "Library", sites: ["library.example", "old.example"]),
                SiteRule(name: "Records", sites: ["old.example"]),
                SiteRule(name: "Flights", sites: ["air.example"], enabled: false)
            ]
            let broken = try SiteRule(name: "Travel", sites: ["rail.example"])
            let deck = [files, books, broken] + conflicts
            let matcher = SiteRules(random.shuffle(deck), excluding: ["skip.example"])
            let ignored = ["rail.example", "library.example", "air.example", "team.skip.example", "other.example"]
            let blocked = (0..<(65 + random.pick(50))).map { tab($0, site: "rail.example") }
            let noise = (0..<32).map { tab(200 + $0, site: ignored[random.pick(ignored.count)]) }
            let filing = (0..<(2 + random.pick(90))).map { tab(300 + $0, site: "files.example") }
            let reading = (0..<(65 + random.pick(55))).map {
                tab(400 + $0, site: $0.isMultiple(of: 2) ? "books.example" : "journal.example")
            }
            let protected = Set(reading.filter { _ in random.pick(8) == 0 }.map(\.id))
            let apart = Set(reading.filter { _ in random.pick(10) == 0 }.map(\.id))
            let loose = random.shuffle(blocked + noise + filing + reading)
            let untouched = (1...42).map { group("ref\($0)", "Subject \($0)", [tab(600 + $0)]) }
            let known = group("books", "Reading", [tab(701, site: "books.example")])
            var unsafe = group("trip", "Travel", [tab(702, site: "rail.example")])
            switch random.pick(5) {
            case 0: unsafe.tabs[0].site = "other.example"
            case 1: unsafe.available = false
            case 2: unsafe.members.append("unknown")
            case 3: unsafe.tabs[0].split = true
            default: unsafe.name = "Trável"
            }
            let space = Space(window: "w", profile: "p", tabs: loose, groups: untouched + [unsafe, known])
            let browser = FakeBrowser(space)
            var watch = Watch(now: beginning)
            watch.protected = protected
            let wanted = Set((reading + filing).map(\.id)).subtracting(protected).subtracting(apart)
            var remaining = wanted
            while !remaining.isEmpty {
                let here = await browser.live.excluding(["skip.example"], apart: apart)
                watch.observe(here, now: beginning, focusedWork: false)
                let batch = watch.candidates(in: here, rules: matcher)
                let review = Review(space: here, tabs: batch, fresh: Set(watch.pending.keys), trigger: .burst, shareTitles: false)
                let answer = matcher.plan(for: review, apart: apart, protected: protected)
                try #require(!answer.ids.isEmpty && answer.ids.isSubset(of: remaining), "Seed \(seed)")
                try #require(batch.count <= Watch.limit && Set(batch.map(\.id)) == answer.ids, "Seed \(seed)")
                try #require(matcher.fitted(answer, to: here, apart: apart, protected: protected)?.moves == answer.moves,
                             "Seed \(seed)")
                let applied = try await browser.apply(answer.operations)
                try #require(applied, "Seed \(seed)")
                remaining.subtract(answer.ids)
                batches += 1
            }
            let result = await browser.live
            #expect(result.tabs == loose.filter { !wanted.contains($0.id) }, "Seed \(seed)")
            #expect(result.groups.prefix(untouched.count + 1) == untouched + [unsafe], "Seed \(seed)")
            #expect(result.groups.first { $0.id == "books" }?.members == known.members + loose.filter {
                wanted.contains($0.id) && books.sites.contains($0.site)
            }.map(\.id), "Seed \(seed)")
            #expect(result.groups.last?.members == loose.filter { $0.site == "files.example" }.map(\.id), "Seed \(seed)")
            total += wanted.count
        }
        if count > 4 { print("Rule histories from seed \(start), \(count) sessions, \(batches) batches, \(total) moves") }
    }

    private struct Sequence {
        var state: UInt64

        mutating func pick(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 32) % count
        }

        mutating func shuffle<T>(_ values: [T]) -> [T] {
            var result = values
            for i in result.indices.reversed() { result.swapAt(i, pick(i + 1)) }
            return result
        }
    }
}

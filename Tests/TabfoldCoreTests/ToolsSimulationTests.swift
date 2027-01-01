import Foundation
import Testing
@testable import TabfoldCore

/// Replay one history with TABFOLD_TOOLS_START=42 TABFOLD_TOOLS_SESSIONS=1 swift test --filter ToolsSimulationTests.
/// Each history uses all four paths in a different order. No live browser, models or files.
@MainActor @Suite("Mixed tab tools")
struct ToolsSimulationTests {
    @Test func privacyShowsOnlyTheDestinationsTheNextModelCanActuallySee() async throws {
        let uncertain = group("r", "Reference", [tab(5), tab(6)])
        let ready = group("c", "Coursework", [tab(7)])
        let browser = FakeBrowser(space(4, groups: [uncertain, ready]))
        let model = CounterModel(), app = organizer(browser, model)
        // Ardia lists both groups, then can't confirm one of the members.
        await browser.ready(Readiness(missing: ["t4", "t6"]))
        await app.check(.refresh) { present }
        let disclosed = try #require(app.request)
        #expect(disclosed.tabs.map(\.site) == ["site1.example", "site2.example", "site3.example"])
        #expect(disclosed.existing.map(\.name) == ["Coursework"])
        await app.check(.manual, action: .preview) { present }
        #expect(await model.reviews.last?.request == disclosed)

        app.cancelDraft()
        await browser.ready(Readiness())
        await app.check(.refresh) { present }
        let complete = try #require(app.request)
        #expect(complete.tabs.count == 4)
        #expect(complete.existing.map(\.name) == ["Reference", "Coursework"])
        await app.check(.manual, action: .preview) { present }
        #expect(await model.reviews.map(\.request) == [disclosed, complete])

        // The previous answer can't tell us whether a new tab is in a container.
        app.cancelDraft()
        await browser.replace(space(4, groups: [uncertain, ready]).adding(tab(8)))
        await browser.hideState(true)
        await app.check(.refresh) { present }
        #expect(app.request == nil)
        #expect(await model.reviews.count == 2)
        await browser.hideState(false)
        await browser.ready(Readiness(separate: ["t8"]))
        await app.check(.refresh) { present }
        #expect(app.request == complete)
    }

    @Test func privacyWaitsForTheBrowserToConfirmAnyChanges() async throws {
        let browser = FakeBrowser(space(4)), model = CounterModel(), app = organizer(browser, model)
        await app.check(.refresh) { present }
        let initial = try #require(app.request)
        await browser.replace(space(5))
        // The idle timer reads the new list but has no reason to organize it.
        await app.check(.automatic) { present }
        #expect(app.request == nil)
        await browser.ready(Readiness(separate: ["t5"]))
        await app.check(.refresh) { present }
        #expect(app.request == initial)

        await browser.miss(1)
        await app.check(.refresh) { present }
        #expect(app.request == nil)
        await browser.ready(Readiness(separate: ["t5", "t1"]))
        await app.check(.refresh) { present }
        #expect(app.request?.tabs.count == 3)
        #expect(await model.reviews.isEmpty)
        app.park(.waiting)
        #expect(app.request == nil)
    }

    @Test func mixedSessions() async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["TABFOLD_TOOLS_START"] ?? "") ?? 1
        let count = max(1, Int(environment["TABFOLD_TOOLS_SESSIONS"] ?? "") ?? 4)
        var totals = ToolTotals()
        for index in 0..<count {
            try await ToolSession(seed: first &+ UInt64(index)).run(&totals)
        }
        if count > 4 { print("Mixed tab tools from seed \(first), \(count) sessions, \(totals)") }
    }
}

private struct ToolTotals {
    var rejected = 0, applied = 0, restored = 0, restarts = 0
    var requests = 0, fallbacks = 0, localGroups = 0
}

private struct ToolMismatch: Error, CustomStringConvertible {
    let description: String
}

@MainActor private final class ToolSession {
    enum Path: CaseIterable { case pick, rules, apple, fallback }
    private let seed: UInt64
    private var state: UInt64
    private let clock = Clock(), browser: FakeBrowser, model = CounterModel()
    private let spare = Model("alternate")
    private let ready = Readiness(separate: ["t3"], missing: ["t4"])
    private let forbidden: Set<String> = ["t1", "t3", "t4", "t5", "t92"]
    private var app: Organizer
    private var stage = "initial"

    init(seed: UInt64) {
        self.seed = seed
        state = seed
        let starting = [
            tab(1, site: "start.skip.example", active: true), tab(2, site: "rail.example"),
            tab(3, site: "rail.example"), tab(4, site: "maps.example"), tab(5, site: "skip.example")
        ]
        let books = (6...21).map { tab($0, site: "books.example", title: "Synthetic title \($0)") }
        let reading = group("reading", "Reading lists", [tab(91, site: "books.example")], icon: .custom("personal"))
        let privateGroup = group("billing", "Private invoices", [tab(92, site: "billing.skip.example")])
        browser = FakeBrowser(Space(window: "w", profile: "p", active: "t1", tabs: starting + books,
                                    groups: [reading, privateGroup]))
        app = organizer(browser, model, clock)
    }

    private func draw(_ count: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % count
    }

    private func check(_ condition: Bool, _ issue: String) throws {
        guard condition else { throw ToolMismatch(description: "Seed \(seed), \(stage): \(issue)") }
    }

    private func restart(_ totals: inout ToolTotals) async throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        let bytes = try encoder.encode(app.memory)
        try check(!String(decoding: bytes, as: UTF8.self).contains("Synthetic title"), "A title reached disk")
        let copy = try decoder.decode(Memory.self, from: bytes)
        try check(copy.settings == app.memory.settings, "Settings did not survive a restart")
        app = organizer(browser, model, clock, initial: copy)
        await app.check(.refresh) { present }
        try check(app.draft == nil && !app.owesMoves, "A draft was revived")
        totals.restarts += 1
    }

    func run(_ totals: inout ToolTotals) async throws {
        let rail = try SiteRule(name: "Train connections", sites: ["rail.example", "maps.example"])
        let books = try SiteRule(name: "Reading lists", sites: ["books.example"])
        let titles = draw(2) == 0
        // A command can succeed even if the reply is lost.
        if draw(2) == 0 { await browser.loseReplies() }
        app.configure {
            $0.siteRules = [rail, books]
            $0.method = .rules
            $0.excluded = ["skip.example"]
            $0.shareTitles = titles
            $0.second = spare
            $0.usesAppleIntelligence = true
            $0.pause(until: time(900))
        }
        await browser.ready(ready)
        await app.check(.refresh) { present }
        app.keepLoose(tab(2, site: "rail.example"), true)
        var start = await browser.live
        for number in 22...25 {
            start = start.adding(tab(number, site: number.isMultiple(of: 2) ? "rail.example" : "maps.example"))
        }
        await browser.replace(start)
        try await restart(&totals)
        clock.seconds = 899
        await app.check(.automatic) { present }
        try check(await browser.writes.isEmpty, "Grouped during a pause")
        clock.seconds = 900
        await app.check(.automatic) { present }
        try check(app.memory.settings.enabled && app.isKeptLoose("t2"), "Resume lost a setting")
        let trains = Set(["t22", "t23", "t24", "t25"])
        try check(await browser.live.groups.last?.members == ["t22", "t23", "t24", "t25"], "Wrong automatic rule")
        try check(await model.asked.isEmpty, "A local rule called a model")
        totals.localGroups += 1
        let index = try await app.searchIndex()
        try check(forbidden.isDisjoint(with: index.results().map(\.id)), "Find exposed a private or missing tab")

        // Keep automatic checks off while the user tries each manual path.
        app.configure { $0.pause(until: nil) }
        let failure = TabfoldError.model("Simulated failure", wait: 30)
        await model.fail(failure, only: .luna)
        let useApple = draw(2) == 0
        if useApple { await model.fail(failure, only: spare) }
        var paths = Path.allCases, expected = trains
        while !paths.isEmpty {
            let path = paths.remove(at: draw(paths.count))
            let calls: [Model]
            switch path {
            case .rules, .pick: calls = []
            case .apple: calls = [.apple]
            case .fallback: calls = useApple ? [.luna, spare, .apple] : [.luna, spare]
            }
            let name = path == .apple ? "Book club" : "Reading lists"
            await model.reply([.init(name: name, tabs: Array(1...32))])
            app.configure {
                $0.method = path == .apple ? .apple : path == .rules ? .rules : .chatGPT
            }
            let before = await browser.live
            let newGroup = path == .apple || (path == .pick && draw(2) == 0)
            let target = newGroup ? (path == .pick ? "Chosen books" : "Edited books") : "Reading lists"
            var loose = before.tabs.filter { $0.site == "books.example" }.map(\.id)
            var chosen = Set<String>()
            let size = newGroup ? 2 + draw(2) : 1 + draw(3)
            for _ in 0..<size { chosen.insert(loose.remove(at: draw(loose.count))) }
            let ordered = before.tabs.map(\.id).filter(chosen.contains)
            for stale in [true, false] {
                stage = "\(path) \(stale ? "interrupted" : "accepted")"
                // Sometimes several entries will share the same on-disk timestamp.
                clock.seconds += Double(1 + draw(5)) / 10
                let writes = await browser.writes.count, asked = await model.asked.count
                await app.check(.manual, action: path == .pick ? .pick : .preview) { present }
                let draft = try #require(app.draft, "Seed \(seed), \(stage)")
                var choice = draft.selection
                choice.included = chosen
                if newGroup { choice.names[0] = target }
                if path == .pick && !newGroup { choice.target = "reading" }
                try check(!draft.destinations.contains { $0.id == "billing" }, "Offered a private destination")
                try check(draft.issue(with: choice) == nil, "Could not edit the selection")
                try check(await browser.live == before, "Moved tabs before approval")
                await app.check(.automatic) { present }
                let first = try #require(before.tabs.first { chosen.contains($0.id) })
                if stale { try await interrupt(first, existing: !newGroup, totals: &totals) }
                await app.apply(choice) { present }
                await app.apply(choice) { present }
                try check(await Array(model.asked.dropFirst(asked)) == calls, "Wrong model chain or repeated request")
                try check(await browser.writes.count == writes + (stale ? 0 : 1), "Unexpected browser write")
                try check(app.draft == nil && !app.owesMoves, "A selection stayed live")
                totals.fallbacks += max(0, calls.count - 1)
                if stale {
                    totals.rejected += 1
                    await browser.replace(before)
                    await browser.ready(ready)
                    app.configure { $0.excluded = ["skip.example"] }
                } else {
                    let live = await browser.live
                    let moved = Set(before.tabs.map(\.id)).subtracting(live.tabs.map(\.id))
                    try check(moved == chosen, "Moved tabs outside the selection")
                    let group = try #require(live.groups.first { $0.name == target }, "Seed \(seed), \(stage)")
                    let previous = before.groups.first { $0.id == group.id }?.members ?? []
                    try check(group.members == previous + ordered, "Selection lost its sidebar order")
                    let receipt = Dictionary(uniqueKeysWithValues: chosen.map { ($0, group.id) })
                    try check(app.memory.undo?.targets == receipt, "Undo targets differ from the selection")
                    expected.formUnion(chosen)
                    totals.applied += 1
                    if path == .pick || path == .rules { totals.localGroups += 1 }
                }
            }
        }

        stage = "undo"
        try await restart(&totals)
        var entries = app.memory.undos.compactMap(\.entry)
        try check(entries.count == 5, "Missing a grouping")
        while !entries.isEmpty {
            await app.undo(entries.remove(at: draw(entries.count))) { present }
            if entries.count == 2 { try await restart(&totals) }
        }
        let restored = await browser.live
        try check(restored == start, "Undo changed the original sidebar")
        try check(!app.canUndo && expected.allSatisfy(app.isKeptLoose), "Restored tabs lost protection")
        totals.restored += expected.count

        stage = "next automatic check"
        app.configure { $0.method = .chatGPT; $0.enabled = true }
        let release = draw(2) == 0
        if release { app.keepLoose(tab(2, site: "rail.example"), false) }
        await browser.replace(restored.adding(tab(26, site: "books.example")))
        await app.check(.refresh) { present }
        let old = await model.asked.count
        clock.seconds += 3601
        await app.check(.automatic) { present }
        let reviews = await model.reviews
        try check(reviews.count > old, "New tabs stopped being reviewed")
        for request in reviews.dropFirst(old) {
            try check(request.ids.isDisjoint(with: expected), "Sent an undone tab back to a model")
            try check(request.ids.contains("t2") == release, "Ignored Keep Loose or Allow")
        }
        for review in reviews {
            try check(review.ids.isDisjoint(with: forbidden), "Sent an excluded, missing or separate tab")
            let payload = review.request
            try check(!payload.existing.contains { $0.name == "Private invoices" }, "Disclosed an excluded group")
            try check(titles || payload.tabs.allSatisfy { $0.title == nil }, "Shared a disabled title")
        }
        try check(app.memory.attempts.count == reviews.count, "Wrong request count")
        totals.requests += reviews.count
        totals.fallbacks += reviews.count - old - 1
    }

    private func interrupt(_ selected: Tab, existing: Bool, totals: inout ToolTotals) async throws {
        let event = draw(existing ? 11 : 8)
        stage += ", interruption \(event)"
        switch event {
        case 0: await browser.turnPage(selected.id)
        case 1: await browser.ready(Readiness(missing: [selected.id]))
        case 2: await browser.ready(Readiness(separate: [selected.id]))
        case 3: app.configure { $0.excluded.append(selected.site) }
        case 4: app.cancelDraft()
        case 5: clock.seconds += 601
        case 6: try await restart(&totals)
        case 7: await browser.ready(Readiness(.hidden))
        case 8: await browser.ready(Readiness(missing: ["t91"]))
        default:
            var changed = await browser.live
            if event == 9 {
                changed.groups[0].name = "Someone renamed this group"
            } else {
                changed.groups[0].collapsed = true
                changed = changed.looking(at: selected.id)
            }
            await browser.replace(changed)
        }
    }
}

import Foundation
import Testing
@testable import TabfoldCore

@Suite("Find in large and changing sidebars")
struct LargeSearchTests {
    private static func index(_ spaces: [Space]) -> TabSearch {
        let states = Dictionary(uniqueKeysWithValues: spaces.map { ($0.key, Readiness()) })
        return TabSearch(current: spaces[0], snapshot: Workspace(spaces: spaces), excluding: [], readiness: states)
    }

    private static func windows(_ count: Int, pages: Int) -> [Space] {
        (0..<count).map { window in
            let tabs = (0..<pages).map { i in
                let title = switch i % 5 {
                case 0: "Café ground plans \(i)"
                case 1: "東京の喫茶店 \(i)"
                case 2: "Check-in at the old station \(i)"
                case 3: "Timetables for local trains \(i)"
                default: "Portable keyboard review \(i)"
                }
                let id = "\(window)-\(i)"
                return Tab(id: id, site: "archive\(window).example", title: title, identity: "page-\(id)")
            }
            let split = pages / 2
            let collections = stride(from: split, to: pages, by: 20).map { offset in
                let chunk = Array(tabs[offset..<min(offset + 20, pages)])
                return group("batch-\(window)-\(offset)", "Research", chunk)
            }
            return Space(window: "w\(window)", profile: "travel", focused: window == 0,
                         tabs: Array(tabs.prefix(split)), groups: collections)
        }
    }

    @Test func exactPhraseAndWordOrderBeatScatteredTerms() {
        let titles = ["Station reopening at the old mill", "Old stone station", "At the old station",
                      "Old station café", "Old Station"]
        let tabs = titles.enumerated().map { tab($0.offset, title: $0.element) }
        let index = Self.index([Space(window: "w", profile: "p", tabs: tabs)])
        let expected = ["t4", "t3", "t2", "t0", "t1"]
        #expect(index.results(" OLD  station\n").map(\.id) == expected)
        #expect(index.results("old station").map(\.id) == expected)
        #expect(index.results("  ＯＬＤ\tstation").map(\.id) == expected)
        #expect(index.results("old station site0").map(\.id) == ["t0"])
    }

    @Test func equivalentUnicodeSpellingsFindTheSameTabs() {
        let titles = ["한글", "ا\u{654}فكار", "Straße", "Στάσεις", "ｶﾌｪ", "Café"]
        let tabs = titles.enumerated().map { tab($0.offset, title: $0.element) }
        let index = Self.index([Space(window: "w", profile: "p", tabs: tabs)])
        for (i, query) in ["한글", "أفكار", "STRASSE", "στασεισ", "カフェ", "cafe\u{301}"].enumerated() {
            #expect(index.results(query).map(\.id) == ["t\(i)"], "\(query)")
        }
    }

    @Test func literalSearchMatchesFoundationAcrossStringBoundaries() {
        let titles = ["", "a", "CAFE", "café!", "Café", "ピアノ", "ا\u{654}فكار", "topic \u{0} end", "한글",
                      "topic", "An old topic", "Hauptstraße", "A long title containing the word piano in a sentence"]
        let tabs = titles.enumerated().map { Tab(id: String($0.offset), site: "x.example", title: $0.element) }
        let index = Self.index([Space(window: "w", profile: "p", tabs: tabs)])
        func fold(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                          locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
        }
        for term in ["Café", "end", "\u{0}", "TOPIC", "PIANO", "ピア", "글", "أفكار", "STRASSE", "archive"] {
            let expected = titles.indices.compactMap { i -> (position: Int, score: Int)? in
                let field = fold(titles[i])
                guard let range = field.range(of: fold(term), options: .literal) else { return nil }
                if range.lowerBound != field.startIndex { return (i, 2) }
                return (i, range.upperBound == field.endIndex ? 0 : 1)
            }.sorted { $0.score < $1.score }
            #expect(index.results(term).map(\.id) == expected.map { String($0.position) }, "\(term)")
        }
    }

    /// The sidebar can change after the first lookup but before Ardia tells
    /// us which of its tabs are in containers.
    private actor ChangingBrowser: BrowserClient {
        var snapshot: Workspace
        var replacement: Workspace?
        var focused = [String]()
        init(_ spaces: [Space]) { snapshot = Workspace(spaces: spaces) }
        func replace(_ spaces: [Space]) { snapshot = Workspace(spaces: spaces) }
        func replaceWhileChecking(_ spaces: [Space]) { replacement = Workspace(spaces: spaces) }
        func workspace() -> Workspace { snapshot }
        func readiness(_ space: Space) -> Readiness {
            if let replacement {
                snapshot = replacement
                self.replacement = nil
            }
            return Readiness()
        }
        func apply(_ operations: [BrowserOperation]) -> Bool { false }
        func focus(_ tab: String) -> Bool { focused.append(tab); return true }
    }

    @MainActor @Test func switchingUsesTheLastSidebarAfterContainerChecks() async throws {
        let origin = space(2)
        let tab = Tab(id: "pick", site: "tickets.example", title: "Train seat", identity: "seat")
        let destination = Space(window: "w2", profile: "p1", focused: false, tabs: [tab])
        var navigated = destination
        navigated.tabs[0].identity = "payment"
        var hidden = destination
        hidden.shown = false
        let duplicate = Space(window: "w3", profile: "other", focused: false, shown: false, tabs: [tab])
        let regrouped = Space(window: "w2", profile: "p1", focused: false, tabs: [],
                             groups: [group("g", "Trips", [tab])])
        for (name, final) in [("navigated", [origin, navigated]), ("closed", [origin]),
                              ("reappeared", [origin, destination]),
                              ("hidden", [origin, hidden]), ("duplicate", [origin, destination, duplicate]),
                              ("regrouped", [origin, regrouped])] {
            let browser = ChangingBrowser([origin, destination])
            let app = Organizer(browser: browser, classifier: CounterModel(), store: nil, now: { beginning })
            await app.check(.refresh) { present }
            let index = try await app.searchIndex()
            let selected = try #require(index.results("seat", in: .allWindows).first)
            if name == "reappeared" { await browser.replace([origin, navigated]) }
            await browser.replaceWhileChecking(final)
            let switched = await app.show(selected)
            #expect(switched == (name == "regrouped"), "\(name)")
            #expect(await browser.focused == (name == "regrouped" ? ["pick"] : []), "\(name)")
        }
    }

    /// TABFOLD_SEARCH_BENCHMARK=1 swift test -c release --filter LargeSearchTests/searchSpeed
    /// Measure synthetic tabs only. Timings help compare builds without machine-dependent test thresholds.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_SEARCH_BENCHMARK"] == "1"))
    func searchSpeed() {
        for count in [1, 10] {
            let spaces = Self.windows(count, pages: 1_000)
            let index = Self.index(spaces)
            let clock = ContinuousClock()
            func measure(_ label: String, _ body: () -> Int) {
                var checksum = 0
                let samples = (0..<11).map { _ in
                    let t = clock.measure { checksum += body() }.components
                    return Double(t.seconds) * 1e3 + Double(t.attoseconds) * 1e-15
                }.sorted()
                let median = String(format: "%.3f", samples[samples.count / 2])
                print("Find \(count * 1_000) tabs, \(label), median \(median) ms, checksum \(checksum)")
            }
            measure("index") { Self.index(spaces).windowCount }
            for query in ["cafe", "東京", "plans 500", "Research archive0 timetable", "missing", "archive"] {
                measure(query) { index.results(query, in: .allWindows).count }
            }
        }
    }
}

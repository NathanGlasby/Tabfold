import Foundation
import Testing
@testable import TabfoldCore

/// Disposable Ardia only. The write pass leaves two sample groups merged.
/// Run the read-only benchmark first, with all seven pages loaded.
@Suite("Ardia public-page benchmark", .serialized)
struct ArdiaBenchmarks {
    private func fixture() async throws -> (Ardia, Space) {
        let path = try #require(ProcessInfo.processInfo.environment["TABFOLD_PUBLIC_FIXTURE"])
        let url = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL
        try #require(url.path.hasPrefix("/tmp/tf15.") || url.path.hasPrefix("/private/tmp/tf15."))
        let browser = Ardia(dataDirectory: url)
        let workspace = try await browser.workspace()
        try #require(workspace.spaces.count == 1)
        let space = try #require(workspace.visible())
        try #require(space.window == "w-bench" && space.groups.isEmpty && space.total == 7)
        try #require(space.tabs.map(\.id) == ["t-seed"] + (1...6).map { "t-bench-\($0)" })
        try #require(space.tabs.map(\.site) == ["swift.org", "docs.swift.org", "github.com", "docs.python.org", "python.org", "github.com", "example.org"])
        try #require(space.tabs.allSatisfy { !$0.title.isEmpty })
        return (browser, space)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_PUBLIC_FIXTURE"] != nil))
    func publicPageTiming() async throws {
        let (browser, space) = try await fixture()
        var times = [Int]()
        for _ in 0..<30 {
            let start = Date()
            let fresh = try #require(try await browser.workspace().visible())
            let readiness = try await browser.readiness(fresh)
            times.append(Int(-start.timeIntervalSinceNow * 1000))
            try #require(fresh.key == space.key && fresh.order == space.order && readiness.unavailable.isEmpty)
        }
        times.sort()
        print("30 sidebar and readiness checks, milliseconds: median \(times[15]), p95 \(times[28]), max \(times[29])")
        let review = Review(space: space, tabs: space.tabs, fresh: [], trigger: .manual, shareTitles: true)
        guard AppleIntelligence.state == .ready else {
            print("Apple Intelligence: \(AppleIntelligence.state)")
            return
        }
        let ids = space.tabs.map(\.id)
        let expected = [Set(ids.prefix(3)), Set(ids[3...5])]
        for i in 1...3 {
            let start = Date()
            do {
                let answer = try await AppleIntelligence().suggest(review, patience: 90)
                let groups = review.plan(answer).moves.map { Set($0.ids) }
                print("Grouped indexes", groups.map { group in ids.indices.filter { group.contains(ids[$0]) } })
                let correct = expected.count { groups.contains($0) }
                print("On-device run \(i): \(correct) exact projects of 2, \(groups.count) groups, \(Int(-start.timeIntervalSinceNow * 1000)) ms")
            } catch {
                print("On-device run \(i) failed after \(Int(-start.timeIntervalSinceNow * 1000)) ms: \(error.localizedDescription)")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_MERGE_FIXTURE"] == "1")) @MainActor
    func mergeInSpareWindow() async throws {
        let (browser, space) = try await fixture()
        let ids = space.tabs.map(\.id)
        try #require(space.active == ids[0])
        try #require(try await browser.readiness(space) == Readiness())
        let writes: [BrowserOperation] = [
            .create(name: "Python Docs", tabs: [ids[3], ids[4]], before: nil, icon: .reading),
            .create(name: "Python docs", tabs: [ids[5]], before: nil, icon: .code)
        ]
        try #require(try await browser.apply(writes))
        let app = Organizer(browser: browser, classifier: CounterModel(), store: nil)
        await app.check(.refresh) { background }
        let merge = try #require(app.space?.cleanupSuggestions.first)
        let start = Date()
        let ok = await app.merge(merge) { background }
        print("Merge in \(Int(-start.timeIntervalSinceNow * 1000)) ms: \(app.note ?? "No reply")")
        #expect(ok)
        let final = try #require(try await browser.workspace().visible())
        #expect(final.total == space.total && final.active == space.active)
        #expect(final.groups.count == 1 && final.groups.first?.members == Array(ids[3...5]))
        #expect(final.groups.first?.icon == merge.destination.icon)
    }
}

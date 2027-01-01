import Foundation
import Testing
@testable import TabfoldCore

private let sol = Model("gpt-6.2-sol"), astra = Model("gpt-6.3-astra")
private let limit = TabfoldError.model("ChatGPT reached a usage limit.", wait: 3600)

/// Which model sorts the tabs, and who steps in when it can't.
@Suite("Models") @MainActor
struct ModelTests {
    /// GPT-6 Luna first, then Sol, then the Mac itself.
    private func everyone(_ clock: Date = beginning) -> Memory {
        var memory = Memory()
        memory.settings.second = sol
        memory.settings.usesAppleIntelligence = true
        return memory
    }

    // MARK: Choosing

    @Test func modelsHaveNamesPeopleKnow() {
        for (id, name, short) in [("gpt-6-luna", "GPT-6 Luna", "Luna"), ("gpt-6.1-terra", "GPT-6.1 Terra", "Terra"),
                                  ("gpt-7", "GPT-7", "GPT-7"), ("gpt-6-luna-mini", "GPT-6 Luna Mini", "Mini"),
                                  ("o9", "o9", "o9"), ("apple-intelligence", "Apple Intelligence", "Apple Intelligence")] {
            #expect(Model(id).name == name && Model(id).short == short)
        }
    }

    @Test func aStandInNeverIsTheSameModelTwice() throws {
        var settings = Settings()
        #expect(settings.models == [.luna] && settings.second == nil && !settings.usesAppleIntelligence)
        settings.second = .luna
        #expect(settings.models == [.luna])
        settings.second = sol
        #expect(settings.models == [.luna, sol])
        // Picking the stand-in swaps the two. Picking a third one leaves it alone.
        settings.first = sol
        #expect(settings.models == [sol, .luna])
        settings.first = astra
        settings.usesAppleIntelligence = true
        #expect(settings.models == [astra, .luna, .apple])
        let saved = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        #expect(saved == settings)
        settings.first = sol
        settings.second = nil
        settings.usesAppleIntelligence = false
        #expect(settings.models == [sol])
    }

    /// Someone who never touches this keeps the file they had, and their choice of model survives it.
    @Test func olderSettingsMeanLunaAlone() throws {
        let old = Data(#"{"enabled":true,"bursts":true,"focus":true,"shareTitles":true,"excluded":[]}"#.utf8)
        #expect(try JSONDecoder().decode(Settings.self, from: old).models == [.luna])
        let fresh = String(decoding: try JSONEncoder().encode(Settings()), as: UTF8.self)
        #expect(!fresh.contains("model") && !fresh.contains("fallback") && !fresh.contains("apple"))
    }

    @Test func codexsListLeavesOutWhatCannotBePicked() {
        let catalog = """
        {"models":[
          {"slug":"gpt-6.2-sol","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]},
          {"slug":"gpt-reserve","visibility":"hide","supported_reasoning_levels":[{"effort":"low"}]},
          {"slug":"gpt-9-max","visibility":"list","supported_reasoning_levels":[{"effort":"max"}]},
          {"slug":"--sandbox","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]},
          {"slug":"gpt-6-luna","visibility":"list","supported_reasoning_levels":[{"effort":"low"}],"priority":9}]}
        """
        #expect(Codex.models(in: Data(catalog.utf8)) == [sol, .luna])
        #expect(Codex.models(in: Data("Error: unknown command".utf8)).isEmpty && Codex.models(in: Data()).isEmpty)
    }

    /// Whichever it is, sorting tabs gets the lowest setting.
    @Test func everyModelRunsAtItsLowestSetting() {
        for model in [Model.luna, sol, astra] {
            let list = Codex.arguments(schema: URL(filePath: "/tmp/schema.json"), model: model)
            #expect(list.starts(with: ["exec", "--model", model.id, "-c", #"model_reasoning_effort="low""#]))
        }
    }

    // MARK: Stepping in

    @Test func theFallbackGetsTheSameTabsRightAway() async throws {
        let b = FakeBrowser(space(4)), m = CounterModel([.init(name: "Work", tabs: [2,3])]), app = organizer(b, m, initial: everyone())
        await m.fail(limit, only: .luna)
        await app.check(.manual) { present }
        #expect(await m.asked == [.luna, sol])
        let requests = await m.reviews.map(\.request)
        #expect(requests.count == 2 && requests[0] == requests[1])
        // Nobody waits long for a model that has someone to step in for it.
        #expect(await m.patience == [45, 45])
        #expect(app.trouble == nil && app.waitingToMove == 0 && app.memory.retryAfter == nil)
        // Both count as AI runs, and the activity list says who it was.
        let line = try #require(app.memory.history.first)
        #expect(app.memory.attempts.count == 2 && app.memory.history.count == 1)
        #expect(line.moved == 2 && line.standIn == sol)
        #expect(app.helper == sol && app.setbacks[.luna]?.message == limit.localizedDescription && app.setbacks[sol] == nil)

        // Luna works again.
        await m.fail(nil, only: .luna)
        await m.reply([])
        await app.check(.manual) { present }
        #expect(await m.asked.last == .luna)
        #expect(app.helper == nil && app.setbacks.isEmpty && app.memory.history[0].standIn == nil)
        #expect(app.note == "Luna found no clear matches among 2 tabs.")
    }

    @Test func appleIntelligenceComesLast() async {
        let b = FakeBrowser(space(4)), m = CounterModel(), app = organizer(b, m, initial: everyone())
        await m.fail(limit, only: .luna)
        await m.fail(.model("Sol took too long to answer. Your tabs are unchanged.", wait: 600), only: sol)
        await app.check(.manual) { present }
        let asked = await m.asked, patience = await m.patience
        #expect(asked == [.luna, sol, .apple] && patience == [45, 45, 90])
        #expect(app.note == "Apple Intelligence found no clear matches among 4 tabs." && app.helper == .apple)
    }

    /// If nobody is signed in, another model of ChatGPT can't help either.
    @Test func aBrokenCodexIsOnlyAskedOnce() async {
        let b = FakeBrowser(space(4)), m = CounterModel(), app = organizer(b, m, initial: everyone())
        await m.fail(Codex.signedOut, only: .luna)
        await app.check(.manual) { present }
        #expect(await m.asked == [.luna, .apple])
        #expect(app.memory.attempts.count == 2 && app.trouble == nil)
    }

    @Test func ifNobodyCanHelpEachReasonIsNamedOnce() async {
        let b = FakeBrowser(space(4)), c = Clock(), m = CounterModel(), app = organizer(b, m, c, initial: everyone())
        await m.fail(limit, only: .luna)
        await m.fail(limit, only: sol)
        await m.fail(.model("Apple Intelligence is still getting ready.", wait: 600), only: .apple)
        await app.check(.manual) { present }
        let words = "ChatGPT reached a usage limit. Apple Intelligence is still getting ready. Your tabs are unchanged."
        // The first one that may work again ends the wait.
        #expect(app.trouble == Trouble(kind: .model, message: words, until: time(600)))
        #expect(app.memory.history.map(\.message) == [words] && app.memory.attempts.count == 3)
        #expect(app.setbacks.count == 3 && app.helper == nil)

        // Another choice deserves another try at once.
        app.configure { $0.first = astra }
        #expect(app.trouble == nil && app.memory.retryAfter == nil)
    }

    /// "If I'm in the living room, there should be no AI runs at all."
    @Test func nobodyElseIsAskedOnceThePersonHasLeft() async {
        for leaves in [true, false] {
            let b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel(effect: { await MainActor.run { if leaves { c.presence = background } } })
            let app = organizer(b, m, c, initial: everyone())
            await m.fail(limit, only: .luna)
            await app.check(.refresh) { present }
            await b.replace(space(6))
            for _ in 0..<6 { c.seconds += 20; await app.check(.automatic) { c.presence } }
            #expect(await m.asked == (leaves ? [.luna] : [.luna, sol]))
            #expect(app.trouble?.kind == (leaves ? .model : nil))
        }
    }

    @Test(arguments: [Readiness.Block.playing, .fullScreen, .loading, .hidden])
    func anAutomaticFallbackWaitsWhenTheWindowBecomesBusy(_ block: Readiness.Block) async {
        let b = FakeBrowser(space(2)), c = Clock()
        let m = CounterModel(effect: { await b.ready(Readiness(block)) })
        let app = organizer(b, m, c, initial: everyone())
        await m.fail(limit, only: .luna)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        for _ in 0..<4 { c.seconds += 20; await app.check(.automatic) { present } }

        #expect(await m.asked == [.luna])
        #expect(app.memory.attempts.count == 1)
        #expect(await b.writes.isEmpty)
    }

    @Test func anAutomaticFallbackDoesNotUseAWindowThatLostFocus() async {
        let b = FakeBrowser(space(2)), c = Clock()
        let m = CounterModel(effect: {
            var original = space(6)
            original.focused = false
            let front = Space(window: "w2", profile: original.profile, tabs: [tab(7)])
            await b.replace(original, others: [front])
        })
        let app = organizer(b, m, c, initial: everyone())
        await m.fail(limit, only: .luna)
        await app.check(.refresh) { present }
        await b.replace(space(6))
        for _ in 0..<4 { c.seconds += 20; await app.check(.automatic) { present } }

        #expect(await m.asked == [.luna])
        #expect(app.memory.attempts.count == 1)
        #expect(await b.writes.isEmpty)
    }

    @Test func aFallbackNeedsTheSameVisibleProfileAndReadyPages() async {
        enum Change: CaseIterable { case profile, window, video, busy, container, navigation, hiddenSibling }
        for change in Change.allCases {
            let b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel(effect: {
                var original = space(6)
                switch change {
                case .profile:
                    // Every profile in the focused window carries the same focused flag.
                    original.shown = false
                    var other = space(2)
                    other.profile = "p2"
                    await b.replace(original, others: [other])
                case .window:
                    original.focused = false
                    var other = space(2)
                    other.window = "w2"
                    await b.replace(original, others: [other])
                case .video: await b.ready(Readiness(.playing))
                case .busy: await b.ready(Readiness(unavailable: ["t5"]))
                case .container: await b.ready(Readiness(separate: ["t5"]))
                case .navigation: await b.turnPage("t5")
                case .hiddenSibling:
                    var other = space(2)
                    other.profile = "p2"
                    other.shown = false
                    await b.replace(other, others: [original])
                }
            })
            let app = organizer(b, m, c, initial: everyone())
            await m.fail(limit, only: .luna)
            await app.check(.refresh) { present }
            await b.replace(space(6))
            await app.check(.refresh) { present }
            c.seconds = 60
            await app.check(.automatic) { present }
            let expected: [Model] = change == .hiddenSibling ? [.luna, sol] : [.luna]
            #expect(await m.asked == expected, "\(change)")
            #expect(app.memory.attempts.count == expected.count)
            #expect(await b.writes.isEmpty)
        }
    }

    @Test func changingTheModelChainStopsAFallbackAlreadyInProgress() async {
        @MainActor final class Box { weak var app: Organizer? }
        for change in [{ $0.first = astra }, { $0.second = nil }, { $0.usesAppleIntelligence = false }]
            as [@Sendable (inout TabfoldCore.Settings) -> Void] {
            let box = Box()
            let m = CounterModel(effect: { await MainActor.run { _ = box.app?.configure(change) } })
            let app = organizer(FakeBrowser(space(4)), m, initial: everyone())
            box.app = app
            await m.fail(limit, only: .luna)
            await app.check(.manual) { present }
            #expect(await m.asked == [.luna])
            #expect(app.memory.attempts.count == 1 && app.memory.retryAfter == nil)
            #expect(app.memory.history.first?.message == "Stopped before Luna answered")
            #expect(app.helper == nil)
        }
    }

    @Test func aPauseOrANewWishEndsTheRound() async {
        for change in [{ $0.enabled = false }, { $0.preferences = "Work apart" }] as [@Sendable (inout TabfoldCore.Settings) -> Void] {
            final class Box: @unchecked Sendable { weak var app: Organizer? }
            let box = Box(), b = FakeBrowser(space(2)), c = Clock()
            let m = CounterModel(effect: { await MainActor.run { _ = box.app?.configure(change) } })
            let app = organizer(b, m, c, initial: everyone())
            box.app = app
            await m.fail(limit, only: .luna)
            await app.check(.refresh) { present }
            await b.replace(space(6))
            for _ in 0..<4 { c.seconds += 20; await app.check(.automatic) { present } }
            // Sol doesn't get the old wishes. With new ones, the round starts over.
            let asked = await m.asked, told = await m.reviews.map(\.preferences)
            #expect(asked.first == .luna && told[0].isEmpty)
            #expect(zip(asked, told).allSatisfy { $0.0 == .luna || $0.1 == "Work apart" })
            #expect(app.memory.history.contains { $0.message == "Stopped before Luna answered" })
        }
    }

    /// Every request goes on record before it's made, the ones to a stand-in included.
    @Test func withoutARecordNobodyElseIsAsked() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.path); try? FileManager.default.removeItem(at: place) }
        let store = LocalStore(directory: place)
        try store.save(everyone())
        let m = CounterModel(effect: { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.path) })
        let app = organizer(FakeBrowser(space(4)), m, store: store)
        await m.fail(limit, only: .luna)
        await app.check(.manual) { present }
        #expect(await m.asked == [.luna])
        #expect(app.memory.attempts.count == 1)
        #expect(app.trouble?.kind == .storage)
    }

    /// What the first choice came to and what a stand-in came to are two different things.
    @Test func linesOfDifferentModelsStayApart() {
        var memory = Memory()
        for helper in [nil, nil, sol, sol, .apple] as [Model?] { memory.record(Entry("No clear matches", when: beginning, trigger: .hourly, standIn: helper)) }
        #expect(memory.history.map(\.times) == [nil, 2, 2])
        #expect(memory.history.map(\.standIn) == [.apple, sol, nil])
    }

    // MARK: Apple Intelligence

    @Test func appleOnlyDisclosureMatchesTheFirstOnDeviceBatch() async throws {
        let browser = FakeBrowser(space(80)), model = CounterModel()
        let app = organizer(browser, model)
        app.configure { $0.method = .apple }
        await app.check(.refresh) { present }
        await browser.replace(space(83))
        await browser.ready(Readiness(unavailable: ["t82"], separate: ["t83"]))
        await app.check(.refresh) { present }
        let disclosure = try #require(app.request)
        #expect(disclosure.tabs.count == 40)
        #expect(disclosure.tabs.last?.site == "site81.example")
        await app.check(.manual) { present }
        let actual = try #require(await model.reviews.first)
        _ = try await AppleIntelligence.fit(actual) { @Sendable part in
            #expect(part.request == disclosure)
            return Answer(groups: [])
        }
        app.configure { $0.method = .chatGPT; $0.usesAppleIntelligence = true }
        #expect(app.request?.tabs.count == 64)
    }

    /// It has room for fewer tabs. The new ones are why it was asked, and its numbers have to fit the whole list again.
    @Test nonisolated func newTabsComeFirstWhenNotEverythingFits() async throws {
        let all = space(60)
        let review = Review(space: all, tabs: all.tabs, fresh: ["t50", "t60"], trigger: .hourly, shareTitles: true)
        var sizes: [Int] = []
        let answer = try await AppleIntelligence.fit(review) { part in
            sizes.append(part.tabs.count)
            guard part.tabs.count <= 10 else { return nil }
            #expect(part.tabs.map(\.id) == (1...8).map { "t\($0)" } + ["t50", "t60"])
            return Answer(groups: [.init(name: "New", tabs: [9, 10, 1, 11, 0, .min, .max], icon: .code)])
        }
        #expect(sizes == [40, 20, 10])
        #expect(answer.groups == [.init(name: "New", tabs: [50, 60, 1], icon: .code)])
        #expect(review.plan(answer).ids == ["t1", "t50", "t60"])
        await #expect(throws: TabfoldError.model("These tabs are too much for Apple Intelligence.", wait: 3600)) {
            try await AppleIntelligence.fit(review) { _ in nil }
        }
    }

    @Test func onlyTabfoldCanAssignCoverage() throws {
        let data = Data(#"{"groups":[],"covered":["t1","t2"]}"#.utf8)
        var answer = try JSONDecoder().decode(Answer.self, from: data)
        #expect(answer.covered == nil)
        answer.covered = ["t1"]
        #expect(try !String(decoding: JSONEncoder().encode(answer), as: UTF8.self).contains("t1"))
    }

    /// A successful on-device answer can cover fewer tabs than the failed cloud attempts.
    private struct SmallModel: Classifier {
        func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer {
            guard model == .apple else { throw limit }
            return try await AppleIntelligence.fit(review, limit: 5) { part in
                let numbers = part.tabs.indices.filter { ["t8", "t9"].contains(part.tabs[$0].id) }.map { $0 + 1 }
                return Answer(groups: numbers.count == 2 ? [.init(name: "Trip", tabs: numbers)] : [])
            }
        }
    }

    @Test func partialAppleAnswerLeavesTheRestQueued() async {
        let b = FakeBrowser(space(2)), c = Clock()
        let app = Organizer(browser: b, classifier: SmallModel(), store: nil, initial: everyone(), now: { c.now })
        await app.check(.refresh) { present }
        await b.replace(space(9))
        await app.check(.refresh) { present }
        c.seconds = 60
        await app.check(.automatic) { present }
        #expect(app.helper == .apple)
        let pending = app.memory.watches[space(9).key]?.pending ?? [:]
        #expect(Set(pending.keys) == ["t8", "t9"])
        #expect(await b.writes.isEmpty)
        c.seconds = 3700
        await app.check(.automatic) { present }
        #expect(await b.live.groups.first?.members == ["t8", "t9"])
        #expect(app.pending == 0)
    }

    @Test func nextManualRequestCoversPagesThatDidNotFit() async {
        let b = FakeBrowser(space(9)), c = Clock()
        let app = Organizer(browser: b, classifier: SmallModel(), store: nil, initial: everyone(), now: { c.now })
        await app.check(.manual) { present }
        #expect(app.note == "Apple Intelligence found no clear matches among 5 tabs. 4 more tabs didn’t fit into this request. Organize again to include them.")
        c.seconds = 30
        await app.check(.manual) { present }
        #expect(await b.live.groups.first?.members == ["t8", "t9"])
        #expect(app.note?.contains("didn’t fit") != true)
    }

    @Test func itGetsNothingTheOthersWouldNotGet() {
        var page = tab(1, site: "bank.example", title: "Account 4539 1488 0343 6467")
        page.active = true
        let all = Space(window: "w1", profile: "p1", tabs: [page, tab(2, title: "Kyoto in spring")],
                        groups: [group("secret-id", "Japan", [tab(9, site: "japan.example")])])
        func words(titles: Bool) -> String {
            AppleIntelligence.prompt(Review(space: all, tabs: all.tabs, fresh: [], trigger: .manual, shareTitles: titles, preferences: "Trips\napart"))
        }
        let full = words(titles: true)
        #expect(full.contains("2. Kyoto in spring (site2.example)") && full.contains("- Japan (japan.example)") && full.contains("Trips apart"))
        for hidden in ["6467", "secret-id", "t1", "w1"] { #expect(!full.contains(hidden), "\(hidden)") }
        #expect(words(titles: false).contains("2. (site2.example)") && !words(titles: false).contains("Kyoto"))
    }

    @Test func itSaysWhyItCannotHelp() {
        #expect(AppleIntelligence.excuse(.ready) == nil)
        for (state, words) in [(AppleIntelligence.State.off, "turned off"), (.preparing, "getting ready"), (.unsupported, "doesn’t work on this Mac")] {
            #expect(AppleIntelligence.excuse(state)?.localizedDescription.contains(words) == true)
        }
    }
}

import Foundation
import Testing
@testable import TabfoldCore

@MainActor @Suite("Settings changed in another copy of Tabfold")
struct SettingsConflictTests {
    private func fresh() -> LocalStore {
        LocalStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("tabfold-conflict-\(UUID().uuidString)", isDirectory: true))
    }

    private nonisolated static func restrict(_ settings: inout Settings) {
        settings.method = .rules
        settings.excluded = ["site2.example"]
        settings.shareTitles = false
    }

    /// Another copy loads the latest file, changes privacy settings and saves while this one waits.
    private nonisolated static func changeSettings(in store: LocalStore) {
        do {
            let other = LocalStore(directory: store.directory)
            var memory = try other.read()
            restrict(&memory.settings)
            try other.save(memory)
        } catch { Issue.record(error) }
    }

    private func checkStopped(_ app: Organizer, _ store: LocalStore) throws {
        #expect(app.trouble?.kind == .changed)
        #expect(app.settingsLocked && !app.canOrganize && !app.canUndo)
        #expect(app.draft == nil && app.request == nil)
        #expect(!app.owesMoves && app.waitingToMove == 0)
        let settings = try store.read().settings
        #expect(settings.method == .rules && !settings.shareTitles)
        #expect(settings.excluded == ["site2.example"])
    }

    @Test(arguments: [Mode.manual, .automatic, .refresh])
    func organizersGivenTheSameStoreStillHaveIndependentSettings(_ mode: Mode) async throws {
        let store = fresh(), browser = FakeBrowser(space(2)), model = CounterModel(), clock = Clock()
        let stale = organizer(browser, model, clock, store: store)
        await stale.check(.refresh) { present }
        await browser.replace(space(6))
        clock.seconds = 100
        await stale.check(.automatic) { present }
        // New tabs still need a readiness check before Privacy can show a request.
        await stale.check(.refresh) { present }
        try #require(stale.pending == 4)
        try #require(stale.request != nil)
        let other = organizer(browser, model, clock, store: store)
        other.configure(Self.restrict)
        let saved = try Data(contentsOf: store.file)
        // A refresh writes the watch if a tab opened. Both other paths have a request ready.
        if mode == .refresh { await browser.replace(space(7)) }
        clock.seconds = 130
        await stale.check(mode) { present }
        try checkStopped(stale, store)
        await stale.recheck()
        await stale.check(.manual) { present }
        #expect(await model.asked.isEmpty)
        #expect(await browser.writes.isEmpty)
        #expect(try Data(contentsOf: store.file) == saved)
        let reopened = organizer(browser, model, clock, store: store)
        #expect(!reopened.settingsLocked && reopened.memory.settings == other.memory.settings)
    }

    @Test func staleSettingsEditDoesNotOverwriteTheFirstSave() throws {
        let store = fresh(), browser = FakeBrowser(space(2)), model = CounterModel()
        let first = organizer(browser, model, store: store), second = organizer(browser, model, store: store)
        let original = second.memory.settings
        first.configure(Self.restrict)
        second.configure { $0.focus = false }
        try checkStopped(second, store)
        #expect(second.memory.settings == original)
        #expect(try store.read().settings == first.memory.settings)
    }

    @Test func aRepairDuringTheResetPromptWins() throws {
        let store = fresh()
        var memory = Memory()
        Self.restrict(&memory.settings)
        try store.save(memory)
        let repaired = try Data(contentsOf: store.file)
        try Data("damaged".utf8).write(to: store.file)
        let app = organizer(FakeBrowser(space(2)), CounterModel(), store: store)
        try #require(app.unreadable)
        try repaired.write(to: store.file, options: .atomic)
        app.startFresh()
        try checkStopped(app, store)
        #expect(try Data(contentsOf: store.file) == repaired)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path) == ["memory.json"])
    }

    @Test(arguments: [true, false])
    func changingPrivacyDuringARequestStopsBothMovesAndRetries(_ fails: Bool) async throws {
        let store = fresh(), browser = FakeBrowser(space(3))
        let model = CounterModel([Suggestion(name: "Maps", tabs: [2, 3])]) { Self.changeSettings(in: store) }
        if fails { await model.fail(.model("No answer", wait: 60), only: .luna) }
        let app = organizer(browser, model, store: store)
        app.configure {
            $0.second = Model("gpt-6.2-sol")
            $0.usesAppleIntelligence = true
        }
        await app.check(.manual) { present }
        try checkStopped(app, store)
        #expect(await model.asked == [.luna])
        #expect(try store.read().attempts.count == 1)
        #expect(await browser.writes.isEmpty)
    }

    @Test func settingsChangeDuringTheLastPreviewCheckRevokesTheSelection() async throws {
        let store = fresh(), browser = FakeBrowser(space(3))
        let model = CounterModel([Suggestion(name: "Maps", tabs: [2, 3])])
        let app = organizer(browser, model, store: store)
        await app.check(.manual, action: .preview) { present }
        let choice = try #require(app.draft?.selection)
        await browser.whenAsked { Self.changeSettings(in: store) }
        await app.apply(choice) { present }
        try checkStopped(app, store)
        #expect(await model.asked == [.luna])
        #expect(await browser.writes.isEmpty)
    }

    @Test func changingSettingsWhileArdiaMovesTabsPreventsASecondWrite() async throws {
        let store = fresh(), browser = FakeBrowser(space(3))
        let model = CounterModel([Suggestion(name: "Maps", tabs: [2, 3])])
        let app = organizer(browser, model, store: store)
        await browser.during(.moving) { Self.changeSettings(in: store) }
        await browser.loseReplies()
        await app.check(.manual) { present }
        try checkStopped(app, store)
        // The first batch was already on its way. A lost reply must never cause a replay.
        #expect(await browser.live.groups.first?.members == ["t2", "t3"])
        let saved = try Data(contentsOf: store.file)
        await app.check(.automatic) { present }
        await app.undo { present }
        #expect(await browser.writes.count == 1)
        #expect(try Data(contentsOf: store.file) == saved)
    }

    @Test func changingSettingsAfterGroupingBlocksStaleUndo() async throws {
        let store = fresh(), browser = FakeBrowser(space(3))
        let model = CounterModel([Suggestion(name: "Maps", tabs: [2, 3])])
        let app = organizer(browser, model, store: store)
        await app.check(.manual) { present }
        try #require(app.canUndo)
        Self.changeSettings(in: store)
        await app.undo { present }
        try checkStopped(app, store)
        #expect(app.phase == .issue(app.trouble?.message ?? ""))
        #expect(await browser.writes.count == 1)
        let saved = try #require(try store.read().undo)
        #expect(saved.restoring == nil)
    }
}

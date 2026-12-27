import AppKit
import SwiftUI
import Testing
@testable import Tabfold
import TabfoldCore

/// Follows the menu bar icon the way the app does.
@MainActor final class IconLog {
    private(set) var icons: [Glyph] = []
    init(_ app: Runtime) {
        Task { [weak self] in
            for await icon in Observations({ app.menuIcon }) {
                guard let self else { return }
                if icons.last != icon { icons.append(icon) }
            }
        }
    }
    func catchUp() async { for _ in 0..<5 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(20)) }
}

private extension SampleBrowser {
    /// The person goes to another tab.
    func go(to id: String) {
        change { space in
            space.active = id
            for index in space.tabs.indices { space.tabs[index].active = space.tabs[index].id == id }
        }
    }
    /// They go on to another page in the tab they're on.
    func turnPage(site: String? = nil) {
        change { space in
            guard let index = space.tabs.firstIndex(where: \.active) else { return }
            space.tabs[index].title = "Something else entirely"
            space.tabs[index].identity = "another page"
            if let site { space.tabs[index].site = site }
        }
    }
}

@Suite("Running the app", .timeLimit(.minutes(1))) @MainActor
struct RuntimeTests {
    /// Runs until nothing is left to do, including what was asked for meanwhile.
    private func settle(_ app: Runtime) async { while let task = app.task { await task.value } }

    @Test func organizingByHandShowsProgressAndThenASmile() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        let log = IconLog(app)
        await log.catchUp()
        var answers = 0
        app.onAnswer = { answers += 1 }
        await sample.browser.takeTime(.milliseconds(30))
        app.organize()
        await settle(app)
        await log.catchUp()
        #expect(answers == 1)
        #expect(app.menuIcon == .complete)
        #expect(app.recent?.count == 3)
        #expect(app.hint == nil)
        #expect(app.answer == "Grouped 3 tabs")
        // The smile says it, so the menu stays closed.
        #expect(!app.answerNeedsMenu)
        #expect(app.undoTitle == "Undo Grouping of 3 Tabs")
        // The dog starts working when Luna does, not at the next look around.
        #expect(log.icons == [.brand, .working, .complete])
        app.stop()
        #expect(app.menuIcon == .brand)
    }

    @Test func aPressDuringAReadIsNotLost() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        app.refresh()
        #expect(app.task != nil)
        app.organize()
        await settle(app)
        #expect(app.organizer.latest?.count == 3)
        app.refresh()
        app.undo()
        await settle(app)
        #expect(app.organizer.latest == nil)
        #expect(app.organizer.note == "Put 3 tabs back.")
        #expect(app.answer == "Put 3 tabs back.")
        app.forgetNote()
        #expect(app.organizer.note == nil)
        app.stop()
    }

    @Test func pressesDuringAReadAllCount() async throws {
        let sample = await Sample.scene(.news), app = sample.runtime
        await sample.luna.know([("Sourdough", .food, ["Sourdough starter, day five", "Proofing times by temperature"])])
        app.organize()
        await settle(app)
        let entries = app.organizer.memory.history.filter { app.organizer.hasUndo($0) }.map(\.id)
        #expect(entries.count == 2)
        var answers = 0
        app.onAnswer = { answers += 1 }
        app.refresh()
        for entry in entries + entries { app.undo(entry) }
        await settle(app)
        #expect(app.organizer.memory.history.filter { entries.contains($0.id) }.allSatisfy { $0.undone == true })
        // Pressing the same button twice still means it once.
        #expect(answers == 2)
        app.stop()
    }

    @Test func undoMeansTheGroupingOnScreen() async throws {
        let sample = await Sample.scene(.news), app = sample.runtime
        let seen = try #require(app.organizer.latest?.entry)
        await sample.luna.know([("Sourdough", .food, ["Sourdough starter, day five", "Proofing times by temperature"])])
        // Ardia moves the tabs and then goes quiet, so Tabfold can't tell yet.
        await sample.browser.miss(3, afterMoving: true)
        app.organize()
        await settle(app)
        #expect(app.organizer.latest?.entry == seen)
        app.refresh()
        app.undo()
        await settle(app)
        #expect(app.organizer.memory.history.first { $0.id == seen }?.undone == true)
        #expect(app.organizer.latest?.parts.map(\.label) == ["Sourdough"])
        app.stop()
    }

    @Test func aSecondPressIsNotASecondRequest() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        let before = app.requestsToday
        app.organize()
        // The button goes off at once, before Tabfold has even looked at the tabs.
        #expect(app.obstacle == "Tabfold is already working.")
        #expect(!app.canUndo && app.hint == nil)
        app.organize()
        app.undo()
        await settle(app)
        #expect(app.requestsToday == before + 1)
        #expect(app.menuIcon == .complete)
        #expect(app.organizer.note == nil)
        app.stop()
    }

    @Test func aPressDuringAnAutomaticLookTakesItsPlace() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        let before = app.requestsToday
        app.tick()
        #expect(app.task != nil && !app.byHand)
        app.organize()
        await settle(app)
        #expect(app.requestsToday == before + 1)
        #expect(app.organizer.memory.history.first?.trigger == .manual)
        #expect(app.recent?.count == 3)
        app.stop()
    }

    /// An open right-click menu can't change, so an automatic run may have started since its buttons were drawn.
    @Test func aPressInAnOldMenuWaitsItsTurn() async throws {
        let sample = await Sample.scene(.news), app = sample.runtime
        let entry = try #require(app.organizer.latest?.entry)
        sample.clock.minutesAgo = -20
        await sample.browser.open((1...4).map { TabfoldCore.Tab(id: "n\($0)", site: "news.example", title: "Story \($0)") })
        app.refresh()
        await settle(app)
        var answers: [String] = []
        app.onAnswer = { answers.append(app.answer) }
        await sample.luna.know([]) {
            guard !app.byHand else { return }
            #expect(!app.canOrganize && !app.canUndo)
            app.undo(entry)
            app.organize()
            app.organize()
        }
        sample.clock.minutesAgo = -21
        app.tick()
        #expect(!app.byHand)
        await settle(app)
        #expect(app.organizer.memory.history.first { $0.id == entry }?.undone == true)
        #expect(answers == ["Put 4 tabs back.", "Luna found no clear matches among 11 tabs."])
        #expect(app.organizer.memory.history.prefix(2).map(\.trigger) == [.manual, .burst])
        app.stop()
    }

    /// With a smile alone, the person would think that was everything.
    @Test func aGroupingThatLeftSomethingOpenSaysSo() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.browser.open((1...90).map { TabfoldCore.Tab(id: "x\($0)", site: "site\($0).example", title: "Page \($0)") })
        app.pane = .activity
        app.organize()
        await settle(app)
        #expect(app.menuIcon == .complete && app.answerNeedsMenu)
        #expect(app.hint == "32 more tabs didn’t fit into this request. Organize again to include them.")
        #expect(app.answer == "Grouped 3 tabs. " + (app.hint ?? ""))
        #expect(app.news == .init(text: app.answer, tone: .active))
        app.stop()
    }

    private static let guitar = ["Fingerpicking patterns for beginners", "Capo chart for every key", "Best strings for a small guitar"]

    /// Luna has seen these tabs before, so none of them counts as waiting. Without a word, the one that plays would just be left over.
    @Test func aTabThatStayedOutIsMentioned() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.know([])
        app.organize()
        await settle(app)
        #expect(app.organizer.pending == 0)
        await sample.luna.know([("Guitar practice", .music, Self.guitar)])
        await sample.browser.hold(busy: ["c"])
        app.organize()
        await settle(app)
        #expect(app.answer == "Grouped 2 tabs. 1 tab was still loading or playing." && app.answerNeedsMenu)
        #expect(app.hint == "1 tab was still loading or playing." && app.status.headline == "Nothing new to sort")
        app.stop()
    }

    /// A plan waits when the next request hits the limit. The tabs moved while the menu only said that Luna can't help.
    @Test func aLimitDoesNotHideAFinishedPlan() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, browser = sample.browser
        await sample.luna.know([("Guitar practice", .music, Array(Self.guitar.suffix(2)))]) { await browser.hold(busy: ["b", "c"]) }
        app.organize()
        await settle(app)
        #expect(app.organizer.waitingToMove == 2)
        await browser.open([TabfoldCore.Tab(id: "z", site: "news.example", title: "Story")])
        await sample.luna.fail(.model("ChatGPT reached a usage limit.", wait: 3600), signedIn: true)
        app.organize()
        await settle(app)
        #expect(app.status.headline == "Luna can’t help right now" && app.hint == nil)
        #expect(app.status.detail.hasSuffix("2 tabs still move once they’re done loading or playing sound."))
        #expect(app.answer == "\(app.status.headline). \(app.status.detail)")
        await browser.hold()
        app.tick()
        await settle(app)
        #expect(app.recent?.count == 2 && !app.status.detail.contains("still"))
        app.stop()
    }

    /// The last regular window closes just before the click. During a pause, the spoken answer was only about the pause.
    @Test func theSpokenAnswerNamesTheMissingWindow() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        app.toggle()
        await sample.browser.change { $0.shown = false }
        app.organize()
        await settle(app)
        #expect(app.answer == "Automatic grouping is paused. Nothing runs until you resume it. Open a regular Ardia window first.")
        app.stop()
    }

    /// One of the tabs starts to play while Luna thinks. The dog's smile alone would say that all of them are done.
    @Test func whatIsStillToComeIsPartOfTheAnswer() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, browser = sample.browser
        await sample.luna.know([("Guitar practice", .music, Self.guitar)]) { await browser.hold(busy: ["c"]) }
        app.pane = .activity
        app.organize()
        await settle(app)
        #expect(app.status.headline == "1 tab ready to group" && app.status.detail == "It moves once it’s done loading or playing sound.")
        #expect(app.menuIcon == .complete && app.answerNeedsMenu)
        #expect(app.answer == "Grouped 2 tabs. 1 tab ready to group. It moves once it’s done loading or playing sound.")
        #expect(app.news == .init(text: app.answer, tone: .active))
        // The menu has the status above the list, so nothing repeats it at the button.
        #expect(app.hint == nil)
        // Closing the menu means they've read it. It's still to come, so the other panes go on saying so.
        app.forgetNote()
        #expect(app.news == .init(text: app.answer, tone: .active))
        let requests = app.requestsToday
        await browser.hold()
        app.tick()
        await settle(app)
        #expect(app.organizer.latest?.count == 1 && app.requestsToday == requests)
        #expect(app.answer == "Grouped 1 tab" && !app.answerNeedsMenu)
        app.stop()
    }

    @Test func aPlanThatCannotStartYetNeedsWordsToo() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, browser = sample.browser
        await sample.luna.know([("Guitar practice", .music, Self.guitar)]) { await browser.hold(busy: ["a", "b", "c"]) }
        app.pane = .settings
        app.organize()
        await settle(app)
        #expect(app.answer == "3 tabs ready to group. They move once they’re done loading or playing sound." && app.answerNeedsMenu)
        #expect(app.news == .init(text: app.answer, tone: .active) && app.menuIcon == .brand)
        // A pause doesn't take back what they asked for.
        app.toggle()
        #expect(app.status.headline == "3 tabs ready to group" && app.news?.text == app.answer)
        app.stop()
    }

    /// The button used to be grey without a word during a pause and after a problem with Luna.
    @Test func aGreyButtonAlwaysSaysWhy() async throws {
        for scene in [Sample.Scene.calm, .trouble, .paused] {
            let sample = await Sample.scene(scene), app = sample.runtime
            app.forgetNote()
            #expect(app.canOrganize && app.hint == nil, "\(scene)")
            await sample.browser.change { space in
                space.order.removeAll { id in space.tabs.contains { $0.id == id } }
                space.tabs = []
            }
            app.refresh()
            await settle(app)
            // The one that's left is a page without a site.
            #expect(!app.canOrganize && app.hint == "Tabfold leaves the loose tabs here alone.", "\(scene)")
            app.stop()
        }
        // Without Codex or Ardia, the line above the list gives the reason.
        for scene in [Sample.Scene.closed, .setup] {
            let sample = await Sample.scene(scene), app = sample.runtime
            await sample.browser.change { $0.tabs = [] }
            app.refresh()
            await settle(app)
            #expect(!app.canOrganize && app.hint == nil, "\(scene)")
            app.stop()
        }
    }

    /// Someone with a damaged memory file starts fresh while Ardia is closed. That their skipped sites are gone is the first thing to say.
    @Test func lostSettingsAreTheNews() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tabfold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        try Data("{ broken".utf8).write(to: store.file)
        let sample = Sample(store: store), app = sample.runtime
        sample.place.running = false
        app.refresh()
        await settle(app)
        app.act(on: .startFresh)
        await settle(app)
        #expect(app.status == Status(headline: "Settings and skipped sites are gone",
                                     detail: "The memory file couldn’t be read. Set them again before you resume.", tone: .warning, actions: [.settings]))
        #expect(app.menuIcon == .attention && app.hint == nil && !app.organizer.memory.settings.enabled)
        app.pane = .activity
        #expect(app.news == .init(text: "Settings and skipped sites are gone", tone: .warning))
        app.act(on: .settings)
        #expect(app.pane == .settings && app.menuIcon == .attention)
        // Ardia opens with nothing to sort. That's the button's reason, and the line above it has other news.
        await sample.browser.change { $0.tabs = [] }
        sample.place.running = true
        app.refresh()
        await settle(app)
        #expect(app.status.headline == "Settings and skipped sites are gone" && !app.canOrganize)
        #expect(app.hint == "Tabfold leaves the loose tabs here alone.")
        sample.place.running = false
        app.refresh()
        await settle(app)
        // Once the menu or the window closes, they have read it.
        app.forgetNote()
        #expect(app.status.headline == "Ardia is closed" && app.menuIcon == .paused)
        app.stop()
    }

    @Test func aUsageLimitSaysWhenItGoesOn() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.fail(.model("ChatGPT reached a usage limit.", wait: 3600), signedIn: true)
        app.organize()
        await settle(app)
        let time = try #require(app.organizer.trouble?.until).formatted(date: .omitted, time: .shortened)
        #expect(app.status.detail == "ChatGPT reached a usage limit. Automatic checks start again at \(time).")
        app.toggle()
        #expect(app.status.detail == "ChatGPT reached a usage limit.")
        app.stop()
    }

    @Test func theTabInUseIsExplainedOnce() async throws {
        let sample = await Sample.scene(.reading), app = sample.runtime
        let sentence = "The tab you’re on joins “Lisbon trip” when you go to another tab or expand that group."
        #expect(app.recent?.count == 3)
        #expect(app.status.detail == sentence && app.organizer.note == sentence)
        // The menu says it above the list, so it doesn't have to say it again at the button.
        #expect(app.hint == nil)
        await sample.browser.open((1...90).map { TabfoldCore.Tab(id: "x\($0)", site: "site\($0).example", title: "Page \($0)") })
        app.organize()
        await settle(app)
        #expect(app.answer == "28 more tabs didn’t fit into this request. Organize again to include them. " + sentence)
        // With new tabs waiting, the status is about those, and the button has the whole answer.
        #expect(app.status.headline == "27 tabs waiting" && app.hint == app.answer)
        app.stop()
    }

    enum Ending: CaseIterable { case skippedSite, newWishes, anotherPage, anotherSite, anotherTab, closedArdia }
    /// The answer used to stay beside the button after its plan was gone.
    @Test(arguments: Ending.allCases) func aPromiseEndsWithItsPlan(_ ending: Ending) async throws {
        let sample = await Sample.scene(.reading), app = sample.runtime
        #expect(app.organizer.note?.contains("joins") == true)
        switch ending {
        case .skippedSite: #expect(app.skip("stays.example"))
        case .newWishes: app.wishes = "Keep trips apart"; app.saveWishes()
        case .anotherPage: await sample.browser.turnPage()
        case .anotherSite: await sample.browser.turnPage(site: "news.example")
        case .anotherTab: await sample.browser.go(to: "w"); sample.place.frontmost = false
        case .closedArdia: sample.place.running = false
        }
        app.refresh()
        await settle(app)
        for words in [app.status.detail, app.hint, app.organizer.note, app.news?.text] { #expect(words?.contains("joins") != true, "\(words ?? "")") }
        app.stop()
    }

    @Test func aPrivateTabIsNotTheOneThatFollows() async throws {
        let sample = await Sample.scene(.reading), app = sample.runtime
        await sample.browser.change { $0.focused = false }
        app.refresh()
        await settle(app)
        #expect(app.windowTitle == "Last regular window")
        #expect(app.status.detail == "The open tab in the regular window joins “Lisbon trip” when you go to another tab there or expand that group.")
        #expect(app.organizer.note == app.status.detail && app.hint == nil)
        app.stop()
    }

    @Test func aPlanAskedForGoesAheadDespiteAPause() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, place = sample.place
        // The screen locks while Luna is still thinking.
        await sample.luna.know([("Guitar practice", .music, ["Capo chart for every key", "Best strings for a small guitar"])]) { place.awake = false }
        app.organize()
        await settle(app)
        #expect(app.organizer.owesMoves)
        app.toggle()
        #expect(app.status.headline == "2 tabs ready to group")
        #expect(app.menuIcon == .paused)
        let requests = app.requestsToday
        place.awake = true
        app.tick()
        await settle(app)
        #expect(app.organizer.latest?.count == 2)
        #expect(app.requestsToday == requests)
        // With that done, the pause holds.
        #expect(app.status.headline == "Automatic grouping is paused")
        app.stop()
    }

    @Test func wishesAreSavedBeforeTheyAreNeeded() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        func saved() -> String { app.organizer.memory.settings.preferences }
        app.writing = true
        app.wishes = "One group for cooking "
        #expect(saved().isEmpty)
        app.organize()
        #expect(saved() == "One group for cooking")
        // What stands in the field is the person's business until they leave it.
        #expect(app.wishes == "One group for cooking ")
        await settle(app)
        app.wishes += "and one for music"
        app.writing = false
        #expect(saved() == "One group for cooking and one for music")
        app.wishes = "Typed right before quitting"
        app.stop()
        #expect(saved() == "Typed right before quitting")
    }

    @Test func wishesSaveThemselvesAMomentLater() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        app.writing = true
        app.wishes = "Keep work"
        app.wishes = "Keep work apart"
        #expect(app.organizer.memory.settings.preferences.isEmpty)
        for _ in 0..<60 where app.organizer.memory.settings.preferences.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.organizer.memory.settings.preferences == "Keep work apart")
        app.stop()
    }

    @Test func typingWishesDoesNotStopTheRequestOnItsWay() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.know([("Guitar practice", .music, ["Capo chart for every key", "Best strings for a small guitar"])]) {
            app.wishes = "Something for next time"
            app.writing = false
        }
        app.organize()
        await settle(app)
        #expect(app.recent?.count == 2)
        #expect(app.organizer.memory.settings.preferences == "Something for next time")
        app.stop()
    }

    /// The first moments of a request go into reading the sidebar. Luna doesn't have the old wishes yet.
    @Test func typingWishesWhileItReadsDoesNotStopTheRequestEither() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.browser.readSlowly(.milliseconds(120))
        app.writing = true
        app.wishes = "Keep work apart"
        app.organize()
        while !app.organizer.busy { await Task.yield() }
        #expect(app.byHand && !app.organizer.phase.working)
        app.wishes += ", please"
        app.writing = false
        await settle(app)
        #expect(app.recent?.count == 3)
        #expect(app.organizer.memory.settings.preferences == "Keep work apart, please")
        app.stop()
    }

    @Test func aWishThatIsTooLongLosesNothingWithoutAWord() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        app.writing = true
        app.wishes = String(repeating: "a", count: 200)
        #expect(app.wishesRoom == nil)
        app.wishes = String(repeating: "a", count: 299)
        #expect(app.wishesRoom == "1 character left")
        let long = String(repeating: "a", count: 312)
        app.wishes = long
        #expect(app.wishesRoom == "12 characters too long. Luna gets the first 300.")
        app.writing = false
        #expect(app.organizer.memory.settings.preferences.count == 300)
        #expect(app.wishes == long)
        app.stop()
    }

    @Test func everyPaneSaysWhatCameOfARequest() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        #expect(app.news == nil)
        await sample.luna.know([])
        app.organize()
        await settle(app)
        #expect(app.news == .init(text: "Luna found no clear matches among 6 tabs.", tone: .quiet))
        app.forgetNote()
        #expect(app.news == nil)
        await sample.luna.know([("Guitar practice", .music, ["Capo chart for every key", "Best strings for a small guitar"])])
        app.organize()
        await settle(app)
        #expect(app.news == .init(text: "Grouped 2 tabs", tone: .active))
        app.undo()
        await settle(app)
        #expect(app.news == .init(text: "Put 2 tabs back.", tone: .quiet))
        app.stop()
        let trouble = await Sample.scene(.trouble).runtime
        #expect(trouble.news == .init(text: "Luna can’t help right now", tone: .warning))
        trouble.stop()
        // Nobody asked for the plan that waits here.
        let ready = await Sample.scene(.ready).runtime
        #expect(ready.status.headline == "2 tabs ready to group" && ready.news == nil)
        ready.stop()
        let sorting = await Sample.scene(.sorting).runtime
        #expect(sorting.news == .init(text: "Sorting 6 tabs", tone: .busy))
        sorting.stop()
    }

    @Test func theAnswerCanBeClosedWhileLunaThinks() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.know([])
        app.organize()
        await settle(app)
        #expect(app.news?.tone == .quiet)
        // Twenty minutes later, new tabs give Tabfold a reason to look by itself.
        sample.clock.minutesAgo = -20
        await sample.browser.open((1...4).map { TabfoldCore.Tab(id: "n\($0)", site: "news.example", title: "Story \($0)") })
        app.refresh()
        await settle(app)
        var seen: [String?] = []
        await sample.luna.know([]) {
            seen.append(app.news?.text)
            app.forgetNote()
            seen.append(app.news?.text)
        }
        sample.clock.minutesAgo = -21
        app.tick()
        await settle(app)
        #expect(seen == ["Luna found no clear matches among 6 tabs.", nil])
        app.stop()
    }

    @Test func tryingOutTheSmileHidesNoAnswer() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        var said: [String] = [], needsMenu: [Bool] = []
        app.onAnswer = {
            said.append(app.answer)
            needsMenu.append(app.answerNeedsMenu)
            app.onScreen = { true }
            needsMenu.append(app.answerNeedsMenu)
        }
        await sample.luna.know([]) { app.showCompletion(interactive: true) }
        app.organize()
        await settle(app)
        #expect(said == ["Luna found no clear matches among 6 tabs."])
        #expect(app.news?.text == said.first)
        // Someone who can already read it doesn't need the menu.
        #expect(needsMenu == [true, false])
        app.stop()
    }

    @Test func aSilentArdiaIsNotOneWithoutAWindow() async throws {
        let sample = Sample(), app = sample.runtime
        sample.place.frontmost = false
        app.onScreen = { true }
        await sample.browser.miss(4)
        app.refresh()
        for _ in 0..<2 {
            await settle(app)
            #expect(app.status.headline == "Connecting to Ardia")
            #expect(app.connection.words == "Connecting to Ardia" && app.connection.tone == .quiet)
            app.tick()
        }
        // The third time in a row is no coincidence anymore.
        await settle(app)
        #expect(app.status.headline == "Can’t reach Ardia")
        #expect(app.connection.words == "Ardia not answering" && app.connection.tone == .warning)
        app.tick()
        await settle(app)
        app.tick()
        await settle(app)
        #expect(app.connection.words == "Ardia connected")
        #expect(app.organizer.space != nil)
        app.stop()
    }

    @Test func aSiteToSkipCanBeTypedInAnyShape() async throws {
        let app = await Sample.scene(.waiting).runtime
        for typed in ["news.example", " News.Example ", "www.news.example", "https://news.example/today?id=5", "*.news.example"] {
            app.edit { $0.excluded = [] }
            #expect(app.skip(typed), "\(typed)")
            #expect(app.organizer.memory.settings.excluded == ["news.example"], "\(typed)")
        }
        #expect(app.skip("a.example") && app.skip("news.example"))
        #expect(app.organizer.memory.settings.excluded == ["a.example", "news.example"])
        for typed in ["news", "two words", "localhost", "192.168.1.1", "me@news.example", "*", ""] { #expect(!app.skip(typed), "\(typed)") }
        #expect(app.organizer.memory.settings.excluded == ["a.example", "news.example"])
        app.stop()
    }

    @Test func aSiteIsNotTakenWhileNothingCanBeSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tabfold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        try Data("{ broken".utf8).write(to: store.file)
        let sample = Sample(store: store), app = sample.runtime
        app.refresh()
        await settle(app)
        #expect(app.organizer.unreadable)
        #expect(!app.skip("news.example"))
        app.act(on: .startFresh)
        await settle(app)
        #expect(app.skip("news.example"))
        app.stop()
    }

    @Test func thePrivacyPaneListsAllOfARequest() async throws {
        let app = await Sample.scene(.waiting).runtime
        let request = try #require(app.organizer.request)
        #expect(request.tabs.count == 6 && request.existing.count == 2)
        let lines = RequestPreview.lines(request)
        #expect(lines.map(\.name) == request.tabs.map(\.site) + ["Group “Lisbon trip”", "Group “SwiftUI”"])
        #expect(lines.map(\.detail) == request.tabs.map { $0.title ?? "" } + request.existing.map { $0.sites.joined(separator: ", ") })
        #expect(lines.allSatisfy { !$0.detail.isEmpty })
        app.stop()
    }

    @Test func theRightClickMenuLooksFirstButNeverForLong() async throws {
        let sample = await Sample.scene(.calm), app = sample.runtime
        // Everything is in a group. Then two tabs open, and nothing has looked since.
        await sample.browser.change { space in
            space.tabs = []
            space.order.removeAll { $0 == "w" }
        }
        app.refresh()
        await settle(app)
        #expect(!app.canOrganize)
        await sample.browser.open([TabfoldCore.Tab(id: "n1", site: "a.example", title: "One"), TabfoldCore.Tab(id: "n2", site: "a.example", title: "Two")])
        await app.catchUp(within: .seconds(5))
        #expect(app.canOrganize)
        // Luna can take her time, and the menu doesn't wait for her.
        await sample.luna.thinkForever()
        app.organize()
        while app.organizer.phase != .thinking { await Task.yield() }
        let start = ContinuousClock.now
        await app.catchUp(within: .seconds(5))
        #expect(ContinuousClock.now - start < .seconds(1))
        app.stop()
    }

    @Test func eachRunCanBeUndoneOnItsOwn() async throws {
        let sample = await Sample.scene(.news), app = sample.runtime
        await sample.luna.know([("Sourdough", .food, ["Sourdough starter, day five", "Proofing times by temperature"])])
        app.organize()
        await settle(app)
        let entries = app.organizer.memory.history.filter { app.organizer.hasUndo($0) }
        #expect(entries.map(\.moved) == [2, 4])
        app.undo(entries[1].id)
        await settle(app)
        #expect(app.organizer.memory.history.first { $0.id == entries[1].id }?.undone == true)
        #expect(app.organizer.hasUndo(entries[0]))
        #expect(await sample.browser.space.groups.map(\.name) == ["Lisbon trip", "SwiftUI", "Sourdough"])
        app.stop()
    }

    @Test func automaticRunsHappenOnlyWhileThePersonIsInArdia() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        sample.place.frontmost = false
        let before = app.requestsToday
        app.tick()
        await settle(app)
        #expect(app.requestsToday == before)
        #expect(app.away)
        #expect(app.status.detail == "Next check once you’re back in Ardia.")
        sample.place.frontmost = true
        sample.runtime.edit { $0.enabled = false }
        app.tick()
        await settle(app)
        #expect(app.requestsToday == before)
        sample.runtime.edit { $0.enabled = true }
        let log = IconLog(app)
        await log.catchUp()
        app.tick()
        await settle(app)
        await log.catchUp()
        #expect(app.requestsToday == before + 1)
        #expect(app.recent?.count == 3)
        // The menu bar only changes when there's something to show for it.
        #expect(log.icons == [.brand, .complete])
        app.stop()
    }

    @Test func theListIsOnlyReadWhileSomebodySeesIt() async throws {
        let sample = await Sample.scene(.calm), app = sample.runtime
        sample.place.frontmost = false
        for (onScreen, attended) in [(false, true), (true, false), (true, true)] {
            app.onScreen = { onScreen }
            sample.place.attended = attended
            app.tick()
            #expect((app.task != nil) == (onScreen && attended))
            await settle(app)
        }
        app.stop()
    }

    @Test func automaticLooksKeepTheirDistance() async throws {
        let sample = await Sample.scene(.calm), app = sample.runtime
        app.tick()
        #expect(app.task != nil)
        await settle(app)
        app.tick()
        #expect(app.task == nil)
        app.stop()
    }

    @Test func sleepStopsOnlyWhatStartedByItself() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        app.start()
        await settle(app)
        await sample.luna.thinkForever()
        app.tick()
        while app.organizer.phase != .thinking { try await Task.sleep(for: .milliseconds(2)) }
        sample.place.onInterrupt?()
        await settle(app)
        #expect(app.organizer.latest == nil && !app.organizer.phase.working)
        app.stop()

        let other = await Sample.scene(.waiting), place = other.place
        other.runtime.start()
        await settle(other.runtime)
        await other.luna.know([("Guitar practice", .music, ["Capo chart for every key", "Best strings for a small guitar"])]) { place.onInterrupt?() }
        other.runtime.organize()
        await settle(other.runtime)
        #expect(other.runtime.recent?.count == 2)
        other.runtime.stop()
    }

    @Test func closingArdiaClearsTheListAndStopsEverything() async throws {
        let sample = await Sample.scene(.news), app = sample.runtime
        sample.place.running = false
        app.tick()
        #expect(!app.connected)
        #expect(app.connection.words == "Ardia closed")
        #expect(app.recent.flatMap(app.names) == "Guitar practice, Lisbon trip")
        #expect(app.task == nil)
        #expect(!app.canOrganize)
        #expect(!app.canUndo)
        #expect(app.status.actions == [.openArdia])
        sample.place.running = true
        app.tick()
        await settle(app)
        #expect(app.connected)
        #expect(app.connection.words == "Ardia connected")
        #expect(app.organizer.space != nil)
        app.stop()
    }

    @Test func aProblemStaysInTheMenuBarUntilItIsSolved() async throws {
        let sample = await Sample.scene(.trouble), app = sample.runtime
        #expect(app.menuIcon == .attention)
        #expect(app.status.actions == [.copyLogin])
        #expect(app.canOrganize)
        await sample.luna.fail(nil)
        app.organize()
        await settle(app)
        #expect(app.menuIcon == .complete)
        #expect(app.organizer.trouble == nil)
        app.stop()
        #expect(app.menuIcon == .brand)
    }

    /// The exclamation mark used to stay until somebody opened the menu.
    @Test func aSolvedProblemIsNoticedDuringAPauseAndFromOtherApps() async throws {
        for (frontmost, solved) in [(true, true), (false, true), (false, false)] {
            let sample = await Sample.scene(.trouble), app = sample.runtime
            app.toggle()
            sample.place.frontmost = frontmost
            if solved { await sample.luna.fail(nil) }
            // Nobody sees the menu bar while the Mac is locked or nobody is there.
            sample.place.attended = false
            app.tick()
            #expect(app.task == nil && app.menuIcon == .attention)
            sample.place.attended = true
            app.tick()
            #expect(app.task != nil)
            await settle(app)
            #expect(app.menuIcon == (solved ? .paused : .attention))
            // Once a minute is often enough.
            app.tick()
            #expect(app.task == nil)
            app.stop()
        }
    }

    /// Signing in to Codex and repairing the memory file have nothing to do with Ardia, so they count while it's closed.
    @Test func aSolvedProblemIsNoticedWithoutArdia() async throws {
        for byItself in [true, false] {
            let sample = await Sample.scene(.trouble), app = sample.runtime
            sample.place.running = false
            app.refresh()
            await settle(app)
            #expect(app.menuIcon == .attention && app.status.actions == [.copyLogin])
            await sample.luna.fail(nil)
            if byItself { app.tick() } else { app.refresh() }
            await settle(app)
            #expect(app.menuIcon == .brand && app.status.headline == "Ardia is closed")
            app.stop()
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "tabfold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        try store.save(memory)
        let good = try Data(contentsOf: store.file)
        try Data("{ broken".utf8).write(to: store.file)
        let sample = Sample(store: store), app = sample.runtime
        sample.place.running = false
        app.refresh()
        await settle(app)
        #expect(app.organizer.unreadable && app.menuIcon == .attention)
        try good.write(to: store.file)
        app.tick()
        await settle(app)
        #expect(app.menuIcon == .brand && app.organizer.memory.settings.excluded == ["bank.example"])
        app.stop()
    }

    @Test func aPauseOnlyPraisesAButtonThatWorks() async throws {
        let sample = await Sample.scene(.calm), app = sample.runtime
        app.toggle()
        #expect(app.canOrganize && app.status.detail == "Organize Now still works.")
        // The last loose tab closes, so there's nothing left to sort.
        await sample.browser.change { space in
            space.tabs = []
            space.order.removeAll { $0 == "w" }
        }
        app.refresh()
        await settle(app)
        #expect(!app.canOrganize && app.status.detail == "Nothing runs until you resume it.")
        app.stop()
    }

    @Test func aToolInstalledLaterIsPickedUp() async throws {
        let here = URL(filePath: "/")
        var codex: URL?
        let sample = Sample()
        let app = Runtime(organizer: sample.runtime.organizer, demonstration: true, probe: sample.place,
                          tools: { Executables(ardia: here, codex: codex, schema: here) })
        #expect(app.missing == .codex)
        #expect(app.menuIcon == .attention)
        app.refresh()
        await settle(app)
        // The list still works without Codex.
        #expect(app.organizer.space != nil)
        #expect(!app.canOrganize)
        codex = here
        app.refresh()
        await settle(app)
        #expect(app.missing == nil)
        #expect(app.canOrganize)
        app.stop()
    }

    /// Apple Intelligence works on its own. Without it, or while macOS isn't ready, Codex is still needed.
    @Test func appleIntelligenceWorksWithoutCodex() async throws {
        let here = URL(filePath: "/"), sample = Sample()
        var state = AppleIntelligence.State.ready
        let app = Runtime(organizer: sample.runtime.organizer, demonstration: true, probe: sample.place,
                          tools: { Executables(ardia: here, codex: nil, schema: here) }, catalog: { [] }, apple: { state })
        #expect(app.missing == .codex)
        // Ticking the box is enough. Nobody has to wait for the next look around.
        app.edit { $0.usesAppleIntelligence = true }
        #expect(app.missing == nil)
        state = .off
        app.refresh()
        await settle(app)
        #expect(app.missing == .codex && app.appleNote.words.contains("System Settings") && app.appleNote.works)
        state = .unsupported
        #expect(!app.appleNote.works)
        app.stop()
    }

    /// What the person picked stays in the list, even if Codex can't be asked or has dropped it.
    @Test func thePickedModelsAreAlwaysOnTheList() async {
        let sample = Sample(), here = URL(filePath: "/")
        var catalog: [Model] = []
        let app = Runtime(organizer: sample.runtime.organizer, demonstration: true, probe: sample.place,
                          tools: { Executables(ardia: here, codex: here, schema: here) }, catalog: { catalog }, apple: { .ready })
        #expect(app.choices == [.luna])
        catalog = [Model("gpt-7-sol"), .luna]
        await app.findModels()
        #expect(app.choices == catalog)
        app.edit { $0.first = Model("gpt-7-sol"); $0.second = Model("gpt-5-luna") }
        #expect(app.choices == catalog + [Model("gpt-5-luna")])
        // A hiccup doesn't empty the list.
        catalog = []
        await app.findModels()
        #expect(app.choices.count == 3)
        app.stop()
    }

    @Test func aStandInIsNamedWhereItMatters() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, sol = Model("gpt-6.2-sol")
        app.edit { $0.second = sol }
        await sample.luna.know([("Guitar practice", .music, Self.guitar)])
        await sample.luna.fail(.model("ChatGPT reached a usage limit.", wait: 3600), only: .luna, signedIn: true)
        app.organize()
        await settle(app)
        let line = try #require(app.organizer.memory.history.first)
        #expect(EntryRow.caption(line) == "Organize Now, GPT-6.2 Sol" && line.moved > 0)
        #expect(app.setback(of: .luna)?.hasSuffix(": ChatGPT reached a usage limit.") == true && app.setback(of: sol) == nil)
        #expect(app.status.tone != .warning && app.organizer.helper == sol)
        // The privacy page names everyone who gets something.
        #expect(PrivacyView.summary(app.organizer.memory.settings).hasPrefix("GPT-6 Luna and GPT-6.2 Sol get site names"))
        app.edit { $0.second = nil; $0.usesAppleIntelligence = true }
        let words = PrivacyView.summary(app.organizer.memory.settings)
        #expect(words.hasPrefix("GPT-6 Luna gets site names") && words.hasSuffix("Apple Intelligence works on this Mac, so nothing leaves it."))
        app.stop()
    }

    @Test func quittingWaitsForAMoveAndKeepsItsUndo() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.browser.takeTime(.milliseconds(250))
        app.organize()
        while !app.organizer.phase.moving { try await Task.sleep(for: .milliseconds(2)) }
        await app.settleBeforeQuitting()
        #expect(!app.organizer.phase.moving)
        #expect(app.organizer.canUndo)
        app.stop()

        // A browser that hangs can't keep Tabfold open for long.
        let stuck = await Sample.scene(.waiting)
        await stuck.browser.takeTime(.seconds(2))
        stuck.runtime.organize()
        while !stuck.runtime.organizer.phase.moving { try await Task.sleep(for: .milliseconds(2)) }
        let start = ContinuousClock.now
        await stuck.runtime.settleBeforeQuitting(within: .milliseconds(100))
        #expect(ContinuousClock.now - start < .seconds(1))
        stuck.runtime.stop()
    }

    @Test func quittingInTheMiddleLosesNothing() async throws {
        _ = NSApplication.shared
        let sample = await Sample.scene(.waiting), app = sample.runtime
        let delegate = TabfoldDelegate()
        delegate.runtime = app
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        await sample.browser.takeTime(.milliseconds(200))
        app.organize()
        while !app.organizer.phase.moving { try await Task.sleep(for: .milliseconds(2)) }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateLater)
        await settle(app)
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        app.writing = true
        app.wishes = "Typed a moment ago"
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(app.organizer.memory.settings.preferences == "Typed a moment ago")
        #expect(app.menuIcon == .brand)
    }

    /// The request was counted, so the list has to say what became of it.
    @Test func quittingWhileLunaThinksLeavesALine() async throws {
        let app = await Sample.scene(.sorting).runtime
        #expect(app.organizer.memory.history.first?.message != "Stopped before Luna answered")
        app.stop()
        #expect(app.organizer.memory.history.first?.message == "Stopped before Luna answered")
        await settle(app)
        #expect(app.organizer.memory.history.count { $0.message == "Stopped before Luna answered" } == 1)
    }

    @Test func pausingStopsAnAutomaticRequestButNotOneMadeByHand() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.thinkForever()
        app.tick()
        while app.organizer.phase != .thinking { try await Task.sleep(for: .milliseconds(2)) }
        app.toggle()
        await settle(app)
        #expect(app.organizer.phase == .paused)
        #expect(app.organizer.latest == nil)
        app.stop()
    }

    @Test(arguments: Sample.Scene.allCases) func theMenuFitsOnTheScreenInEveryState(_ scene: Sample.Scene) async throws {
        let sample = await Sample.scene(scene), app = sample.runtime
        func measure(_ when: String) {
            // At 510 points the list is as short as it gets, so everything around it shows its full height.
            for room in [510.0, 640, 700, 841, 1400] {
                let menu = NSHostingView(rootView: MenuContent(runtime: app, room: room, open: [SidebarRows.loose])).fittingSize
                #expect(menu.width == 336)
                // The arrow above the menu takes 13 points.
                #expect(menu.height + 13 <= room, "\(scene) \(when): \(menu.height) of \(room)")
                #expect(menu.height <= MenuContent.surroundings + 460)
            }
        }
        measure("as it is")
        if scene == .reading {
            let long = String(repeating: "Lisbon in the spring ", count: 12)
            let page = app.organizer.space?.tabs.first { $0.active }?.title ?? ""
            await sample.browser.change { $0.groups[0].name = long; $0.groups[0].label = long }
            await sample.luna.know([(Privacy.trim(long), .travel, [page])])
            app.organize()
            await settle(app)
            #expect(app.status.detail == "The tab you’re on joins “Lisbon in the spring Lisbon in the spri…” when you go to another tab or expand that group.")
            measure("with a long group name")
            await sample.browser.change { $0.focused = false }
            app.refresh()
            await settle(app)
            #expect(app.status.detail == "The open tab in the regular window joins “Lisbon in the spring Lisbon in the spri…” when you go to another tab there or expand that group.")
            measure("behind a private window")
            await sample.browser.change { $0.focused = true }
        }
        // Twelve new groups in one go, eighty more loose tabs and a long answer.
        let names = (1...12).map { "Topic \($0)" }
        let tabs = names.flatMap { name in (1...4).map { TabfoldCore.Tab(id: "\(name) \($0)", site: "topics.example", title: "\(name), page \($0)") } }
        if scene != .sorting && scene != .setup && scene != .closed && scene != .trouble {
            await sample.browser.open(tabs)
            await sample.luna.know(names.map { name in (name, .work, tabs.map(\.title).filter { $0.hasPrefix(name + ",") }) })
            app.organize()
            await settle(app)
            #expect(app.recent?.parts.count == 12)
        }
        await sample.browser.open((0..<80).map { TabfoldCore.Tab(id: "x\($0)", site: "site\($0).example", title: "Page \($0)") })
        if scene != .sorting {
            app.refresh()
            await settle(app)
        }
        measure("with a long list")
        app.stop()
    }

    /// More tabs than fit into a request, two that play, one in use that joins a group with a long name, and a private window in front.
    @Test func theMenuFitsWithTheLongestAnswer() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime, browser = sample.browser
        let long = String(repeating: "Lisbon in the spring ", count: 12)
        await browser.change { space in
            space.groups[0].name = long
            space.groups[0].label = long
            space.groups[0].collapsed = true
        }
        await browser.go(to: "c")
        await browser.open((1...90).map { TabfoldCore.Tab(id: "x\($0)", site: "site\($0).example", title: "Page \($0)") })
        await sample.luna.know([(Privacy.trim(long), .travel, [Self.guitar[2]]), ("Guitar practice", .music, Array(Self.guitar.prefix(2))),
                                ("Sourdough", .food, ["Sourdough starter, day five", "Proofing times by temperature"])]) { await browser.hold(busy: ["e", "f"]) }
        app.organize()
        await settle(app)
        #expect(app.recent?.count == 2)
        await browser.change { $0.focused = false }
        app.refresh()
        await settle(app)
        #expect(app.status.detail == "They move once they’re done loading or playing sound and you’re back in the regular window.")
        let follows = "The open tab in the regular window joins “Lisbon in the spring Lisbon in the spri…” when you go to another tab there or expand that group."
        #expect(app.hint == "32 more tabs didn’t fit into this request. Organize again to include them. " + follows)
        for room in [510.0, 640, 700, 841] {
            let menu = NSHostingView(rootView: MenuContent(runtime: app, room: room, open: [SidebarRows.loose])).fittingSize
            // With the arrow, and one more line in case Ardia didn't confirm all of it.
            #expect(menu.height + 13 + 16 <= room, "\(menu.height) of \(room)")
        }
        // The two that played have moved, and the rest of the answer is still true.
        await browser.hold()
        await browser.change { $0.focused = true }
        app.tick()
        await settle(app)
        #expect(app.recent?.parts.map(\.label) == ["Sourdough"] && app.status.headline == "31 tabs waiting")
        #expect(app.hint == "32 more tabs didn’t fit into this request. Organize again to include them. "
            + "The tab you’re on joins “Lisbon in the spring Lisbon in the spri…” when you go to another tab or expand that group.")
        app.stop()
    }

    /// VoiceOver can't see the dot or the darker text.
    @Test func aRowSaysWhatItsMarksMean() {
        var tab = TabfoldCore.Tab(id: "a", site: "a.example", title: "A page")
        #expect(SidebarRows.marks(tab, waiting: false) == "")
        #expect(SidebarRows.marks(tab, waiting: true) == "Waiting")
        tab.active = true
        #expect(SidebarRows.marks(tab, waiting: false) == "Current tab")
        #expect(SidebarRows.marks(tab, waiting: true) == "Waiting, Current tab")
    }

    @Test func repeatedLinesSayHowOften() {
        func caption(_ trigger: Trigger?, _ times: Int?) -> String {
            var entry = Entry("ChatGPT reached a usage limit. Tabfold tries again in an hour.", when: .now, trigger: trigger)
            entry.times = times
            return EntryRow.caption(entry)
        }
        #expect(caption(.hourly, 3) == "Hourly check, 3 times")
        #expect(caption(.manual, nil) == "Organize Now")
        #expect(caption(nil, 2) == "2 times")
        #expect(caption(nil, 1) == "")
    }
}

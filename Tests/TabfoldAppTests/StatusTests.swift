import Foundation
import Testing
@testable import Tabfold
@testable import TabfoldCore

/// The menu's first line has to be true in every state, and say what happens next.
@Suite("Status wording", .timeLimit(.minutes(1)))
struct StatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(_ phase: Phase = .ready, _ edit: (inout Status.Facts) -> Void = { _ in }) -> Status {
        var facts = Status.Facts()
        facts.phase = phase
        facts.now = now
        edit(&facts)
        return Status(facts)
    }

    private func clock(_ seconds: Double) -> String { now.addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened) }

    @Test func siteRulesExplainWhatToDoNext() {
        let empty = status { $0.activeRules = 0 }
        #expect(empty.headline == "No active site rules" && empty.detail.contains("Settings"))
        let active = status { $0.activeRules = 1 }
        #expect(active.detail == "Tabfold checks new tabs against your site rules.")
        let paused = status(.paused) { $0.activeRules = 1; $0.enabled = false }
        #expect(paused.actions.contains(.resume))
    }

    @Test func countsReadNaturally() {
        #expect(counted(0, "tab") == "0 tabs")
        #expect(counted(1, "tab") == "1 tab")
        #expect(counted(2, "AI run") == "2 AI runs")
    }

    @Test func workInProgressComesFirst() {
        let trouble = Trouble(kind: .model, message: "Old problem", until: nil)
        #expect(status(.thinking) { $0.asking = 1; $0.trouble = trouble }.headline == "Sorting 1 tab")
        #expect(status(.thinking) { $0.asking = 6; $0.enabled = false }.tone == .busy)
        #expect(status(.applying).tone == .busy)
        #expect(status(.restoring) { $0.missing = .codex }.tone == .busy)
    }

    @Test func waitingTabsSayWhenTheNextCheckIs() {
        let soon = status(.queued) { $0.pending = 1; $0.upcoming = now.addingTimeInterval(20) }
        #expect(soon.headline == "1 tab waiting")
        #expect(soon.detail == "Checking in a moment.")
        let later = status(.queued) { $0.pending = 3; $0.upcoming = now.addingTimeInterval(1500) }
        #expect(later.headline == "3 tabs waiting")
        #expect(later.detail.hasPrefix("Next check around "))
        #expect(later.detail.contains(now.addingTimeInterval(1500).formatted(date: .omitted, time: .shortened)))
        // The same facts from another app: nothing will run there, and the text says so.
        #expect(status(.background) { $0.pending = 3; $0.away = true; $0.upcoming = now }.detail == "Next check once you’re back in Ardia.")
        #expect(status(.background) { $0.pending = 3; $0.away = true; $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once you’re back in Ardia.")
        #expect(status(.queued) { $0.pending = 1 }.detail == "Nothing to group it with yet.")
        #expect(status(.queued) { $0.pending = 2 }.detail == "Nothing to group them with yet.")
    }

    /// The end of a song doesn't bring the next check forward, so its time belongs in there as well.
    @Test func busyTabsHaveATimeAndACondition() {
        #expect(status(.queued) { $0.pending = 1; $0.allBusy = true; $0.upcoming = now }.detail == "Next check once it’s done loading or playing sound.")
        #expect(status(.queued) { $0.pending = 2; $0.allBusy = true; $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once they’re done loading or playing sound.")
        #expect(status(.background) { $0.pending = 2; $0.allBusy = true; $0.away = true; $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once they’re done loading or playing sound and you’re back in Ardia.")
        // The radio in the only other tab is the reason, not the silent one that waits.
        #expect(status(.queued) { $0.pending = 1; $0.allBusy = true; $0.othersBusy = true; $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once another tab is done loading or playing sound.")
        #expect(status(.held) { $0.moving = 1; $0.allBusy = true; $0.elsewhere = true }.detail
            == "It moves once it’s done loading or playing sound and you’re back in the regular window.")
    }

    @Test func aPrivateWindowInFrontIsNamedAsTheReason() {
        #expect(status(.queued) { $0.pending = 2; $0.elsewhere = true; $0.upcoming = now }.detail
            == "Next check once you’re back in the regular window.")
        #expect(status(.queued) { $0.pending = 2; $0.elsewhere = true; $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once you’re back in the regular window.")
        #expect(status(.held) { $0.moving = 2; $0.elsewhere = true }.detail == "They move once you’re back in the regular window.")
        // Someone in another app has to come back to Ardia first.
        #expect(status(.held) { $0.moving = 1; $0.elsewhere = true; $0.away = true }.detail == "It moves once you’re back in Ardia.")
    }

    @Test func theWordsDoNotDependOnTheAppInFrontWhenNothingWaits() {
        let words = status(.ready)
        #expect(words.headline == "Nothing new to sort")
        #expect(status(.background) { $0.away = true } == words)
        #expect(status(.idle) == words)
    }

    @Test func aFinishedPlanSaysWhatItWaitsFor() {
        #expect(status(.held) { $0.moving = 2; $0.away = true }.detail == "They move once you’re back in Ardia.")
        #expect(status(.held) { $0.moving = 2 }.headline == "2 tabs ready to group")
        #expect(status(.held) { $0.moving = 1 }.detail == "It moves in a moment.")
        // Music in a background tab can go on for an hour.
        #expect(status(.held) { $0.moving = 1; $0.allBusy = true }.detail == "It moves once it’s done loading or playing sound.")
        #expect(status(.held) { $0.moving = 2; $0.allBusy = true }.detail == "They move once they’re done loading or playing sound.")
        #expect(status(.blocked(.playing)) { $0.moving = 1 }.headline == "1 tab ready to group")
        #expect(status(.blocked(.playing)) { $0.pending = 1 }.headline == "1 tab waiting")
        for block in [Readiness.Block.loading, .playing, .fullScreen, .hidden] {
            #expect(status(.blocked(block)) { $0.pending = 1 }.detail.hasPrefix("On hold "))
        }
    }

    @Test func theTabInUseSaysWhenItFollows() {
        let ready = status(.reading(group: "Lisbon trip"))
        #expect(ready.headline == "1 tab ready to group")
        #expect(ready.detail == "The tab you’re on joins “Lisbon trip” when you go to another tab or expand that group.")
        // It holds wherever they are and, if they asked for it by hand, during a pause.
        #expect(status(.reading(group: "Lisbon trip")) { $0.away = true } == ready)
        #expect(status(.reading(group: "Lisbon trip")) { $0.enabled = false } == ready)
        let changed = status(.reading(group: nil)) { $0.upcoming = now }
        #expect(changed.headline == "1 tab waiting" && changed.detail == "Next check once you go to another tab.")
        // Going to another tab doesn't bring the next check forward either.
        #expect(status(.reading(group: nil)) { $0.upcoming = now.addingTimeInterval(1500) }.detail
            == "Next check around \(clock(1500)), once you go to another tab.")
        // Someone in a private window is on another tab, and that one joins nothing.
        #expect(status(.reading(group: "Lisbon trip")) { $0.elsewhere = true }.detail
            == "The open tab in the regular window joins “Lisbon trip” when you go to another tab there or expand that group.")
        #expect(status(.reading(group: nil)) { $0.elsewhere = true; $0.upcoming = now }.detail == "Next check once you go to another tab in the regular window.")
        #expect(status(.reading(group: "Lisbon trip")) { $0.connected = false }.headline == "Ardia is closed")
        #expect(status(.reading(group: "Lisbon trip")) { $0.trouble = Trouble(kind: .storage, message: "x", until: nil) }.headline == "Can’t save")
    }

    @Test func pausedAndClosedOfferTheWayBack() {
        #expect(status(.paused) { $0.enabled = false }.actions == [.resume])
        #expect(status(.paused) { $0.enabled = false }.detail == "Organize Now still works.")
        #expect(status(.paused) { $0.enabled = false; $0.canOrganize = false }.detail == "Nothing runs until you resume it.")
        // What the person asked for by hand goes ahead, so the pause isn't the news.
        #expect(status(.held) { $0.enabled = false; $0.moving = 2 }.headline == "2 tabs ready to group")
        #expect(status(.waiting) { $0.connected = false }.actions == [.openArdia])
        // Closed says more than paused when both are true.
        #expect(status(.paused) { $0.enabled = false; $0.connected = false }.headline == "Ardia is closed")
        #expect(status(.waiting).headline == "No regular window open")
        #expect(status(.connecting).tone == .quiet)
    }

    @Test func problemsSayWhatToDo() {
        for missing in [Missing.ardia, .codex, .schema] {
            #expect(status { $0.missing = missing }.tone == .warning)
        }
        #expect(status { $0.missing = .ardia }.actions == [.openArdia])
        #expect(status { $0.missing = .codex }.actions == [.getCodex])
        #expect(status { $0.trouble = Trouble(kind: .unreadable, message: "x", until: nil) }.actions == [.showFile, .startFresh])
        #expect(status { $0.trouble = Trouble(kind: .storage, message: "x", until: nil) }.actions == [.showFile])
        #expect(status { $0.trouble = Trouble(kind: .ardia, message: "x", until: nil) }.actions == [.openArdia])
        #expect(status { $0.trouble = Trouble(kind: .lost, message: "x", until: nil); $0.enabled = false; $0.connected = false }.actions == [.settings])
        // Tabfold can't work without its memory, so that comes before a missing program.
        #expect(status { $0.missing = .codex; $0.trouble = Trouble(kind: .unreadable, message: "x", until: nil) }.actions.first == .showFile)
    }

    @Test func aSignedOutCodexOffersItsCommand() {
        let message = Codex.failure("Error: Not logged in. Run `codex login` or set CODEX_API_KEY.", status: 1).localizedDescription
        #expect(status { $0.trouble = Trouble(kind: .model, message: message, until: nil) }.actions == [.copyLogin])
        let gone = Codex.failure("ERROR: The model does not exist", status: 1).localizedDescription
        #expect(status { $0.trouble = Trouble(kind: .model, message: gone, until: nil) }.actions == [.settings])
        #expect(status { $0.trouble = Trouble(kind: .model, message: "ChatGPT reached a usage limit.", until: nil) }.actions.isEmpty)
    }

    /// The words follow the model the person picked, and say so when someone else does its work.
    @Test func theStatusNamesTheModelAtWork() {
        #expect(status(.thinking) { $0.asking = 2; $0.asked = "Sol" }.detail == "Sol usually needs a few seconds.")
        #expect(status { $0.first = "Astra" }.detail == "Astra looks again when you open more tabs.")
        #expect(status { $0.helper = "Apple Intelligence" }.detail == "Luna can’t help right now, so Apple Intelligence steps in.")
        let limit = Trouble(kind: .model, message: "ChatGPT reached a usage limit.", until: nil)
        #expect(status { $0.trouble = limit; $0.first = "Astra" }.headline == "Astra can’t help right now")
        #expect(status { $0.trouble = limit; $0.several = true }.headline == "No model can help right now")
        #expect(status { $0.missing = .codex; $0.first = "Sol" }.detail.hasPrefix("Tabfold reaches Sol through it."))
    }

    /// "Wait an hour" used to stay there for the whole hour.
    @Test func aLimitSaysWhenItIsOver() {
        let limit = Trouble(kind: .model, message: "ChatGPT reached a usage limit.", until: now.addingTimeInterval(1500))
        #expect(status { $0.trouble = limit }.detail == "ChatGPT reached a usage limit. Automatic checks start again at \(clock(1500)).")
        // During a pause they don't.
        #expect(status { $0.trouble = limit; $0.enabled = false }.detail == "ChatGPT reached a usage limit.")
    }

    /// Luna has finished that plan, so her limit doesn't stop it.
    @Test func aProblemWithLunaDoesNotHideAFinishedPlan() {
        let limit = Trouble(kind: .model, message: "ChatGPT reached a usage limit.", until: now.addingTimeInterval(1500))
        #expect(status { $0.trouble = limit; $0.moving = 2; $0.allBusy = true }.detail
            == "ChatGPT reached a usage limit. Automatic checks start again at \(clock(1500)). 2 tabs still move once they’re done loading or playing sound.")
        #expect(status { $0.trouble = limit; $0.enabled = false; $0.moving = 1; $0.away = true }.detail
            == "ChatGPT reached a usage limit. 1 tab still moves once you’re back in Ardia.")
        // Something else may be in the way, such as sound in the page they're on.
        #expect(status { $0.trouble = limit; $0.enabled = false; $0.moving = 1 }.detail == "ChatGPT reached a usage limit. 1 tab is still ready to group.")
        #expect(status { $0.trouble = limit; $0.enabled = false; $0.moving = 3 }.detail == "ChatGPT reached a usage limit. 3 tabs are still ready to group.")
    }

    @MainActor @Test func everySceneShowsWhatItIsNamedAfter() async {
        let expected: [Sample.Scene: String] = [
            .news: "2 tabs waiting", .calm: "Nothing new to sort", .waiting: "5 tabs waiting", .sorting: "Sorting 6 tabs", .ready: "2 tabs ready to group",
            .reading: "1 tab ready to group", .paused: "Automatic grouping is paused", .trouble: "Luna can’t help right now", .closed: "Ardia is closed",
            .setup: "Codex isn’t installed"]
        for scene in Sample.Scene.allCases {
            let sample = await Sample.scene(scene)
            #expect(sample.runtime.status.headline == expected[scene], "\(scene)")
            sample.runtime.stop()
        }
    }
}

import Foundation
import TabfoldCore

/// What Tabfold says about itself: one line, one explanation and at most two things to do about it.
/// The words don't depend on which app is in front, so the menu and the window always agree.
struct Status: Equatable {
    enum Tone { case quiet, active, busy, warning }
    enum Action: Equatable { case openArdia, resume, copyLogin, getCodex, showFile, startFresh, settings }

    var headline: String
    var detail: String
    var tone: Tone
    var actions: [Action] = []
}

/// A program Tabfold can't do without.
enum Missing: Equatable { case ardia, codex, schema }

func counted(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

extension Status {
    /// Everything the words depend on, so each case can be checked on its own.
    struct Facts {
        var phase: Phase = .ready
        var trouble: Trouble?
        var missing: Missing?
        var connected = true
        var enabled = true
        /// Organize Now has something to sort.
        var canOrganize = true
        /// The person isn't in Ardia at the moment.
        var away = false
        /// They are, but in a window Tabfold leaves alone, such as a private one.
        var elsewhere = false
        var pending = 0
        var moving = 0
        /// Nothing can happen to these tabs until they're done loading or playing sound.
        var allBusy = false
        /// It isn't these tabs that load or play, but the ones they could form a group with.
        var othersBusy = false
        var asking = 0
        /// Who is at it: "Luna".
        var asked = Model.luna.short
        /// The model the person picked, and who had to step in for it last time.
        var first = Model.luna.short
        /// Nil for a model. A rule without a destination can still make a group.
        var activeRules: Int?
        var helper: String?
        /// Someone could have stepped in.
        var several = false
        var upcoming: Date?
        var now = Date()

        /// What has to happen before the tabs can move or get their look.
        func condition(one: Bool) -> String? {
            // Someone in another app has to come back to Ardia first.
            let place = away ? "Ardia" : elsewhere ? "the regular window" : nil
            let busy = othersBusy ? "another tab is" : one ? "it’s" : "they’re"
            let parts = [allBusy ? busy + " done loading or playing sound" : nil, place.map { "you’re back in \($0)" }]
            let some = parts.compactMap { $0 }
            return some.isEmpty ? nil : some.joined(separator: " and ")
        }
    }

    init(_ facts: Facts) {
        switch facts.phase {
        case .thinking:
            self.init(headline: "Sorting \(counted(facts.asking, "tab"))", detail: "\(facts.asked) usually needs a few seconds.", tone: .busy)
            return
        case .applying:
            self.init(headline: "Moving tabs", detail: "Tabfold checks the result in Ardia.", tone: .busy)
            return
        case .restoring:
            self.init(headline: "Putting tabs back", detail: "They return to their old places.", tone: .busy)
            return
        default: break
        }
        if let problem = Self.problem(facts) { self = problem; return }
        if !facts.connected {
            self.init(headline: "Ardia is closed", detail: "Open it and your tabs show up here.", tone: .quiet, actions: [.openArdia])
            return
        }
        // A plan the person asked for goes ahead despite a pause, so that comes first.
        if case .reading(let group) = facts.phase {
            self = group.map { Status(headline: "1 tab ready to group", detail: Organizer.follows($0, elsewhere: facts.elsewhere), tone: .active) }
                ?? Self.waiting(1, facts, condition: "you go to another tab" + (facts.elsewhere ? " in the regular window" : ""))
            return
        }
        if !facts.enabled && facts.moving == 0 {
            self.init(headline: "Automatic grouping is paused",
                      detail: facts.canOrganize ? "Organize Now still works." : "Nothing runs until you resume it.", tone: .quiet, actions: [.resume])
            return
        }
        switch facts.phase {
        case .waiting:
            self.init(headline: "No regular window open", detail: "Tabfold leaves private and small windows alone.", tone: .quiet)
        case .connecting:
            self.init(headline: "Connecting to Ardia", detail: "It hasn’t answered yet. Tabfold keeps trying.", tone: .quiet)
        case .held where facts.moving > 0:
            let one = facts.moving == 1
            let when = facts.condition(one: one).map { "once \($0)" } ?? "in a moment"
            self.init(headline: "\(counted(facts.moving, "tab")) ready to group", detail: "\(one ? "It moves" : "They move") \(when).", tone: .active)
        case .blocked(let block):
            let what = facts.moving > 0 ? "\(counted(facts.moving, "tab")) ready to group" : "\(counted(facts.pending, "tab")) waiting"
            let reason = switch block {
            case .playing: "while this page plays sound"
            case .loading: "until this page has loaded"
            case .fullScreen: "while a page fills the screen"
            case .hidden: "while the window is hidden"
            }
            self.init(headline: what, detail: "On hold \(reason).", tone: .active)
        case _ where facts.pending == 0 && facts.activeRules != nil:
            self = facts.activeRules == 0
                ? Status(headline: "No active site rules", detail: "Add a rule or turn one on in Settings.", tone: .quiet)
                : Status(headline: "Nothing new to sort", detail: "Tabfold checks new tabs against your site rules.", tone: .quiet)
        default:
            self = facts.pending > 0 ? Self.waiting(facts.pending, facts, condition: facts.condition(one: facts.pending == 1))
                : Status(headline: "Nothing new to sort", detail: facts.helper.map { "\(facts.first) can’t help right now, so \($0) steps in." }
                    ?? "\(facts.first) looks again when you open more tabs.", tone: .quiet)
        }
    }

    /// These tabs still need a look, at a certain time and maybe on a condition.
    private static func waiting(_ count: Int, _ facts: Facts, condition: String?) -> Status {
        let detail: String
        if let next = facts.upcoming {
            // Within half a minute, a time of day says less than "in a moment".
            if next.timeIntervalSince(facts.now) < 30 { detail = condition.map { "Next check once \($0)." } ?? "Checking in a moment." }
            else { detail = "Next check around \(clock(next))" + (condition.map { ", once \($0)." } ?? ".") }
        } else { detail = "Nothing to group \(count == 1 ? "it" : "them") with yet." }
        return Status(headline: "\(counted(count, "tab")) waiting", detail: detail, tone: .active)
    }

    private static func clock(_ time: Date) -> String { time.formatted(date: .omitted, time: .shortened) }

    private static func problem(_ facts: Facts) -> Status? {
        if let trouble = facts.trouble, trouble.kind == .changed {
            return Status(headline: "Settings changed on disk", detail: trouble.message, tone: .warning, actions: [.showFile])
        }
        if facts.trouble?.kind == .unreadable, let trouble = facts.trouble {
            return Status(headline: "Can’t read the memory file", detail: trouble.message, tone: .warning, actions: [.showFile, .startFresh])
        }
        if facts.trouble?.kind == .storage, let trouble = facts.trouble {
            return Status(headline: "Can’t save", detail: trouble.message, tone: .warning, actions: [.showFile])
        }
        if facts.trouble?.kind == .lost, let trouble = facts.trouble {
            return Status(headline: "Settings and skipped sites are gone", detail: trouble.message, tone: .warning, actions: [.settings])
        }
        switch facts.missing {
        case .ardia:
            return Status(headline: "Can’t find Ardia’s command line tool",
                          detail: "Turn on Command Line in Ardia under Settings › Plugins.", tone: .warning, actions: [.openArdia])
        case .codex:
            return Status(headline: "Codex isn’t installed",
                          detail: "Tabfold reaches \(facts.first) through it. Install Codex and sign in with ChatGPT.", tone: .warning, actions: [.getCodex])
        case .schema:
            return Status(headline: "This copy is incomplete", detail: "A file with its grouping rules is missing. Install Tabfold again.", tone: .warning)
        case nil: break
        }
        guard let trouble = facts.trouble else { return nil }
        if trouble.kind == .ardia {
            return Status(headline: "Can’t reach Ardia", detail: trouble.message, tone: .warning, actions: [.openArdia])
        }
        // During a pause, only the person starts it again.
        let pause = facts.enabled ? trouble.until.map { "Automatic checks start again at \(clock($0))." } : nil
        // Nobody is needed anymore for a plan that's finished.
        let one = facts.moving == 1, tabs = counted(facts.moving, "tab")
        let plan = facts.moving == 0 ? nil : facts.condition(one: one).map { "\(tabs) still \(one ? "moves" : "move") once \($0)." }
            ?? "\(tabs) \(one ? "is" : "are") still ready to group."
        return Status(headline: facts.several ? "No model can help right now" : "\(facts.first) can’t help right now",
                      detail: [trouble.message, pause, plan].compactMap { $0 }.joined(separator: " "), tone: .warning,
                      actions: trouble.message.contains("codex login") ? [.copyLogin] : trouble.message.contains("in Settings") ? [.settings] : [])
    }
}

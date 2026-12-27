import Foundation
import Observation

public enum Phase: Equatable, Sendable {
    /// No regular Ardia window to look at.
    case waiting
    /// Ardia is open but hasn't answered yet.
    case connecting
    case paused, idle, background, ready, queued
    /// The model's plan is finished and waits for the person or the page.
    case held
    /// The person is on a tab that belongs in a collapsed group, where it would vanish from sight. The name of
    /// the group is missing if they went on to another page in that tab, because then it needs another look.
    case reading(group: String?)
    case blocked(Readiness.Block)
    case thinking, applying, restoring
    case issue(String)

    public var working: Bool { self == .thinking || self == .applying || self == .restoring }
    /// Tabs are on the move, so quitting or stopping now could leave the job half done.
    public var moving: Bool { self == .applying || self == .restoring }
}

public enum Mode: Sendable { case automatic, refresh, manual }

/// A problem that lasts until something changes. It clears itself as soon as the same step works again.
public struct Trouble: Equatable, Sendable {
    public enum Kind: Sendable { case ardia, model, storage, unreadable, lost }
    public let kind: Kind
    public let message: String
    /// When it may well be over. Nil if the person has to do something about it.
    public var until: Date?
}

/// Why a model couldn't help, and when that was.
public struct Setback: Equatable, Sendable {
    public let message: String
    public let when: Date
}

/// What a grouping did, seen in the sidebar as it is now. Titles are looked up here and never stored.
public struct Outcome: Equatable, Sendable {
    public struct Part: Equatable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let icon: SidebarIcon
        public let titles: [String]
        public let count: Int
        public let created: Bool
    }
    public let when: Date
    public let count: Int
    public let entry: UUID?
    public let parts: [Part]
}

public struct Day: Identifiable, Equatable, Sendable {
    public let date: Date
    public let runs: Int
    public let moved: Int
    public var id: Date { date }
}

@MainActor @Observable
public final class Organizer {
    public private(set) var memory: Memory
    public private(set) var phase: Phase = .waiting
    public private(set) var space: Space?
    public private(set) var busy = false
    /// The answer to the last thing the person asked for. What didn't fit and what becomes of the tab in use are part of it
    /// for as long as they're true.
    public var note: String? { Self.joined(said, more, explains ? destination.map { Self.follows($0, elsewhere: elsewhere) } : nil) }
    private var said: String?
    private var explains = false
    /// Loose tabs that didn't fit into the last request by hand.
    private var behind: Set<String> = []
    private var more: String? {
        let count = (space?.tabs ?? []).count { behind.contains($0.id) }
        return count == 0 ? nil : "\(count) more \(count == 1 ? "tab" : "tabs") didn’t fit into this request. Organize again to include \(count == 1 ? "it" : "them")."
    }
    private func say(_ words: String?, explaining: Bool = false) {
        said = words
        explains = explaining
    }
    private func reset() {
        say(nil)
        behind = []
    }
    /// How many tabs a model is looking at right now, and which one that is.
    public private(set) var asking = 0
    public private(set) var turn = Model.luna
    /// Who answered the last request, if someone had to step in for the model the person picked.
    public private(set) var helper: Model?
    /// What went wrong the last time a model was asked, until it works again.
    public private(set) var setbacks: [Model: Setback] = [:]
    private var ardiaTrouble: Trouble?
    private var modelTrouble: Trouble?
    private var storageTrouble: Trouble?
    /// Finished plans that wait for their window, their tabs or the person. No tab is in two of them.
    private var held: [Held] = []
    /// A live event only. Opening the menu or reloading history must never
    /// re-announce a previous grouping to a menu bar manager.
    @ObservationIgnored public var didGroup: (@MainActor (String) -> Void)?

    /// A plan a model has finished. Asking again would spend another request on the same answer.
    private struct Held: Sendable {
        let id = UUID()
        let plan: Plan
        let trigger: Trigger
        let covered: Set<String>
        let made: Date
        /// Who made it, if someone had to step in for the model the person picked.
        let by: Model?
        /// When a model had looked at the window before that.
        var earlier: Date?
        /// How often Ardia was asked for these moves and did nothing.
        var refusals = 0
        /// Only the tab the person is on is left. It follows once they look at something else, however long that takes.
        var reading = false
        /// The activity line about the tabs that went ahead.
        var told: UUID?
        /// The activity line that says it waits. What becomes of it takes the place of that line.
        var line: UUID?
        var key: String { plan.before.key }
        /// A clock that was just corrected can be a little behind the moment the plan was made.
        func lasts(at now: Date) -> Bool { abs(now.timeIntervalSince(made)) <= 1800 }
    }

    /// An undo Ardia was asked for, until the sidebar shows what became of it.
    private struct Undoing: Sendable {
        let record: UndoRecord
        /// The tabs that could go back.
        let eligible: Set<String>
        /// After a restart, Ardia's windows can take a moment to come back.
        func shows(in workspace: Workspace) -> Bool {
            workspace.spaces.contains { !eligible.isDisjoint(with: $0.order) || !record.remaining(in: $0).isEmpty }
        }
    }

    /// Moves Ardia was asked to make, until the sidebar shows what became of them.
    private struct Sent: Sendable {
        let plan: Plan
        /// The part that stays behind because the person is on that tab.
        let later: Plan?
        /// The part that was loading or playing.
        let busy: Plan?
        var job: Held
        /// The person is waiting for an answer.
        let byHand: Bool
        let when: Date
        /// Why these moves shouldn't be tried again, if something has changed since.
        var outdated: String?
    }

    public var trouble: Trouble? { storageTrouble ?? lostTrouble ?? ardiaTrouble ?? modelTrouble }
    /// The old settings are gone, and with them the skipped sites. The person hasn't seen that yet.
    public var lost: Bool { memory.lost == true }
    private var lostTrouble: Trouble? {
        lost ? Trouble(kind: .lost, message: "The memory file couldn’t be read. Set them again before you resume.") : nil
    }
    public var unreadable: Bool { storageTrouble?.kind == .unreadable }
    public var pending: Int { fresh.count }
    /// The tabs in the current window that are waiting for a look.
    public var fresh: Set<String> {
        guard let space, let waiting = memory.watches[space.key]?.pending, !waiting.isEmpty else { return [] }
        return Set(space.tabs.map(\.id)).intersection(waiting.keys).subtracting(placed)
    }
    /// Tabs in the current window that are about to move once the person is back or the page is ready.
    public var waitingToMove: Int { fitting.reduce(0) { $0 + ($1.split().now?.ids.count ?? 0) } }
    /// The finished plans for this window that have something to move, as far as they still fit. People close tabs and go
    /// on to other pages while those wait.
    private var fitting: [Plan] {
        held(in: space).compactMap { job in space.flatMap(job.plan.fitted) }.filter { $0.split().now != nil }
    }
    private func held(in space: Space?) -> [Held] { held.filter { $0.key == space?.key } }
    /// The plan for the tab in use. It waits for the person to look at something else.
    private var reading: Held? { space.flatMap { space in held(in: space).first { follows($0, in: space) } } }
    /// Only the tab the person is on is left of this plan, even if Tabfold has had no chance to try it yet.
    private func follows(_ job: Held, in space: Space) -> Bool {
        job.reading ? job.plan.isInUse(in: space) : job.plan.fitted(to: space).map { $0.split().now == nil } == true
    }
    /// The group that tab joins then, by the name it has in the sidebar. Nil once the plan no longer fits.
    private var destination: String? { space.flatMap { reading?.plan.destination(in: $0) } }
    /// Tabs that only wait because the person was on them. Their group is known already, so they're no reason to ask again.
    private var placed: Set<String> {
        guard let space else { return [] }
        return held(in: space).filter { follows($0, in: space) || ($0.reading && $0.plan.fitted(to: space) != nil) }
            .reduce(into: []) { $0.formUnion($1.plan.ids) }
    }
    /// What becomes of the tab in use. With a private window in front, that isn't the one the person is looking at.
    public nonisolated static func follows(_ group: String, elsewhere: Bool = false) -> String {
        // A group can be named after a whole sentence, and the menu has only so much room.
        let name = group.count > 40 ? group.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : group
        return elsewhere ? "The open tab in the regular window joins “\(name)” when you go to another tab there or expand that group."
            : "The tab you’re on joins “\(name)” when you go to another tab or expand that group."
    }
    /// Nothing can happen until tabs are done loading or playing sound.
    public var allBusy: Bool {
        let fitting = fitting, placed = placed
        guard !fitting.isEmpty, var ready = space else { return look(without: placed.union(busyTabs)) == nil && look(without: placed) != nil }
        ready.tabs.removeAll { busyTabs.contains($0.id) }
        return fitting.allSatisfy { $0.fitted(to: ready)?.split().now == nil }
    }
    /// The tabs that wait are ready themselves. The only one they could form a group with isn't.
    public var othersBusy: Bool { allBusy && waitingToMove == 0 && fresh.isDisjoint(with: busyTabs) }
    /// The window in front is one Tabfold leaves alone, such as a private one.
    public var elsewhere: Bool { space?.focused == false }
    /// A plan the person asked for by hand still has to go ahead. Even a pause doesn't change that.
    public var owesMoves: Bool { held.contains { $0.trigger == .manual } }
    public var canUndo: Bool { memory.undo != nil && !phase.working && !unreadable }
    /// Whether an activity line still has a way back, even if something else has to finish first.
    public func hasUndo(_ entry: Entry) -> Bool { !unreadable && memory.undos.contains { $0.entry == entry.id } }
    public var canOrganize: Bool { obstacle == nil }

    /// Why "Organize now" has nothing to do yet.
    public var obstacle: String? {
        if unreadable { return "Tabfold can’t read its memory file." }
        if phase.working { return "Tabfold is already working." }
        guard let space else { return contact == .silent ? "Ardia hasn’t answered yet." : "Open a regular Ardia window first." }
        if space.tabs.isEmpty {
            return space.loose > 0 ? "Tabfold leaves the loose tabs here alone."
                : space.groups.isEmpty ? "This window has no loose tabs." : "Every tab is in a group."
        }
        if space.tabs.count < 2 && space.destinations.isEmpty { return "A new group needs two loose tabs." }
        return nil
    }

    /// The next automatic look if the person keeps browsing. If something has to happen before that, such as a page that
    /// has to finish loading, this is the time for when it has.
    public var upcoming: Upcoming? {
        let placed = placed
        return look(without: placed.union(busyTabs)) ?? look(without: placed) ?? (destination == nil ? look(without: []) : nil)
    }
    /// When the other tabs get their look.
    private func look(without tabs: Set<String>) -> Upcoming? {
        guard var space, var watch = memory.watches[space.key] else { return nil }
        // A plan that no longer fits is about to go.
        for job in held(in: space) where job.plan.fitted(to: space) == nil { watch.discount(job.made, since: job.earlier) }
        space.tabs.removeAll { tabs.contains($0.id) }
        return watch.upcoming(in: space, settings: memory.settings, now: clock(), lastAttempt: memory.lastAttempt,
                              notBefore: memory.retryAfter)
    }

    /// Exactly what "Organize now" would tell the model about this window.
    public var request: Review.Request? {
        guard let space, let watch = memory.watches[space.key] else { return nil }
        return Review(space: space, tabs: watch.candidates(in: space, manual: true), fresh: [], trigger: .manual,
                      shareTitles: memory.settings.shareTitles).request
    }

    @ObservationIgnored private let browser: any BrowserClient
    @ObservationIgnored private let classifier: any Classifier
    @ObservationIgnored private let store: LocalStore?
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var focus = FocusSession()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastWrite: Date?
    @ObservationIgnored private var lastPresence = Presence(frontmost: false, awake: true, inputAge: .infinity, sinceActivation: 0)
    @ObservationIgnored private var sent: Sent?
    @ObservationIgnored private var undoing: Undoing?
    /// The window on show with the sites the person skips still in it.
    @ObservationIgnored private var whole: Space?
    /// Why the window in front has to wait, from the last look at its state.
    @ObservationIgnored private var hold: (key: String, block: Readiness.Block)?
    /// A request is on its way.
    @ObservationIgnored private var unanswered = false
    /// When Codex was last asked whether it's ready again.
    @ObservationIgnored private var rechecked: Date?
    /// The spaces in the last look at Ardia. Missing until the first one.
    @ObservationIgnored private var seen: Set<String>?
    @ObservationIgnored private var lastFocused: String?
    /// How many times in a row Ardia left each kind of question unanswered.
    @ObservationIgnored private var misses: [Question: Int] = [:]
    /// Whether Ardia is open and answers. Until it does, nobody knows if it has a regular window.
    private enum Contact { case closed, silent, answering }
    @ObservationIgnored private var contact = Contact.closed
    /// Groupings whose window is closed. It may still come back.
    private var closed: Set<UUID> = []
    private var busyTabs: Set<String> = []
    /// Tabs in a container, which has its own sign-ins. They never move and no model hears of them.
    @ObservationIgnored private var apart: Set<String> = []
    /// Loose tabs Ardia has been asked about, so it's known whether they live in one.
    @ObservationIgnored private var checked: Set<String> = []
    @ObservationIgnored private var stumbles = 0

    public init(browser: any BrowserClient = Ardia(), classifier: any Classifier = Assistants(),
                store: LocalStore? = .standard, initial: Memory = Memory(),
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.browser = browser
        self.classifier = classifier
        self.store = store
        self.clock = now
        do { memory = try store?.read() ?? initial }
        catch {
            memory = initial
            storageTrouble = Trouble(kind: .unreadable, message: "Nothing in it has changed. Repair it in Finder, or start with an empty one.")
        }
        memory.prune(at: now())
        // Tabfold 1.1 kept its one undo without saying which line in the activity list it belongs to.
        if var undo = memory.undo, undo.entry == nil {
            undo.entry = memory.history.first { $0.moved > 0 && abs($0.when.timeIntervalSince(undo.when)) <= 5 }?.id
            memory.undo = undo
        }
        if let trouble { phase = .issue(trouble.message) }
        else if !memory.settings.enabled { phase = .paused }
    }

    // MARK: Memory

    @discardableResult
    private func persist() -> Bool {
        guard !unreadable else { return false }
        do {
            try store?.save(memory)
            lastWrite = clock()
            storageTrouble = nil
            return true
        } catch {
            storageTrouble = Trouble(kind: .storage, message: "Check your free space and the Tabfold folder in Application Support.")
            return false
        }
    }

    /// True once memory can be read and written. A repaired file or a freed-up disk is picked up here.
    private func recovered() -> Bool {
        guard let storageTrouble else { return true }
        if storageTrouble.kind == .unreadable {
            do {
                if let saved = try store?.saved() {
                    memory = saved
                    self.storageTrouble = nil
                } else { begin(with: nil) }
            } catch { return false }
        }
        return persist()
    }

    /// Empty memory. If the old settings are lost, nobody knows which sites to skip. Then nothing runs until the person has looked.
    private func begin(with settings: Settings?) {
        storageTrouble = nil
        memory = Memory()
        if let settings { memory.settings = settings } else {
            memory.settings.enabled = false
            memory.lost = true
        }
    }

    /// Starts with empty memory and keeps the unreadable file beside it under another name.
    public func startFresh() {
        guard unreadable else { return }
        // Often only one part of the file is damaged. Skipped sites are a promise, so they come along if they can.
        let settings = store?.salvagedSettings()
        do { try store?.setAside(now: clock()) } catch {
            storageTrouble = Trouble(kind: .unreadable, message: "Tabfold can’t move the old memory file. Move it in Finder, then try again.")
            phase = .issue(storageTrouble!.message)
            return
        }
        begin(with: settings)
        persist()
        settle(lastPresence)
    }

    /// Returns true when a request already on its way no longer fits the settings and should stop.
    @discardableResult
    public func configure(_ edit: (inout Settings) -> Void) -> Bool {
        guard !unreadable else { return false }
        let old = memory.settings
        var new = old
        edit(&new)
        guard new != old else { return false }
        memory.settings = new
        // They were asked to set everything again before this.
        if new.enabled && !old.enabled { memory.lost = nil }
        // Someone else gets to try, so what went wrong before no longer counts.
        if new.models != old.models {
            forgive()
            helper = nil
        }
        let changed = new.changesRequest(from: old), paused = old.enabled && !new.enabled
        let outdated = changed || (paused && automaticRun)
        if outdated { generation += 1 }
        /// A pause ends what was automatic. What the person asked for by hand still happens.
        func obstacle(_ job: Held) -> String? {
            changed ? "Your settings changed before the tabs could move"
                : paused && job.trigger != .manual ? "Paused before the tabs could move" : nil
        }
        for job in held { if let reason = obstacle(job) { discard(job, reason) } }
        // Ardia hasn't shown yet what became of these moves. If they didn't happen, they're not tried again.
        if let job = sent?.job, let reason = obstacle(job) { sent?.outdated = reason }
        if new.excluded != old.excluded { show(whole) }
        if !phase.working { settle(lastPresence) }
        persist()
        return outdated && phase == .thinking
    }
    @ObservationIgnored private var automaticRun = false

    /// The person has read it. A full disk is more pressing news, so lost settings still have to wait then.
    public func clearNote() {
        reset()
        guard trouble?.kind == .lost else { return }
        memory.lost = nil
        persist()
        if !phase.working { settle(lastPresence) }
    }

    // MARK: Status

    /// Called when nothing can run at the moment. A break doesn't undo the work done before it.
    public func park(_ reason: Phase) {
        guard !busy else { return }
        lastPresence = Presence(frontmost: reason == .idle, awake: true, inputAge: .infinity, sinceActivation: 0)
        if reason == .waiting {
            show(nil)
            ardiaTrouble = nil
            misses = [:]
            contact = .closed
        }
        settle(lastPresence)
    }

    private func settle(_ presence: Presence) {
        lastPresence = presence
        if let until = modelTrouble?.until, until <= clock() { modelTrouble = nil }
        sweep()
        // With a private window in front, the person isn't looking at the page that is in the way.
        let blocked: Phase? = hold.flatMap { $0.key == space?.key && !elsewhere ? .blocked($0.block) : nil }
        let group = destination
        if let trouble { phase = .issue(trouble.message) }
        else if !memory.settings.enabled && waitingToMove == 0 && group == nil { phase = .paused }
        else if space == nil { phase = contact == .silent ? .connecting : .waiting }
        else if waitingToMove > 0 { phase = presence.frontmost ? blocked ?? .held : .held }
        else if group != nil || inLine, pending == 0 || !memory.settings.enabled { phase = .reading(group: group) }
        else if !presence.frontmost { phase = .background }
        else if pending > 0, let blocked { phase = blocked }
        else if !presence.engaged { phase = .idle }
        else { phase = pending > 0 ? .queued : .ready }
    }

    /// The tab in use gets another look. It doesn't if the person once took it out of a group.
    private var inLine: Bool {
        guard let job = reading, let pending = memory.watches[job.key]?.pending else { return false }
        return !job.plan.ids.isDisjoint(with: pending.keys)
    }

    private func finish(_ entry: Entry, note: String? = nil, explaining: Bool = false, replacing line: UUID? = nil) {
        if let line { memory.retract(line) }
        memory.record(entry)
        if entry.trigger == .manual { say(note, explaining: explaining || explains) }
        // An answer from before doesn't belong beside a newer result. What becomes of the tab in use is still true.
        else if entry.moved > 0 {
            say(nil, explaining: explains)
            behind = []
        }
        persist()
    }

    /// Nothing comes of a finished plan. The request was spent all the same, so the activity list says why.
    private func discard(_ job: Held, _ reason: String) {
        drop(job)
        memory.watches[job.key]?.discount(job.made, since: job.earlier)
        guard job.told == nil else { return }
        finish(Entry(reason, when: clock(), trigger: job.trigger, standIn: job.by), note: reason + ".", replacing: job.line)
    }

    private func drop(_ job: Held) { held.removeAll { $0.id == job.id } }

    /// Every request shows up in the activity list, even while its tabs can't move or nobody knows yet whether they did.
    private func mentionWaiting() {
        func line(_ job: Held) -> UUID {
            let count = job.plan.ids.count
            let what = job.reading ? "a group for the tab you were on"
                : (job.plan.moves.count == 1 ? "a group for " : "groups for ") + (count == 1 ? "1 tab" : "\(count) tabs")
            let entry = Entry("Found " + what, when: clock(), trigger: job.trigger, groups: job.plan.moves.map(\.name), standIn: job.by)
            memory.record(entry, alone: true)
            return entry.id
        }
        let latest = memory.history.first?.id
        for index in held.indices where held[index].told == nil && held[index].line == nil {
            held[index].line = line(held[index])
            if held[index].trigger == .manual { lineUp(held[index].plan.ids, of: held[index]) }
        }
        if let job = sent?.job, job.told == nil, job.line == nil { sent?.job.line = line(job) }
        if memory.history.first?.id != latest { persist() }
    }

    /// Lets go of plans that have waited too long or whose window is gone.
    private func sweep(open: Set<String>? = nil) {
        for job in held {
            if open?.contains(job.key) == false { discard(job, "The window closed before the tabs could move") }
            else if !job.reading && !job.lasts(at: clock()) { discard(job, "The plan expired before the tabs could move") }
        }
    }

    private func show(_ raw: Space?) {
        whole = raw
        let target = raw.map(movable)
        if space != target { space = target }
    }

    /// The window without the tabs Tabfold leaves alone.
    private func movable(_ raw: Space) -> Space { raw.excluding(memory.settings.excluded, apart: apart) }

    private enum Question { case tabs, state }

    private func read(loudly: Bool = false) async throws -> Workspace {
        let workspace = try await ask(.tabs, loudly: loudly) { [browser] in try await browser.workspace() }
        let gone = Set(memory.undos.filter { record in workspace.spaces.allSatisfy { record.remaining(in: $0).isEmpty } }.compactMap(\.entry))
        if closed != gone { closed = gone }
        return workspace
    }

    private func state(of space: Space, loudly: Bool) async throws -> Readiness {
        let state = try await ask(.state, loudly: loudly) { [browser] in try await browser.readiness(space) }
        hold = state.block.map { (space.key, $0) }
        busyTabs = state.unavailable.subtracting(state.separate)
        let loose = space.ungrouped.map(\.id)
        checked.formUnion(loose)
        apart.subtract(loose)
        apart.formUnion(state.separate)
        show(whole)
        return state
    }

    /// Ardia misses a beat while it starts or updates. Only a lasting silence is worth a warning, and it
    /// lasts until the same question gets an answer.
    private func ask<Reply: Sendable>(_ question: Question, loudly: Bool,
                                      _ work: @Sendable () async throws -> Reply) async throws -> Reply {
        do {
            let reply = try await work()
            answered(question)
            return reply
        } catch let error as TabfoldError {
            guard case .unreachable(let message) = error else { throw error }
            misses[question, default: 0] += 1
            if question == .tabs { contact = .silent }
            if loudly || misses[question, default: 0] >= 3 { ardiaTrouble = Trouble(kind: .ardia, message: message) }
            throw error
        }
    }

    private func answered(_ question: Question) {
        misses[question] = nil
        if question == .tabs { contact = .answering }
        if misses.isEmpty { ardiaTrouble = nil }
    }

    private func observe(_ workspace: Workspace, selecting raw: Space, now: Date, engaged: Bool) {
        show(raw)
        let target = movable(raw)
        let previous = memory.watches[target.key]
        let undos = memory.undos.count
        var added = false
        for space in workspace.spaces where memory.watches[space.key] == nil {
            // What was there at the first look isn't news. A window that turns up later is.
            _ = memory.observe(movable(space), now: now, focusedWork: focus.qualifies(at: now),
                               opened: seen.map { !$0.contains(space.key) } ?? false)
            memory.seeded = true
            added = true
        }
        // This window is about to forget a tab that was dragged into one behind it. There it isn't news.
        if let previous {
            for space in workspace.spaces.map(movable) where space.key != target.key { memory.watches[space.key]?.adopt(from: previous, in: space) }
        }
        seen = Set(workspace.spaces.map(\.key))
        if target.focused { lastFocused = target.key }
        let watch = memory.observe(target, now: now, focusedWork: focus.qualifies(at: now))
        memory.dropSpentUndos(in: workspace.spaces)
        if engaged { focus.record(active: target.active, now: now, engaged: true) }
        if added || previous?.known != watch.known || previous?.inGroups != watch.inGroups ||
            previous?.pending != watch.pending || previous?.protected != watch.protected ||
            undos != memory.undos.count || now.timeIntervalSince(lastWrite ?? .distantPast) >= 3600 {
            memory.prune(at: now)
            persist()
        }
    }

    // MARK: Checking

    /// A refresh can populate the UI, but is never permission to run a model.
    public func check(_ mode: Mode, presence: @MainActor () -> Presence) async {
        guard !busy else { return }
        guard recovered() else { settle(presence()); return }
        if mode == .automatic && (!(memory.settings.enabled || owesMoves) || !presence().engaged) {
            settle(presence())
            return
        }
        busy = true
        automaticRun = mode == .automatic
        if mode == .manual { reset() }
        let known = Set((held + [sent?.job].compactMap { $0 }).map(\.id))
        let version = generation
        let valid: () -> Bool = { [self] in generation == version && !Task.isCancelled }
        if contact == .closed {
            contact = .silent
            if phase == .waiting { phase = .connecting }
        }
        do { try await run(mode, presence: presence, valid: valid) }
        catch {
            if error is CancellationError || !valid() {
                stopped()
                if mode == .manual { say(sent == nil ? "Stopped. Your tabs haven’t moved." : Self.unchecked) }
                persist()
            } else {
                // What an earlier grouping left behind is no answer to this click.
                await failed(error, mode: mode, planned: held.contains { !known.contains($0.id) && $0.told == nil })
            }
        }
        mentionWaiting()
        unanswered = false
        asking = 0
        automaticRun = false
        busy = false
        // The status is decided once, here at the end, so a routine read doesn't make the menu flicker.
        settle(presence())
    }

    /// The request was spent all the same, so the activity list says why nothing came of it.
    private func stopped() {
        guard unanswered else { return }
        unanswered = false
        memory.record(Entry("Stopped before \(turn.short) answered", when: clock(), trigger: automaticRun ? nil : .manual))
    }

    /// Nothing runs after this, so a request that is still on its way gets its line now.
    public func quit() {
        guard unanswered else { return }
        stopped()
        persist()
    }

    private static let changed = "The tabs changed before they could move"
    /// Once Ardia has been asked to move tabs, nobody can say that nothing moved.
    private static let unchecked = "Ardia stopped answering before Tabfold could check the result. It looks again as soon as it can."

    private func failed(_ error: any Error, mode: Mode, planned: Bool) async {
        let trigger: Trigger? = mode == .manual ? .manual : nil
        switch error as? TabfoldError {
        case .unreachable:
            // The warning goes as soon as Ardia answers again. The person should still know what became of their click.
            guard mode == .manual else { return }
            if sent != nil { say(Self.unchecked) }
            // There is an answer, and the plan goes ahead later. The status says so.
            else if planned { say(nil, explaining: true) }
            else { say("Ardia didn’t answer, so nothing moved. Try again in a moment.") }
        case .model(let message, let wait), .codex(let message, let wait):
            // Each failure in a row doubles a short pause, up to an hour. A long one is there for a reason.
            stumbles += 1
            let pause = wait > 600 ? wait : min(3600, wait * pow(2, Double(min(stumbles, 6) - 1)))
            memory.retryAfter = clock().addingTimeInterval(pause)
            // Waiting doesn't help if Codex is missing or signed out. That's over when Codex says so.
            modelTrouble = Trouble(kind: .model, message: message, until: await anyoneReady() ? memory.retryAfter : nil)
            memory.record(Entry(message, when: clock(), trigger: trigger))
            persist()
        case .problem(let message):
            memory.record(Entry(message, when: clock(), trigger: trigger))
            say(message)
            persist()
        case nil:
            say("Something went wrong. Check your sidebar in Ardia.")
        }
    }

    /// Looks whether a problem outside Ardia is over. This works while Ardia is closed, too.
    public func recheck() async {
        guard !busy else { return }
        busy = true
        if recovered() { await recheckModels(.refresh) }
        busy = false
        settle(lastPresence)
    }

    /// Installing Codex and signing in happen outside Tabfold. Codex knows when that's done, and asking it costs nothing.
    private func recheckModels(_ mode: Mode) async {
        guard mode != .manual, let modelTrouble, modelTrouble.until == nil else { return }
        let now = clock()
        if mode == .automatic, let rechecked, (0..<60).contains(now.timeIntervalSince(rechecked)) { return }
        rechecked = now
        guard await anyoneReady() else { return }
        forgive()
    }

    private func anyoneReady() async -> Bool {
        for model in memory.settings.models where await classifier.ready(model) { return true }
        return false
    }

    /// There's a reason to believe that asking works again.
    private func forgive() {
        modelTrouble = nil
        stumbles = 0
        memory.retryAfter = nil
    }

    /// A video can have started since the first request, or another window can have come to the front.
    private func isClear(_ space: Space) async -> Bool {
        guard let raw = try? await read().foreground, raw.key == space.key,
              let state = try? await state(of: movable(raw), loudly: false) else { return false }
        return state.block == nil
    }

    /// Goes through the chosen models until one has an answer. The next one is another request, so it only gets its turn
    /// while the person is still there and nothing is in the way.
    private func ask(_ review: Review, manual: Bool, presence: @MainActor () -> Presence, valid: () -> Bool) async throws -> Answer {
        let models = memory.settings.models
        var problems: [TabfoldError] = []
        for (index, model) in models.enumerated() {
            if model != .apple, problems.contains(where: \.isAboutCodex) { continue }
            if !problems.isEmpty {
                guard presence().awake, manual || presence().engaged else { break }
                if !manual {
                    let clear = await isClear(review.space)
                    guard valid() else { throw CancellationError() }
                    guard clear, presence().engaged else { break }
                }
                memory.attempts.append(clock())
                guard persist() else {
                    memory.attempts.removeLast()
                    break
                }
            }
            turn = model
            do {
                // Nobody has to wait that long for the first if someone else can do it.
                let answer = try await classifier.suggest(review, by: model, patience: index == models.count - 1 ? 90 : 45)
                setbacks[model] = nil
                return answer
            } catch let error as TabfoldError where error.wait != nil {
                guard valid() else { throw CancellationError() }
                setbacks[model] = Setback(message: error.localizedDescription, when: clock())
                problems.append(error)
            }
        }
        throw TabfoldError.together(problems)
    }

    private func run(_ mode: Mode, presence: @MainActor () -> Presence, valid: () -> Bool) async throws {
        let manual = mode == .manual
        let automatic = mode == .automatic
        let workspace = try await read(loudly: manual)
        guard valid() else { throw CancellationError() }
        if let sent { confirm(sent, in: workspace, aloud: !manual) }
        if let undoing, undoing.shows(in: workspace) {
            let outcome = conclude(undoing, in: workspace)
            if !manual { say(outcome) }
            persist()
        }
        // A private or small window can have the focus. The last regular one stays on show, and nothing moves in it.
        guard let raw = workspace.visible(last: lastFocused) else { show(nil); return }
        let now = clock()
        observe(workspace, selecting: raw, now: now, engaged: automatic && raw.focused && presence().engaged)
        let target = movable(raw)
        guard storageTrouble == nil else { return }
        await recheckModels(mode)
        guard valid() else { throw CancellationError() }
        sweep(open: Set(workspace.spaces.map(\.key)))
        guard mode != .refresh else {
            // What was unclear or in the way last time gets asked again, so the status doesn't outlive its reason.
            if misses[.state] != nil || hold?.key == target.key || !busyTabs.isEmpty || !checked.isSuperset(of: target.tabs.map(\.id)) {
                _ = try await state(of: target, loudly: false)
            }
            return
        }

        if automatic {
            for job in held(in: target) where !(job.reading && job.plan.isInUse(in: target)) {
                try await carryOut(job, byHand: false, presence: presence, valid: valid)
                // One step at a time. The next check comes soon enough.
                if !held.contains(where: { $0.id == job.id }) { return }
            }
            // The last tab of an earlier request doesn't keep the others from having their look.
            if held(in: target).contains(where: { !$0.reading }) { return }
        }
        guard manual || memory.settings.enabled, let watch = memory.watches[target.key] else { return }
        let placed = placed
        func reason(in space: Space) -> Trigger? {
            var space = space
            if !manual { space.tabs.removeAll { placed.contains($0.id) } }
            return watch.trigger(in: space, settings: memory.settings, now: now, present: presence().engaged,
                                 lastAttempt: memory.lastAttempt, notBefore: memory.retryAfter, manual: manual)
        }
        guard reason(in: target) != nil else {
            if manual { say("Open two related tabs, or one that fits an existing group.") }
            // A plan that couldn't go ahead a moment ago still has its reason.
            guard held(in: target).allSatisfy({ $0.reading && $0.plan.isInUse(in: target) }) else { return }
            // Nothing to ask about the window, so an earlier silence or reason to wait no longer matters.
            answered(.state)
            hold = nil
            busyTabs = []
            return
        }
        /// Plans the person asked for by hand, as far as they still fit.
        let promised = held(in: target).filter { $0.trigger == .manual && $0.plan.fitted(to: target) != nil }
        let readiness = try await state(of: target, loudly: manual)
        guard valid() else { throw CancellationError() }
        if !readiness.separate.isEmpty { memory.watches[target.key]?.settle(readiness.separate) }
        // Someone who clicks Organize Now wants an answer, even with a video on.
        guard manual || readiness.block == nil else { return }
        var ready = target
        ready.tabs.removeAll { readiness.unavailable.contains($0.id) }
        // They already asked about every tab that's ready, and the plans are only waiting to go ahead.
        let current = promised.filter { $0.lasts(at: now) }, asked = current.reduce(into: Set<String>()) { $0.formUnion($1.covered) }
        if manual, !current.isEmpty, asked.isSuperset(of: watch.candidates(in: ready, manual: true).map(\.id)) {
            var moved = false
            // New wishes or a pause can end the others while the first one moves.
            for job in current where held.contains(where: { $0.id == job.id }) {
                do { try await carryOut(job, byHand: true, presence: presence, valid: valid) }
                // This click has done something already. The rest still waits, and the status says so.
                catch where moved && sent == nil { break }
                moved = moved || !held.contains { $0.id == job.id }
            }
            say(Self.joined(said, leftOut(besides: asked)), explaining: true)
            return
        }
        // An automatic look doesn't question what the person was promised.
        if !manual { for job in promised { ready.tabs.removeAll { job.plan.ids.contains($0.id) } } }
        // The rest has to be reason enough. One stuck tab would otherwise keep causing checks.
        guard let trigger = reason(in: ready) else {
            if manual {
                say(leftOut().map { $0 + " Try again in a moment." }
                    ?? "The other tabs are in a container with its own sign-ins, so Tabfold leaves them alone.")
            }
            return
        }
        let candidates = watch.candidates(in: ready, manual: manual)
        let review = Review(space: target, tabs: candidates, fresh: Set(watch.pending.keys), trigger: trigger,
                            shareTitles: memory.settings.shareTitles, preferences: memory.settings.preferences)
        guard presence().awake, manual || presence().engaged else { return }

        let left = manual ? watch.waitingTurn(in: ready, after: candidates, now: now) : []
        let before = memory
        // The pause between automatic requests is there to save them. Asking by hand doesn't start it.
        if !manual { memory.lastAttempt = clock() }
        memory.attempts.append(clock())
        memory.prune(at: clock())
        // Without a saved record, a restart could ask the same thing over and over.
        guard persist() else { memory = before; return }
        phase = .thinking
        asking = candidates.count
        unanswered = true
        let answer = try await ask(review, manual: manual, presence: presence, valid: valid)
        forgive()
        let by = turn == memory.settings.first ? nil : turn
        helper = by
        guard valid() else { throw CancellationError() }
        unanswered = false
        // It takes the place of a plan that was still waiting, if it's about the same tabs.
        for job in held(in: target) where !job.plan.ids.isDisjoint(with: review.ids) {
            discard(job, job.plan.fitted(to: target) == nil ? Self.changed : "A newer answer came before the tabs could move")
        }
        if manual { say(nil) }
        behind = manual ? left : behind.subtracting(review.ids)
        // A plan that has just been dropped gave its hour back.
        let plan = review.plan(answer), answered = clock(), earlier = memory.watches[target.key]?.lastReview
        // The others stay loose, and that's settled even if the plan has to wait.
        memory.watches[target.key]?.reviewed(review.ids.subtracting(plan.ids), at: answered)
        if plan.moves.isEmpty {
            finish(Entry("No clear matches", when: answered, trigger: trigger, standIn: by),
                   note: Self.joined("\(turn.short) found no clear matches among \(candidates.count) \(candidates.count == 1 ? "tab" : "tabs").", leftOut()))
            return
        }
        let job = Held(plan: plan, trigger: trigger, covered: review.ids, made: answered, by: by, earlier: earlier)
        try await carryOut(job, byHand: manual, presence: presence, valid: valid)
        if manual { say(Self.joined(said, leftOut(besides: review.ids)), explaining: explains) }
    }

    /// Moves what still fits the sidebar. If the person has stepped away or the page is busy, the
    /// finished plan waits for them. Throwing it away would mean asking for it again.
    private func carryOut(_ job: Held, byHand: Bool, presence: @MainActor () -> Presence, valid: () -> Bool) async throws {
        let plan = job.plan
        drop(job)
        held.append(job)
        guard presence().awake, byHand || presence().engaged else { return }
        let workspace = try await read(loudly: byHand)
        guard valid() else { throw CancellationError() }
        guard let raw = workspace.spaces.first(where: { $0.key == job.key }) else {
            discard(job, "The window closed before the tabs could move")
            return
        }
        let readiness = try await state(of: raw, loudly: byHand)
        guard valid() else { throw CancellationError() }
        var live = movable(raw)
        // Someone who takes tabs out of a group wants them loose. A plan Tabfold asked for before that doesn't know.
        if job.trigger != .manual, let loose = memory.watches[job.key]?.protected { live.tabs.removeAll { loose.contains($0.id) } }
        guard live.shown else {
            if byHand { say("Show that window and profile again, and the tabs move.") }
            return
        }
        guard byHand || (live.focused && readiness.block == nil) else { return }
        var ready = live
        ready.tabs.removeAll { readiness.unavailable.contains($0.id) }
        let whole = plan.fitted(to: live)?.split()
        guard let going = plan.fitted(to: ready)?.split().now else {
            // Tabs that are loading or playing move once they're done. The status says so for as long as it's true.
            if whole?.now != nil { return }
            guard let later = whole?.later else { return discard(job, Self.changed) }
            if !job.reading {
                drop(job)
                if let line = job.line { memory.retract(line) }
                keep(later, of: job, reading: true)
                if job.trigger == .manual { say(nil, explaining: true) }
            }
            return
        }
        guard presence().awake, byHand || presence().engaged else { return }

        phase = .applying
        drop(job)
        // This goes on record first. The person may change their mind while the tabs are on the move.
        sent = Sent(plan: going, later: whole?.later, busy: whole?.now?.without(going.ids), job: job, byHand: byHand, when: clock())
        // A lost reply can hide a success, and Ardia may refuse a detail such as an icon. So the reply
        // doesn't count. Only the sidebar shows what happened.
        _ = try? await browser.apply(going.operations(colored: memory.settings.colorsGroups))
        let result = try await verify()
        if let sent { confirm(sent, in: result, aloud: true) }
    }

    /// Holds on to what couldn't move with the others: the tab the person is on, or tabs that were busy.
    private func keep(_ part: Plan, of job: Held, reading: Bool, told: UUID? = nil) {
        // It says nothing about the other tabs of that plan.
        let covered = job.covered.subtracting(job.plan.ids).union(part.ids)
        held.append(Held(plan: part, trigger: job.trigger, covered: covered, made: job.made, by: job.by, reading: reading, told: told))
        lineUp(part.ids, of: job)
    }

    /// These tabs get another look if Tabfold quits before they move, or if the person goes on to another page in them.
    private func lineUp(_ ids: Set<String>, of job: Held) {
        memory.watches[job.key]?.pending.merge(ids.map { ($0, job.made) }) { waiting, _ in waiting }
    }

    /// Tabs that had to stay out of a request.
    private func leftOut(besides asked: Set<String> = []) -> String? {
        let count = (space?.tabs ?? []).count { busyTabs.contains($0.id) && !asked.contains($0.id) }
        return count == 0 ? nil : "\(count) \(count == 1 ? "tab was" : "tabs were") still loading or playing."
    }

    /// Compares the sidebar with what was asked for, then reports it and offers undo. Someone who has
    /// asked for something else by now wants to hear about that instead.
    private func confirm(_ sent: Sent, in workspace: Workspace, aloud: Bool) {
        self.sent = nil
        let plan = sent.plan
        let trigger = sent.job.trigger
        guard let raw = workspace.spaces.first(where: { $0.key == plan.before.key }) else {
            let message = "The window closed before Tabfold could check the groups."
            finish(Entry(message, when: sent.when, trigger: trigger), note: message, replacing: sent.job.line)
            return
        }
        let after = movable(raw)
        guard var record = plan.receipt(after: after, now: sent.when) else {
            if let reason = sent.outdated { discard(sent.job, reason); return }
            // Maybe Ardia was only busy. The same plan can go again without another request.
            if !sent.byHand && sent.job.refusals < 2 {
                var again = sent.job
                again.refusals += 1
                held.append(again)
                return
            }
            // Asking about the same tabs again won't change Ardia's mind either.
            memory.watches[after.key]?.reviewed(plan.ids, at: sent.job.made)
            let message = "Ardia didn’t confirm any moves. Check your sidebar."
            finish(Entry(message, when: sent.when, trigger: trigger), note: message, replacing: sent.job.line)
            return
        }
        let count = record.targets.count
        let complete = count == plan.ids.count
        let grouped = "Grouped \(count) \(count == 1 ? "tab" : "tabs")"
        let message = !complete ? "Grouped \(count) of \(plan.ids.count) tabs. Ardia didn’t confirm the rest."
            : !plan.iconsConfirmed(after: after, receipt: record) ? grouped + ". Ardia didn’t confirm every group icon."
            : grouped
        let entry = Entry(message, when: sent.when, trigger: trigger, moved: count, groups: record.names,
                          changes: plan.changes(in: record), standIn: sent.job.by)
        record.entry = entry.id
        let ours = memory.undos.reduce(into: Set<String>()) { $0.formUnion($1.ours) }.intersection(record.order)
        record.made = ours.isEmpty ? nil : ours
        memory.undos.insert(record, at: 0)
        let later = sent.outdated == nil ? sent.later?.fitted(to: after) : nil
        if let later { keep(later, of: sent.job, reading: true, told: entry.id) }
        // Busy tabs stay in line for the next look. What the person asked for by hand needs none.
        if sent.outdated == nil, trigger == .manual, let busy = sent.busy?.fitted(to: after) { keep(busy, of: sent.job, reading: false, told: entry.id) }
        observe(workspace, selecting: raw, now: clock(), engaged: false)
        // A clean result speaks for itself: the menu shows it as the latest grouping, with its undo.
        finish(entry, note: message == grouped ? nil : message, explaining: later != nil, replacing: sent.job.line)
        if complete && aloud { didGroup?(message) }
    }

    /// Everything there is to say, or nil if that's nothing.
    private static func joined(_ parts: String?...) -> String? {
        let said = parts.compactMap { $0 }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// The moves may have gone through even when a reply gets lost, so look more than once.
    private func verify() async throws -> Workspace {
        for _ in 1...2 {
            if let workspace = try? await browser.workspace() { return workspace }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return try await read(loudly: true)
    }

    // MARK: Undo and navigation

    /// Undoes the grouping behind an activity line, or the latest one.
    public func undo(_ entry: UUID? = nil, presence: @MainActor () -> Presence) async {
        guard canUndo, !busy else { return }
        busy = true
        phase = .restoring
        reset()
        if let snapshot = try? await read(loudly: true) {
            // Moves that couldn't be checked yet are newer than anything on record.
            if let sent { confirm(sent, in: snapshot, aloud: false) }
            var earlier: (entry: UUID?, outcome: String)?
            if let undoing, undoing.shows(in: snapshot) { earlier = (undoing.record.entry, conclude(undoing, in: snapshot)) }
            do {
                // Someone who didn't get an answer presses the button again, and the first time may have worked.
                if let earlier, earlier.entry == entry, !memory.undos.contains(where: { $0.entry == entry }) { say(earlier.outcome) }
                else { say(try await undo(entry, in: snapshot)) }
            }
            catch { say("Ardia didn’t confirm the undo. Check your sidebar before trying again.") }
            persist()
        } else { say("Ardia didn’t answer, so nothing moved. Try again in a moment.") }
        busy = false
        settle(presence())
    }

    /// Returns what came of it.
    private func undo(_ entry: UUID?, in snapshot: Workspace) async throws -> String {
        guard let record = memory.undos.first(where: { entry == nil || $0.entry == entry }) else {
            return "Those tabs have already moved or closed."
        }
        // A window that was closed and reopened has a new id, and groups can be dragged from one to another.
        let homes = snapshot.spaces.filter { !record.remaining(in: $0).isEmpty }
        guard !homes.isEmpty else {
            guard snapshot.spaces.contains(where: { $0.key == record.key }) else {
                return "The window with those tabs is closed. Reopen it, then undo again."
            }
            memory.undos.removeAll { $0.isSame(as: record) }
            return "Those tabs have already moved or closed."
        }
        let ready = homes.filter { $0.shown && !record.restorable(in: $0).isEmpty }
        guard !ready.isEmpty else {
            return homes.contains(where: \.shown) ? "Those tabs are in a pinned, shared or split group now, so Tabfold leaves them alone."
                : "Show the Ardia window and profile these tabs were in, then undo again."
        }
        let undoing = Undoing(record: record, eligible: Set(ready.flatMap { record.restorable(in: $0) }))
        self.undoing = undoing
        // What was to follow this grouping stays where it is as well.
        for job in held where job.told != nil && job.told == record.entry {
            drop(job)
            memory.watches[job.key]?.protected.formUnion(job.plan.ids)
            memory.watches[job.key]?.settle(job.plan.ids)
        }
        _ = try? await browser.apply(ready.flatMap { record.operations(in: $0) })
        return conclude(undoing, in: try await verify())
    }

    /// Compares the sidebar with what the undo was about. Returns what came of it.
    private func conclude(_ undoing: Undoing, in updated: Workspace) -> String {
        self.undoing = nil
        let record = undoing.record, eligible = undoing.eligible
        var restored: Set<String> = []
        for space in updated.spaces {
            let loose = eligible.intersection(space.order)
            guard !loose.isEmpty else { continue }
            _ = memory.observe(movable(space), now: clock())
            memory.watches[space.key]?.protected.formUnion(loose)
            memory.watches[space.key]?.settle(loose)
            restored.formUnion(loose)
        }
        show(updated.visible(last: lastFocused))
        // What is still in its group: Ardia left it there, its window isn't on show, or someone pinned the group.
        let remaining = Set(updated.spaces.flatMap { record.remaining(in: $0) })
        if let index = memory.undos.firstIndex(where: { $0.isSame(as: record) }) {
            let groups = updated.spaces.flatMap(\.groups)
            for newer in 0..<index { memory.undos[newer].learn(from: record, restored: restored, groups: groups) }
            if remaining.isEmpty { memory.undos.remove(at: index) }
            else { memory.undos[index].targets = record.targets.filter { remaining.contains($0.key) } }
        }
        guard !restored.isEmpty else {
            return remaining.isEmpty ? "The window closed before Tabfold could check the undo."
                : "Ardia left the tabs where they were. Check your sidebar before trying again."
        }
        let done = "\(restored.count) \(restored.count == 1 ? "tab" : "tabs")"
        guard remaining.isEmpty else {
            let rest = "\(remaining.count) more \(remaining.count == 1 ? "is" : "are") in a"
            let why = !remaining.isDisjoint(with: eligible) ? "\(remaining.count) didn’t move, so you can undo again."
                : updated.spaces.contains { !record.restorable(in: $0).isEmpty } ? rest + " window or profile that isn’t showing."
                : rest + " pinned, shared or split group now and will stay there."
            return "Put \(done) back. \(why)"
        }
        if let index = memory.history.firstIndex(where: { $0.id == record.entry }) { memory.history[index].undone = true }
        else { memory.record(Entry("Put \(done) back", when: clock())) }
        return "Put \(done) back."
    }

    /// Brings a tab to the front in Ardia.
    public func show(_ tab: String) async -> Bool { (try? await browser.focus(tab)) == true }

    /// The latest grouping that can still be undone.
    public var latest: Outcome? {
        guard let record = memory.undos.first(where: { $0.entry.map(closed.contains) != true }) else { return nil }
        let entry = memory.history.first { $0.id == record.entry }
        let groups = (space?.groups ?? []).filter { group in group.members.contains { record.targets[$0] == group.id } }
        let parts = groups.map { group in
            let moved = record.order.filter { record.targets[$0] == group.id && group.members.contains($0) }
            return Outcome.Part(id: group.id, label: group.label, icon: group.icon,
                                titles: moved.compactMap { id in group.tabs.first { $0.id == id }?.label },
                                count: moved.count, created: entry?.changes?.contains { $0.created && $0.name == group.name } == true)
        }
        return Outcome(when: record.when, count: record.targets.count, entry: record.entry, parts: parts)
    }

    // MARK: Numbers

    /// The last seven days, oldest first.
    public func week(_ calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: clock())
        return (0..<7).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return Day(date: date, runs: memory.attempts.count { calendar.isDate($0, inSameDayAs: date) },
                       moved: memory.history.filter { $0.undone != true && calendar.isDate($0.when, inSameDayAs: date) }
                           .reduce(0) { $0 + $1.moved })
        }
    }
}

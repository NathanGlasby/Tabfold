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
    public enum Kind: Sendable { case ardia, model, storage, unreadable, changed, lost }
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
    public private(set) var draft: GroupingDraft?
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
    @ObservationIgnored private var retryModel: [Model: Date] = [:]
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
        var usesRules = false
        var updateIcons = true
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
            !eligible.isSubset(of: record.inClosedWindows(workspace.spaces))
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
    public var settingsLocked: Bool { unreadable || storageTrouble?.kind == .changed }
    public var pending: Int { fresh.count }
    /// The tabs in the current window that are waiting for a look.
    public var fresh: Set<String> {
        guard let space, let waiting = memory.watches[space.key]?.pending, !waiting.isEmpty else { return [] }
        return Set(settings.automaticTabs(in: space).map(\.id)).intersection(waiting.keys).subtracting(placed)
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
    public var hasPendingChanges: Bool {
        busy || !held.isEmpty || sent != nil || draft != nil || memory.undos.contains { $0.restoring != nil }
    }
    public var hasCustomProfiles: Bool { memory.settings.profiles?.isEmpty == false }
    public var owesMoves: Bool { held.contains { $0.trigger == .manual } }
    public var canUndo: Bool { draft == nil && !phase.working && !settingsLocked && memory.undos.contains { $0.valid(at: clock()) } }
    /// Whether an activity line still has a way back, even if something else has to finish first.
    public func hasUndo(_ entry: Entry) -> Bool { !settingsLocked && memory.undos.contains { $0.entry == entry.id && $0.valid(at: clock()) } }
    public var canOrganize: Bool { obstacle == nil }

    /// Why "Organize now" has nothing to do yet.
    public var obstacle: String? {
        if draft != nil { return "Finish choosing tabs first." }
        if unreadable { return "Tabfold can’t read its memory file." }
        if storageTrouble?.kind == .changed { return storageTrouble?.message }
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
        return watch.upcoming(in: space, settings: settings, now: clock(), lastAttempt: memory.lastAttempt,
                              notBefore: memory.retryAfter)
    }

    /// Exactly what "Organize now" would tell the model about this window.
    public var request: Review.Request? {
        guard !settingsLocked, settings.method != .rules, let space, let watch = memory.watches[space.key],
              let latest = lastReadiness, latest.key == space.key, latest.state.block != .hidden,
              checked.isSuperset(of: space.tabs.map(\.id)), checked.isSuperset(of: space.memberIDs) else { return nil }
        var ready = confirmedDestinations(in: space, state: latest.state)
        ready.tabs.removeAll { latest.state.unavailable.contains($0.id) }
        var review = Review(space: ready, tabs: watch.candidates(in: ready, manual: true), fresh: Set(watch.pending.keys),
                            trigger: .manual, shareTitles: settings.shareTitles, preferences: settings.preferences)
        review.previousLooks = watch.looked ?? [:]
        return (settings.method == .apple ? AppleIntelligence.firstBatch(review) : review).request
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
    /// Keep the last confirmed tab list for Privacy even when an idle check clears its busy indicator.
    private var lastReadiness: (key: String, state: Readiness)?
    /// Tabs in a container, which has its own sign-ins. They never move and no model hears of them.
    @ObservationIgnored private var apart: Set<String> = []
    /// The last space checked, including grouped tabs that can contribute site hints.
    private var checked: Set<String> = []
    @ObservationIgnored private var lastState: (key: String, when: Date)?
    @ObservationIgnored private var stumbles = 0

    public init(browser: any BrowserClient = Ardia(), classifier: any Classifier = Assistants(),
                store: LocalStore? = .standard, initial: Memory = Memory(),
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.browser = browser
        self.classifier = classifier
        // Each organizer owns the snapshot that its in-memory settings came
        // from, even if the caller reuses a LocalStore for the same directory.
        let session = store.map { LocalStore(directory: $0.directory) }
        self.store = session
        self.clock = now
        do { memory = try session?.read() ?? initial }
        catch {
            memory = initial
            storageTrouble = Trouble(kind: .unreadable, message: "Nothing in it has changed. Repair it in Finder, or start with an empty one.")
        }
        memory.prune(at: now())
        // A restart with an unchanged sidebar doesn't need a write. Keep
        // the last observation as the baseline for the hourly checkpoint.
        if session != nil { lastWrite = memory.watches.values.map(\.lastSeen).max().map { min($0, now()) } }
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
        guard !settingsLocked else { return false }
        do {
            try store?.save(memory)
            lastWrite = clock()
            storageTrouble = nil
            return true
        } catch { return storageFailure(error) }
    }

    /// A new copy of memory.json might exclude sites or switch off cloud
    /// requests. Do not restore a stale set of choices on the next timer tick.
    @discardableResult
    private func storageFailure(_ error: any Error) -> Bool {
        if case LocalStore.Conflict.changed = error {
            storageTrouble = Trouble(kind: .changed, message: "Quit and reopen Tabfold to load the latest settings.")
            generation += 1
            held = []
            draft = nil
            sent?.outdated = "Your settings changed on disk"
        } else {
            storageTrouble = Trouble(kind: .storage, message: "Check your free space and the Tabfold folder in Application Support.")
        }
        return false
    }

    private func settingsAreCurrent() -> Bool {
        guard !settingsLocked else { return false }
        do {
            try store?.checkForChanges()
            return true
        } catch { return storageFailure(error) }
    }

    /// True once memory can be read and written. A repaired file or a freed-up disk is picked up here.
    private func recovered() -> Bool {
        guard let storageTrouble else { return true }
        guard storageTrouble.kind != .changed else { return false }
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
        do { try store?.setAside(now: clock()) }
        catch let conflict as LocalStore.Conflict {
            storageFailure(conflict)
            settle(lastPresence)
            return
        } catch {
            storageTrouble = Trouble(kind: .unreadable, message: "Tabfold couldn’t back up the old file. Check the folder in Finder, then try again.")
            phase = .issue(storageTrouble!.message)
            return
        }
        begin(with: settings)
        persist()
        settle(lastPresence)
    }

    public var correctionCount: Int {
        guard let profile = space?.profile else { return 0 }
        let key = Privacy.digest(profile), now = clock()
        return memory.corrections?.count { $0.profile == key && $0.valid(at: now) } ?? 0
    }

    public func forgetCorrections() {
        guard let profile = space?.profile, settingsAreCurrent() else { return }
        let key = Privacy.digest(profile)
        let previous = memory
        memory.corrections?.removeAll { $0.profile == key }
        for index in memory.undos.indices where memory.undos[index].examples?.values.first?.profile == key {
            memory.undos[index].examples = nil
        }
        if !persist() { memory = previous }
    }

    public var settings: Settings { memory.settings.effective(for: space?.profile) }
    public var hasProfileSettings: Bool {
        guard let profile = space?.profile else { return false }
        return memory.settings.profiles?[Privacy.digest(profile)] != nil
    }

    public func useProfileSettings(_ enabled: Bool) {
        guard !settingsLocked, !busy, draft == nil, let profile = space?.profile,
              enabled != hasProfileSettings, settingsAreCurrent() else { return }
        let before = memory.settings
        let key = Privacy.digest(profile)
        var profiles = before.profiles ?? [:]
        profiles[key] = enabled ? settings : nil
        memory.settings.profiles = profiles.isEmpty ? nil : profiles
        guard persist() else { memory.settings = before; return }
        for job in held where job.plan.before.profile == profile {
            discard(job, "Profile settings changed before the tabs could move")
        }
        if sent?.plan.before.profile == profile { sent?.outdated = "Profile settings changed" }
        forgive()
        helper = nil
        settle(lastPresence)
        persist()
    }

    /// Returns true when a request already on its way no longer fits the settings and should stop.
    @discardableResult
    public func configure(_ edit: (inout Settings) -> Void) -> Bool {
        guard !settingsLocked else { return false }
        let before = memory.settings
        let old = settings
        var new = old
        edit(&new)
        guard new != old else { return false }
        memory.settings.save(new, for: space?.profile)
        // They were asked to set everything again before this.
        if new.enabled && !old.enabled { memory.lost = nil }
        // Someone else gets to try, so what went wrong before no longer counts.
        let modelsChanged = new.models != old.models
        if modelsChanged {
            retryModel.removeAll()
            forgive()
            helper = nil
        }
        let changed = new.changesRequest(from: old), paused = old.enabled && !new.enabled
        if changed || modelsChanged { draft = nil }
        let outdated = changed || (paused && automaticRun) || (modelsChanged && phase == .thinking)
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
        if !persist(), settingsLocked {
            memory.settings = before
            if !phase.working { settle(lastPresence) }
            return phase == .thinking
        }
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
            forgetReadiness()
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
        if let previous = whole, let raw, previous.profile != raw.profile {
            if memory.settings.effective(for: previous.profile).models != memory.settings.effective(for: raw.profile).models {
                forgive()
                helper = nil
            }
        }
        whole = raw
        let target = raw.map(movable)
        if space != target { space = target }
    }

    /// The window without the tabs Tabfold leaves alone.
    private func movable(_ raw: Space) -> Space { raw.excluding(memory.settings.excluded, apart: apart) }

    private func movable(_ raw: Space, confirmedBy state: Readiness) -> Space {
        confirmedDestinations(in: movable(raw), state: state)
    }

    private func confirmedDestinations(in space: Space, state: Readiness) -> Space {
        var result = space
        // A group could have changed since the snapshot. Keep it in the sidebar,
        // but don't offer its name or sites, or let a tab join it on this pass.
        if !state.missing.isEmpty {
            for index in result.groups.indices where !state.missing.isDisjoint(with: result.groups[index].members) {
                result.groups[index].available = false
            }
        }
        return result
    }

    private enum Question { case tabs, state }

    private func read(loudly: Bool = false) async throws -> Workspace {
        let workspace = try await ask(.tabs, loudly: loudly) { [browser] in try await browser.workspace() }
        if memory.followUndoGroups(in: workspace.spaces) { persist() }
        let gone = Set(memory.undos.filter { record in workspace.spaces.allSatisfy { record.remaining(in: $0).isEmpty } }.compactMap(\.entry))
        if closed != gone { closed = gone }
        return workspace
    }

    private func state(of space: Space, loudly: Bool) async throws -> Readiness {
        let state = try await ask(.state, loudly: loudly) { [browser] in try await browser.readiness(space) }
        if lastReadiness?.key != space.key || lastReadiness?.state != state {
            lastReadiness = (space.key, state)
        }
        hold = state.block.map { (space.key, $0) }
        busyTabs = state.unavailable.subtracting(state.separate)
        let ids = space.memberIDs.union(space.tabs.map(\.id))
        if checked != ids { checked = ids }
        lastState = (space.key, clock())
        apart.subtract(checked)
        apart.formUnion(state.separate)
        show(whole)
        return state
    }

    private func forgetReadiness() {
        lastReadiness = nil
        lastState = nil
    }

    /// Ardia misses a beat while it starts or updates. Only a lasting silence is worth a warning, and it
    /// lasts until the same question gets an answer.
    private func ask<Reply: Sendable>(_ question: Question, loudly: Bool,
                                      _ work: @Sendable () async throws -> Reply) async throws -> Reply {
        do {
            let reply = try await work()
            answered(question)
            return reply
        } catch {
            // A failed refresh can leave the window on screen. Privacy must
            // wait for confirmation before showing what the next request sees.
            forgetReadiness()
            guard case TabfoldError.unreachable(let message) = error else { throw error }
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
        if !apart.isEmpty {
            let open = workspace.spaces.reduce(into: Set<String>()) { ids, space in
                ids.formUnion(space.order)
                ids.formUnion(space.memberIDs)
            }
            apart.formIntersection(open)
        }
        if settings.learnCorrections, let previous = whole, previous.key == raw.key, !previous.groups.isEmpty {
            let loose = previous.memberIDs.intersection(raw.tabs.map(\.id))
            if !loose.isEmpty {
                let sources = Dictionary(uniqueKeysWithValues: previous.groups.flatMap { group in
                    group.members.map { ($0, group.id) }
                })
                for record in memory.undos where record.examples != nil && record.valid(at: now) {
                    let pulled = loose.filter { sources[$0] == record.targets[$0] }
                    memory.learn(record, loose: pulled, in: movable(raw), now: now)
                }
            }
        }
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
    public func check(_ mode: Mode, action: GroupingAction = .organize, presence: @MainActor () -> Presence) async {
        guard !busy else { return }
        guard recovered() else { settle(presence()); return }
        updateTimers()
        guard draft == nil, mode == .manual || action == .organize else { return }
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
        do { try await run(mode, action: action, presence: presence, valid: valid) }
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
        for model in settings.models where await classifier.ready(model) { return true }
        return false
    }

    /// There's a reason to believe that asking works again.
    private func forgive() {
        modelTrouble = nil
        stumbles = 0
        memory.retryAfter = nil
    }

    /// A retry is a new disclosure. Check its pages and destination hints again, even for a manual request.
    private func isClear(_ review: Review, manual: Bool) async -> Bool {
        guard let snapshot = try? await read() else { return false }
        let key = review.space.key
        let selected = manual ? snapshot.spaces.first { $0.shown && $0.key == key } : snapshot.foreground
        guard let raw = selected, raw.key == key,
              let state = try? await state(of: raw, loudly: false),
              state.block != .hidden, manual || state.block == nil, state.unavailable.isDisjoint(with: review.ids) else { return false }
        let live = movable(raw, confirmedBy: state)
        let pages = Dictionary(live.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard review.tabs.allSatisfy({ page in
            guard let tab = pages[page.id] else { return false }
            return tab.identity == page.identity && tab.site == page.site && (!review.shareTitles || tab.title == page.title)
        }) else { return false }
        let destinations = Dictionary(live.destinations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return review.available.allSatisfy { group in
            guard let current = destinations[group.id] else { return false }
            return current.offered == group.offered && current.sites == group.sites
        }
    }

    /// Goes through the chosen models until one has an answer. The next one is another request, so it only gets its turn
    /// while the person is still there and nothing is in the way.
    private func ask(_ review: Review, manual: Bool, presence: @MainActor () -> Presence, valid: () -> Bool) async throws -> Answer {
        let configured = settings.models
        // A fallback has already proved it can answer. Avoid a known failing
        // route on the next automatic check. Manual requests always try it.
        let now = clock()
        let available = configured.filter { model in
            guard let until = retryModel[model] else { return true }
            return until <= now || until.timeIntervalSince(now) > 3600
        }
        let models = manual || available.isEmpty ? configured : available
        var problems: [TabfoldError] = []
        for (index, model) in models.enumerated() {
            if model != .apple, problems.contains(where: \.isAboutCodex) { continue }
            if !problems.isEmpty {
                guard presence().awake, manual || presence().engaged else { break }
                let clear = await isClear(review, manual: manual)
                guard valid() else { throw CancellationError() }
                guard clear, presence().awake, manual || presence().engaged, settingsAreCurrent() else { break }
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
                retryModel[model] = nil
                setbacks[model] = nil
                return answer
            } catch let error as TabfoldError where error.wait != nil {
                guard valid() else { throw CancellationError() }
                let delay = min(3600, max(300, error.wait ?? 300))
                for candidate in configured where candidate == model || (error.isAboutCodex && candidate != .apple) {
                    retryModel[candidate] = clock().addingTimeInterval(delay)
                }
                setbacks[model] = Setback(message: error.localizedDescription, when: clock())
                problems.append(error)
            }
        }
        throw TabfoldError.together(problems)
    }

    private func run(_ mode: Mode, action: GroupingAction, presence: @MainActor () -> Presence, valid: () -> Bool) async throws {
        let manual = mode == .manual
        let automatic = mode == .automatic
        let workspace = try await read(loudly: manual)
        guard valid() else { throw CancellationError() }
        if let sent { confirm(sent, in: workspace, aloud: !manual) }
        if let result = reconcileUndos(in: workspace), !manual { say(result.outcome) }
        // A private or small window can have the focus. The last regular one stays on show, and nothing moves in it.
        guard let raw = workspace.visible(last: lastFocused) else { show(nil); return }
        let now = clock()
        observe(workspace, selecting: raw, now: now, engaged: automatic && raw.focused && presence().engaged)
        var target = movable(raw)
        guard storageTrouble == nil else { return }
        await recheckModels(mode)
        guard valid() else { throw CancellationError() }
        sweep(open: Set(workspace.spaces.map(\.key)))
        let expired = lastState.map { $0.key != raw.key || !(0..<60).contains(now.timeIntervalSince($0.when)) } ?? true
        guard mode != .refresh else {
            // What was unclear or in the way last time gets asked again, so the status doesn't outlive its reason.
            if expired || misses[.state] != nil || hold?.key == target.key || !busyTabs.isEmpty ||
               !checked.isSuperset(of: raw.tabs.map(\.id)) || !checked.isSuperset(of: raw.memberIDs) {
                _ = try await state(of: raw, loudly: false)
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
        // A tab that left its container can be the second loose tab. A cached exclusion
        // must not keep us from asking Ardia whether there's now enough to sort.
        var refreshed: Readiness?
        if !apart.isEmpty, manual || expired, !apart.isDisjoint(with: raw.order) || !apart.isDisjoint(with: raw.memberIDs) {
            refreshed = try await state(of: raw, loudly: manual)
            guard valid() else { throw CancellationError() }
            target = movable(raw)
        }
        let placed = placed
        func reason(in space: Space) -> Trigger? {
            var space = space
            if !manual { space.tabs.removeAll { placed.contains($0.id) } }
            return watch.trigger(in: space, settings: settings, now: now, present: presence().engaged,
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
        let readiness: Readiness
        if let refreshed { readiness = refreshed }
        else { readiness = try await state(of: raw, loudly: manual) }
        guard valid() else { throw CancellationError() }
        target = movable(raw, confirmedBy: readiness)
        if !readiness.separate.isEmpty { memory.watches[target.key]?.settle(readiness.separate) }
        guard readiness.block != .hidden else {
            if manual { say("Show that Ardia window and try again.") }
            return
        }
        // Someone who clicks Organize Now wants an answer, even with a video on.
        guard manual || readiness.block == nil else { return }
        var ready = target
        ready.tabs.removeAll { readiness.unavailable.contains($0.id) }
        // They already asked about every tab that's ready, and the plans are only waiting to go ahead.
        let current = promised.filter { $0.lasts(at: now) }, asked = current.reduce(into: Set<String>()) { $0.formUnion($1.covered) }
        if manual, action == .organize, !current.isEmpty, asked.isSuperset(of: watch.candidates(in: ready, manual: true).map(\.id)) {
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
        if action == .pick {
            guard presence().awake else { return }
            draft = GroupingDraft(space: ready, suggestions: nil, rules: false, now: clock())
            return
        }
        let rules = settings.method == .rules
        let matcher = rules ? settings.matcher : nil
        let candidates = watch.candidates(in: ready, manual: manual, rules: matcher)
        var review = Review(space: target, tabs: candidates, fresh: Set(watch.pending.keys), trigger: trigger,
                            shareTitles: settings.shareTitles, preferences: settings.preferences)
        review.previousLooks = watch.looked ?? [:]
        guard presence().awake, manual || presence().engaged else { return }

        let plan: Plan, covered: Set<String>, by: Model?
        if let matcher {
            if manual { ready.tabs = matcher.eligibleTabs(in: ready) }
            plan = matcher.plan(for: review, apart: readiness.separate, protected: manual ? [] : watch.protected)
            covered = review.ids
            by = nil
        } else {
            let before = memory
            // Manual requests don't start the pause between automatic reviews.
            if !manual { memory.lastAttempt = clock() }
            memory.attempts.append(clock())
            memory.prune(at: clock())
            guard settingsAreCurrent(), persist() else { memory = before; return }
            phase = .thinking
            asking = candidates.count
            unanswered = true
            let answer = try await ask(review, manual: manual, presence: presence, valid: valid)
            guard valid() else { throw CancellationError() }
            forgive()
            by = turn == settings.models.first ? nil : turn
            unanswered = false
            covered = answer.covered ?? review.ids
            let proposed = review.plan(answer)
            plan = automatic && settings.learnCorrections ? memory.respectingCorrections(proposed, now: clock()) : proposed
        }
        helper = by
        let considered = candidates.filter { covered.contains($0.id) }
        behind = manual ? watch.waitingTurn(in: ready, after: considered, now: now) : behind.subtracting(covered)
        if action == .preview {
            let message = plan.moves.isEmpty ? (rules ? "No matching site rules" : "No clear matches") : "Previewed groups"
            let line = Entry(message, when: clock(), trigger: .manual, standIn: by)
            memory.record(line, alone: true)
            if plan.moves.isEmpty { say(message + ". Your tabs haven’t moved.") }
            else if presence().awake {
                draft = GroupingDraft(space: ready, suggestions: plan, rules: rules, now: clock(), by: by, line: line.id)
            } else { say("Preview closed. Your tabs haven’t moved.") }
            persist()
            return
        }
        // It takes the place of a plan that was still waiting, if it's about the same tabs.
        for job in held(in: target) where !job.plan.ids.isDisjoint(with: covered) {
            discard(job, job.plan.fitted(to: target) == nil ? Self.changed : "A newer answer came before the tabs could move")
        }
        if manual { say(nil) }
        // A plan that has just been dropped gave its hour back.
        let answered = clock(), earlier = memory.watches[target.key]?.lastReview
        // The others stay loose, and that's settled even if the plan has to wait.
        memory.watches[target.key]?.reviewed(covered.subtracting(plan.ids), at: answered, partial: covered.count < candidates.count)
        if plan.moves.isEmpty {
            let message = rules ? "No sites matched a rule." :
                "\(turn.short) found no clear matches among \(considered.count) \(considered.count == 1 ? "tab" : "tabs")."
            finish(Entry(rules ? "No matching site rules" : "No clear matches", when: answered, trigger: trigger, standIn: by),
                   note: Self.joined(message, leftOut()))
            return
        }
        let job = Held(plan: plan, trigger: trigger, covered: covered, made: answered, by: by, usesRules: rules, earlier: earlier)
        try await carryOut(job, byHand: manual, presence: presence, valid: valid)
        if manual { say(Self.joined(said, leftOut(besides: covered)), explaining: explains) }
    }

    /// Moves what still fits the sidebar. If the person has stepped away or the page is busy, the
    /// finished plan waits for them. Throwing it away would mean asking for it again.
    private func carryOut(_ job: Held, byHand: Bool, presence: @MainActor () -> Presence, valid: () -> Bool) async throws {
        let local = memory.settings.effective(for: job.plan.before.profile)
        let plan = job.trigger != .manual && !job.usesRules && local.learnCorrections
            ? memory.respectingCorrections(job.plan, now: clock()) : job.plan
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
        var live = movable(raw, confirmedBy: readiness)
        // Someone who takes tabs out of a group wants them loose. A plan Tabfold asked for before that doesn't know.
        if job.trigger != .manual, let loose = memory.watches[job.key]?.protected { live.tabs.removeAll { loose.contains($0.id) } }
        guard live.shown, readiness.block != .hidden else {
            if byHand { say("Show that window and profile again, and the tabs move.") }
            return
        }
        guard byHand || (live.focused && readiness.block == nil) else { return }
        var ready = live
        ready.tabs.removeAll { readiness.unavailable.contains($0.id) }
        func fit(_ space: Space) -> Plan? {
            job.usesRules ? local.matcher.fitted(plan, to: space, apart: readiness.separate) : plan.fitted(to: space)
        }
        let whole = fit(live)?.split()
        guard let going = fit(ready)?.split().now else {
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
        guard presence().awake, byHand || presence().engaged, settingsAreCurrent() else { return }

        phase = .applying
        drop(job)
        // This goes on record first. The person may change their mind while the tabs are on the move.
        sent = Sent(plan: going, later: whole?.later, busy: whole?.now?.without(going.ids), job: job, byHand: byHand, when: clock())
        // A lost reply can hide a success, and Ardia may refuse a detail such as an icon. So the reply
        // doesn't count. Only the sidebar shows what happened.
        _ = try? await browser.apply(going.operations(colored: local.colorsGroups))
        let result = try await verify()
        if let sent { confirm(sent, in: result, aloud: true) }
    }

    /// Holds on to what couldn't move with the others: the tab the person is on, or tabs that were busy.
    private func keep(_ part: Plan, of job: Held, reading: Bool, told: UUID? = nil) {
        // It says nothing about the other tabs of that plan.
        let covered = job.covered.subtracting(job.plan.ids).union(part.ids)
        held.append(Held(plan: part, trigger: job.trigger, covered: covered, made: job.made, by: job.by,
                         usesRules: job.usesRules, reading: reading, told: told))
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
        guard var record = plan.receipt(after: after, now: sent.when, updateIcons: sent.job.updateIcons) else {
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
            : !plan.iconsConfirmed(after: after, receipt: record, updateIcons: sent.job.updateIcons) ? grouped + ". Ardia didn’t confirm every group icon."
            : grouped
        let entry = Entry(message, when: sent.when, trigger: trigger, moved: count, groups: record.names,
                          changes: plan.changes(in: record), standIn: sent.job.by)
        if !sent.job.usesRules, memory.settings.effective(for: raw.profile).learnCorrections {
            let names = Dictionary(uniqueKeysWithValues: after.groups.map { ($0.id, $0.name) })
            var examples: [String: Correction] = [:]
            for tab in plan.before.tabs {
                guard let target = record.targets[tab.id], let name = names[target] else { continue }
                examples[tab.id] = Correction(tab, group: name, profile: raw.profile, now: sent.when)
            }
            record.examples = examples.isEmpty ? nil : examples
        }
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
        guard canUndo, !busy, presence().awake else { return }
        guard settingsAreCurrent() else { settle(presence()); return }
        busy = true
        phase = .restoring
        reset()
        if let snapshot = try? await read(loudly: true) {
            // Moves that couldn't be checked yet are newer than anything on record.
            if let sent { confirm(sent, in: snapshot, aloud: false) }
            let requested = entry ?? memory.undo?.entry
            let earlier = reconcileUndos(in: snapshot, requesting: requested)
            do {
                // Someone who didn't get an answer presses the button again, and the first time may have worked.
                if let earlier, earlier.entry == requested, !memory.undos.contains(where: { $0.entry == requested }) { say(earlier.outcome) }
                else if presence().awake, !Task.isCancelled { say(try await undo(requested, in: snapshot)) }
            }
            catch { say("Ardia didn’t confirm the undo. Check your sidebar before trying again.") }
            persist()
        } else { say("Ardia didn’t answer, so nothing moved. Try again in a moment.") }
        busy = false
        settle(presence())
    }

    /// A restart may follow a successful write whose confirmation never arrived.
    /// Learn what happened from a fresh sidebar without sending the write again.
    private func reconcileUndos(in workspace: Workspace, requesting entry: UUID? = nil) -> (entry: UUID?, outcome: String)? {
        var result: (entry: UUID?, outcome: String)?
        for record in memory.undos where record.valid(at: clock()) {
            guard let eligible = record.restoring else { continue }
            let undoing = Undoing(record: record, eligible: eligible)
            guard undoing.shows(in: workspace) else { continue }
            let message = conclude(undoing, in: workspace)
            if result == nil || record.entry == entry { result = (record.entry, message) }
        }
        if result != nil { persist() }
        return result
    }

    /// Returns what came of it.
    private func undo(_ entry: UUID?, in snapshot: Workspace) async throws -> String {
        guard let index = memory.undos.firstIndex(where: { (entry == nil || $0.entry == entry) && $0.valid(at: clock()) }) else {
            return "Those tabs have already moved or closed."
        }
        let record = memory.undos[index]
        // A window that was closed and reopened has a new id, and groups can be dragged from one to another.
        let homes = snapshot.spaces.filter { !record.remaining(in: $0).isEmpty }
        guard !homes.isEmpty else {
            guard record.inClosedWindows(snapshot.spaces).isEmpty else {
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
        let eligible = Set(ready.flatMap { record.restorable(in: $0) }).union(record.restoring ?? [])
        let undoing = Undoing(record: record, eligible: eligible)
        memory.undos[index].restoring = eligible
        guard persist() else {
            memory.undos[index].restoring = record.restoring
            return "Tabfold couldn’t save your undo. Your tabs haven’t moved."
        }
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
        let record = undoing.record, eligible = undoing.eligible
        var restored: Set<String> = []
        for space in updated.spaces {
            let loose = eligible.intersection(space.order)
            guard !loose.isEmpty else { continue }
            _ = memory.observe(movable(space), now: clock())
            memory.watches[space.key]?.protected.formUnion(loose)
            memory.watches[space.key]?.settle(loose)
            memory.learn(record, loose: loose, in: movable(space), now: clock())
            restored.formUnion(loose)
        }
        show(updated.visible(last: lastFocused))
        // What is still in its group: Ardia left it there, its window isn't on show, or someone pinned the group.
        let missing = record.inClosedWindows(updated.spaces)
        let remaining = Set(updated.spaces.flatMap { record.remaining(in: $0) }).union(missing)
        if let index = memory.undos.firstIndex(where: { $0.isSame(as: record) }) {
            let groups = updated.spaces.flatMap(\.groups)
            for newer in 0..<index { memory.undos[newer].learn(from: record, restored: restored, groups: groups) }
            if remaining.isEmpty { memory.undos.remove(at: index) }
            else {
                let unconfirmed = eligible.intersection(missing)
                memory.undos[index].targets = record.targets.filter { remaining.contains($0.key) }
                memory.undos[index].restoring = unconfirmed.isEmpty ? nil : unconfirmed
            }
        }
        guard !restored.isEmpty else {
            return remaining.isEmpty || !missing.isEmpty ? "The window closed before Tabfold could check the undo."
                : "Ardia left the tabs where they were. Check your sidebar before trying again."
        }
        let done = "\(restored.count) \(restored.count == 1 ? "tab" : "tabs")"
        guard remaining.isEmpty else {
            let rest = "\(remaining.count) more \(remaining.count == 1 ? "is" : "are") in a"
            let why = !missing.isEmpty ? "Reopen the other window to finish the undo."
                : !remaining.isDisjoint(with: eligible) ? "\(remaining.count) didn’t move, so you can undo again."
                : updated.spaces.contains { !record.restorable(in: $0).isEmpty } ? rest + " window or profile that isn’t showing."
                : rest + " pinned, shared or split group now and will stay there."
            return "Put \(done) back. \(why)"
        }
        if let index = memory.history.firstIndex(where: { $0.id == record.entry }) { memory.history[index].undone = true }
        else { memory.record(Entry("Put \(done) back", when: clock())) }
        if let icons = record.addedIcons, updated.spaces.contains(where: { space in
            space.groups.contains { group in icons[group.id].map { group.icon == .custom($0) } == true }
        }) { return "Put \(done) back. Ardia kept the group icon." }
        return "Put \(done) back."
    }

    /// The menu also lists fixed and skipped tabs. Clicking one is a local
    /// navigation request, separate from search and grouping eligibility.
    public func show(_ tab: Tab, in key: String, beforeFocus: @MainActor () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, !tab.id.isEmpty, !tab.identity.isEmpty,
              let shown = space, shown.key == key, Self.page(tab.id, in: shown)?.identity == tab.identity,
              let snapshot = try? await browser.workspace(), !Task.isCancelled, space?.key == key,
              let window = snapshot.spaces.first(where: { $0.key == key && $0.shown }),
              snapshot.spaces.count(where: { $0.window == window.window && $0.shown }) == 1,
              !TabSearch.ambiguousIDs(in: snapshot).contains(tab.id),
              let live = Self.page(tab.id, in: movable(window)),
              live.site == tab.site, live.identity == tab.identity, beforeFocus() else { return false }
        return (try? await browser.focus(tab.id)) == true
    }

    private static func page(_ id: String, in space: Space) -> Tab? {
        if let page = space.tabs.first(where: { $0.id == id }) ?? space.skipped.first(where: { $0.id == id })
            ?? space.fixed.first(where: { $0.id == id }) { return page }
        for group in space.groups where group.members.contains(id) {
            if let page = group.tabs.first(where: { $0.id == id }) { return page }
        }
        return nil
    }

    /// For callers with only an ID, bind it to the displayed page if possible.
    public func show(_ tab: String) async -> Bool {
        if let space {
            guard let page = Self.page(tab, in: space) else { return false }
            return await show(page, in: space.key)
        }
        guard !Task.isCancelled, !tab.isEmpty, let snapshot = try? await browser.workspace(),
              let current = snapshot.foreground, Self.page(tab, in: current) != nil,
              !TabSearch.ambiguousIDs(in: snapshot).contains(tab), !Task.isCancelled else { return false }
        return (try? await browser.focus(tab)) == true
    }

    /// Refreshing a search or selecting a result never asks a model. A result has to
    /// be in the same page, regular window and profile on the second read.
    public func searchIndex() async throws -> TabSearch {
        try await searchIndex(selecting: nil)
    }

    private func searchIndex(selecting match: TabSearch.Match?) async throws -> TabSearch {
        guard let current = space else { throw TabfoldError.problem("Open a regular Ardia window first.") }
        let version = generation
        let index = try await TabSearch.load(from: browser, current: current, excluding: memory.settings.excluded, selecting: match)
        try Task.checkCancellation()
        guard generation == version, current.key == space?.key else {
            throw TabfoldError.problem("Ardia couldn’t confirm the tabs in this window.")
        }
        return index
    }

    public func show(_ match: TabSearch.Match, beforeFocus: @MainActor () -> Bool = { true }) async -> Bool {
        guard let index = try? await searchIndex(selecting: match), let live = index.revalidate(match),
              !Task.isCancelled, beforeFocus() else { return false }
        return (try? await browser.focus(live.tab.id)) == true
    }

    public func updateTimers() {
        guard !busy else { return }
        let now = clock()
        if let date = memory.settings.resumeAt, date <= now, !lost { configure { $0.enabled = true } }
        if let draft, !(0...600).contains(draft.expires.timeIntervalSince(now)) {
            self.draft = nil
            say("The selection expired. Your tabs haven’t moved.")
        }
    }

    public func isKeptLoose(_ id: String) -> Bool {
        guard let space else { return false }
        return memory.watches[space.key]?.protected.contains(id) == true
    }

    public func keepLoose(_ tab: Tab, _ keep: Bool) {
        guard !settingsLocked, !phase.moving, draft == nil, let space,
              space.tabs.contains(where: { $0.id == tab.id && $0.identity == tab.identity }) else { return }
        if keep {
            for job in held(in: space) where job.trigger != .manual && job.plan.ids.contains(tab.id) {
                discard(job, "You chose to keep a tab loose")
            }
        }
        memory.watches[space.key]?.keepLoose(tab.id, untilAllowed: keep, now: clock())
        if automaticRun { generation += 1 }
        persist()
        if !busy { settle(lastPresence) }
    }

    public func cancelDraft() {
        guard !phase.moving else { return }
        draft = nil
    }

    public func apply(_ choice: GroupingDraft.Selection, presence: @MainActor () -> Presence) async {
        guard !busy, let draft, draft.id == choice.draftID, recovered() else { return }
        busy = true
        defer { busy = false; settle(presence()) }
        let version = generation
        do {
            guard presence().awake else { throw TabfoldError.problem("Choose the tabs again after waking your Mac.") }
            let snapshot = try await read(loudly: true)
            guard let raw = snapshot.spaces.first(where: { $0.key == draft.before.key && $0.shown }) else {
                throw TabfoldError.problem("That window or profile is no longer showing.")
            }
            let state = try await state(of: raw, loudly: true)
            let live = movable(raw, confirmedBy: state)
            let plan = try draft.checked(choice, live: live, state: state, now: clock(), rules: settings.matcher)
            guard generation == version, presence().awake, self.draft?.id == draft.id, !Task.isCancelled,
                  sent == nil, settingsAreCurrent(), persist() else { throw CancellationError() }
            self.draft = nil
            for job in held(in: live) where !job.plan.ids.isDisjoint(with: plan.ids) {
                discard(job, "You picked another group for these tabs")
            }
            let job = Held(plan: plan, trigger: .manual, covered: plan.ids, made: clock(), by: draft.by,
                           usesRules: draft.usesRules, updateIcons: !draft.picking, line: draft.line)
            phase = .applying
            sent = Sent(plan: plan, later: nil, busy: nil, job: job, byHand: true, when: clock())
            _ = try? await browser.apply(plan.operations(colored: settings.colorsGroups, updateIcons: !draft.picking))
            let result = try await verify()
            if let sent { confirm(sent, in: result, aloud: true) }
        } catch {
            self.draft = nil
            say(sent != nil ? Self.unchecked : (error is CancellationError ? "Stopped. Your tabs haven’t moved." : error.localizedDescription))
        }
    }

    /// The latest grouping that can still be undone.
    public var latest: Outcome? {
        guard let record = memory.undos.first(where: { $0.valid(at: clock()) && $0.entry.map(closed.contains) != true }) else { return nil }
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

extension Organizer {
    @discardableResult
    public func merge(_ suggestion: GroupMerge, presence: @MainActor () -> Presence) async -> Bool {
        guard !busy, !lost, draft == nil, sent == nil, settingsAreCurrent(), presence().awake,
              space?.cleanupSuggestions.contains(suggestion) == true else { return false }
        busy = true
        defer { busy = false; settle(presence()) }
        let version = generation
        let stale = "The groups changed or a tab is busy. Check the sidebar and try again."
        do {
            let snapshot = try await read(loudly: true)
            guard let raw = snapshot.visible(last: lastFocused), raw.key == suggestion.key else {
                say(stale)
                return false
            }
            let state = try await state(of: raw, loudly: true)
            let live = movable(raw, confirmedBy: state)
            guard state.block == nil, suggestion.members.isDisjoint(with: state.unavailable),
                  suggestion.members.isDisjoint(with: state.busyMembers), live.cleanupSuggestions.contains(suggestion),
                  generation == version, settingsAreCurrent(), !Task.isCancelled, presence().awake else {
                show(raw)
                say(stale)
                return false
            }
            phase = .applying
            let source = suggestion.source, destination = suggestion.destination
            _ = try? await browser.apply([.move(tabs: source.members, group: destination.id)])
            let updated = try await verify()
            guard let after = updated.spaces.first(where: { $0.key == suggestion.key }) else {
                say(Self.unchecked)
                return false
            }
            observe(updated, selecting: after, now: clock(), engaged: false)
            let combined = after.groups.first { $0.id == destination.id }
            guard let combined, suggestion.members.isSubset(of: combined.members),
                  !after.groups.contains(where: { $0.id == source.id }) else {
                say("Ardia didn’t confirm the full merge. Check the sidebar.")
                return false
            }
            let message = "Merged \(source.members.count) \(source.members.count == 1 ? "tab" : "tabs") into \(destination.name)."
            finish(Entry(message, when: clock(), trigger: .manual), note: message)
            return true
        } catch {
            say(phase.moving ? Self.unchecked : "Ardia didn’t answer. No merge was requested.")
            return false
        }
    }
}

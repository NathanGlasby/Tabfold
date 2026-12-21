import Foundation
import Observation

public enum Phase: Equatable, Sendable {
    case waiting, paused, idle, background, ready, queued, playback, thinking, applying, restoring, issue(String)

    public var title: String {
        switch self {
        case .waiting: "Waiting for Ardia"
        case .paused: "Paused"
        case .idle: "Waiting for activity"
        case .background: "Ardia is in the background"
        case .ready: "Caught up"
        case .queued: "Changes waiting"
        case .playback: "Waiting for playback"
        case .thinking: "Grouping with Luna"
        case .applying: "Moving tabs"
        case .restoring: "Restoring tabs"
        case .issue: "Needs attention"
        }
    }
    public var working: Bool { self == .thinking || self == .applying || self == .restoring }
}

public enum Mode: Sendable { case automatic, refresh, manual }

@MainActor @Observable
public final class Organizer {
    public private(set) var memory: Memory
    public private(set) var phase: Phase = .waiting
    public private(set) var space: Space?
    public private(set) var busy = false
    public private(set) var lastRead: Date?
    public private(set) var note: String?
    public private(set) var storageError: String?
    /// A live event only. Opening the menu or reloading history must never
    /// re-announce a previous grouping to a menu bar manager.
    @ObservationIgnored public var didGroup: (@MainActor (String) -> Void)?

    public var pending: Int {
        guard let key = space?.key else { return 0 }
        return memory.watches[key]?.pending.count ?? 0
    }
    public var canUndo: Bool { memory.undo != nil && !busy && storageError == nil }
    public var canOrganize: Bool {
        guard let space, !busy, storageError == nil else { return false }
        return !space.tabs.isEmpty && (space.tabs.count >= 2 || !space.destinations.isEmpty)
    }

    @ObservationIgnored private let browser: any BrowserClient
    @ObservationIgnored private let classifier: any Classifier
    @ObservationIgnored private let store: LocalStore?
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var focus = FocusSession()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastWrite: Date?
    @ObservationIgnored private var holdUntil: Date?

    public init(browser: any BrowserClient = Ardia(), classifier: any Classifier = Luna(),
                store: LocalStore? = .standard, initial: Memory = Memory(),
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.browser = browser
        self.classifier = classifier
        self.store = store
        self.clock = now
        do { memory = try store?.read() ?? initial }
        catch {
            memory = initial
            storageError = "Tabfold couldn't read its saved state. Your original file is intact."
        }
        memory.prune(at: now())
        if let storageError { phase = .issue(storageError) }
        else if !memory.settings.enabled { phase = .paused }
    }

    @discardableResult
    private func persist() -> Bool {
        guard storageError == nil else { return false }
        do {
            try store?.save(memory)
            lastWrite = clock()
            return true
        } catch {
            storageError = "Tabfold couldn't save its memory. Check the Application Support folder."
            phase = .issue(storageError!)
            return false
        }
    }

    public func configure(_ edit: (inout Settings) -> Void) {
        guard storageError == nil, phase != .applying, phase != .restoring else { return }
        var preferences = memory.settings
        edit(&preferences)
        guard preferences != memory.settings else { return }
        generation += 1
        memory.settings = preferences
        note = nil
        holdUntil = nil
        if !preferences.enabled { focus = FocusSession(); phase = .paused }
        else { phase = space == nil ? .waiting : (pending == 0 ? .ready : .queued) }
        persist()
    }

    public func park(_ reason: Phase) {
        focus = FocusSession()
        guard !busy, storageError == nil else { return }
        if let holdUntil, holdUntil > clock(), case .issue = phase { return }
        phase = memory.settings.enabled ? reason : .paused
    }

    private func report(_ message: String, trigger: Trigger? = nil) {
        phase = .issue(message)
        note = message
        holdUntil = clock().addingTimeInterval(60)
        if memory.history.first?.message != message { memory.record(Entry(message, when: clock(), trigger: trigger)) }
        persist()
    }

    private func observe(_ workspace: Workspace, selecting target: Space, now: Date, engaged: Bool) -> Watch {
        let seed = !memory.seeded
        if seed {
            for space in workspace.spaces {
                _ = memory.observe(space.excluding(memory.settings.excluded), now: now)
            }
            memory.seeded = !workspace.spaces.isEmpty
        }
        let previous = memory.watches[target.key]
        let watch = memory.observe(target, now: now, focusedWork: engaged && focus.qualifies(at: now))
        if engaged { focus.record(active: target.active, now: now, engaged: true) }
        space = target
        lastRead = now
        if seed || previous?.known != watch.known || previous?.inGroups != watch.inGroups ||
            previous?.pending != watch.pending || previous?.protected != watch.protected ||
            now.timeIntervalSince(lastWrite ?? .distantPast) >= 3600 {
            memory.prune(at: now)
            persist()
        }
        return watch
    }

    private func settle(_ presence: Presence) {
        if let storageError { phase = .issue(storageError) }
        else if !memory.settings.enabled { phase = .paused }
        else if !presence.frontmost { phase = .background }
        else if !presence.engaged { phase = .idle }
        else { phase = pending > 0 ? .queued : .ready }
    }

    /// A refresh can populate the UI, but is never permission to run Luna.
    public func check(_ mode: Mode, presence: @MainActor () -> Presence) async {
        guard !busy, storageError == nil else { return }
        let manual = mode == .manual
        let automatic = mode == .automatic
        if automatic && (!memory.settings.enabled || !presence().engaged) {
            focus = FocusSession()
            settle(presence())
            return
        }
        if !manual, let holdUntil, clock() < holdUntil { return }
        busy = true
        defer { busy = false }
        let version = generation
        let valid: () -> Bool = { [self] in
            generation == version && !Task.isCancelled && storageError == nil
        }
        var cause: Trigger?
        do {
            let workspace = try await browser.workspace()
            guard valid() else { return }
            guard let raw = automatic ? workspace.foreground : workspace.visible else {
                space = nil
                phase = .waiting
                return
            }
            let target = raw.excluding(memory.settings.excluded)
            let now = clock()
            let watch = observe(workspace, selecting: target, now: now, engaged: automatic && presence().engaged)
            guard valid() else { return }
            if manual { note = nil; holdUntil = nil }
            settle(presence())
            guard mode != .refresh else { return }
            guard let trigger = watch.trigger(in: target, settings: memory.settings, now: now,
                                              present: presence().engaged, lastAttempt: memory.lastAttempt,
                                              manual: manual) else {
                if manual { note = "Open two related tabs or a tab that fits an existing group." }
                return
            }
            let readiness = try await browser.readiness(target)
            guard valid() else { return }
            guard !readiness.blocked else {
                phase = .playback
                if manual { note = "Wait for playback or loading to finish, then try again." }
                return
            }
            var ready = target
            ready.tabs.removeAll { readiness.unavailable.contains($0.id) }
            let candidates = watch.candidates(in: ready, manual: manual)
            guard !candidates.isEmpty, candidates.count >= 2 || !ready.destinations.isEmpty,
                  manual || candidates.contains(where: { watch.pending[$0.id] != nil }) else {
                if manual { note = "There aren't enough ready tabs to group." }
                return
            }
            let review = Review(space: target, tabs: candidates, fresh: Set(watch.pending.keys),
                                trigger: trigger, shareTitles: memory.settings.shareTitles)
            guard presence().awake, manual || presence().engaged else { settle(presence()); return }

            phase = .thinking
            cause = trigger
            memory.lastAttempt = clock()
            memory.attempts.append(clock())
            memory.prune(at: clock())
            guard persist(), valid(), presence().awake, manual || presence().engaged else {
                settle(presence())
                return
            }
            let answer = try await classifier.suggest(review)
            guard valid() else { settle(presence()); return }
            let plan = try review.plan(answer)
            if plan.moves.isEmpty {
                memory.watches[target.key]?.reviewed(review.ids, at: clock())
                finish("No clear matches", trigger: trigger, presence: presence())
                return
            }
            guard presence().awake, manual || presence().engaged else {
                deferPlan("You stepped away before the tabs moved.", trigger: trigger, presence: presence())
                return
            }
            let fresh = try await browser.workspace()
            guard valid() else { return }
            guard let live = fresh.spaces.first(where: { $0.key == target.key && $0.shown }),
                  manual || live.focused, plan.stillValid(in: live.excluding(memory.settings.excluded)) else {
                deferPlan("The tabs changed. Tabfold will check again.", trigger: trigger, presence: presence())
                return
            }
            let final = try await browser.readiness(live)
            guard valid(), presence().awake, manual || presence().engaged, !final.blocked,
                  plan.ids.isDisjoint(with: final.unavailable) else {
                deferPlan("The browser is busy. Tabfold will wait.", trigger: trigger, presence: presence())
                return
            }
            phase = .applying
            // A dropped socket can hide a partial success. Always check the
            // actual sidebar before reporting a result or offering undo.
            let accepted = (try? await browser.apply(plan.operations)) == true
            let result = try await browser.workspace()
            guard let after = result.spaces.first(where: { $0.key == target.key }) else {
                report("The window closed before Tabfold could verify the groups.", trigger: trigger)
                return
            }
            let newSpace = after.excluding(memory.settings.excluded)
            if let record = plan.receipt(after: newSpace, now: clock()) {
                memory.undo = record
                let count = record.targets.count
                let complete = accepted && count == plan.ids.count && target.active == after.active
                memory.watches[target.key]?.reviewed(complete ? review.ids : Set(record.targets.keys), at: clock())
                _ = observe(result, selecting: newSpace, now: clock(), engaged: false)
                let grouped = "Grouped \(count) \(count == 1 ? "tab" : "tabs")"
                let message: String
                if !complete { message = "Verified \(count) of \(plan.ids.count) moves. Check Ardia." }
                else if !plan.iconsConfirmed(after: newSpace, receipt: record) {
                    message = grouped + ". Ardia didn’t confirm every group icon."
                } else { message = grouped }
                finish(message, trigger: trigger, moved: count, groups: record.names, presence: presence())
                if complete { didGroup?(message) }
            } else {
                report("Ardia didn't confirm any moves. Check your sidebar.", trigger: trigger)
            }
        } catch is CancellationError { settle(presence()) }
        catch {
            if Task.isCancelled || !valid() { settle(presence()); return }
            report((error as? TabfoldError)?.localizedDescription ?? "Couldn't confirm the browser state. Check Ardia.",
                   trigger: cause)
        }
    }

    private func deferPlan(_ message: String, trigger: Trigger, presence: Presence) {
        finish(message, trigger: trigger, presence: presence)
    }

    private func finish(_ message: String, trigger: Trigger? = nil, moved: Int = 0,
                        groups: [String] = [], presence: Presence) {
        memory.record(Entry(message, when: clock(), trigger: trigger, moved: moved, groups: groups))
        note = message
        holdUntil = nil
        settle(presence)
        persist()
    }

    public func undo(presence: @MainActor () -> Presence) async {
        guard canUndo, let record = memory.undo else { return }
        busy = true
        phase = .restoring
        defer { busy = false }
        do {
            let snapshot = try await browser.workspace()
            guard let current = snapshot.spaces.first(where: { $0.key == record.key && $0.shown }) else {
                report("Open the original Ardia window and profile to undo."); return
            }
            let ops = record.operations(in: current)
            guard !ops.isEmpty else {
                memory.undo = nil
                finish("Those tabs have already moved or closed.", presence: presence())
                return
            }
            let eligible = Set(record.restorable(in: current))
            _ = try? await browser.apply(ops)
            let updated = try await browser.workspace()
            guard let result = updated.spaces.first(where: { $0.key == record.key }) else {
                report("The window closed before Tabfold could verify the undo."); return
            }
            let restored = Set(result.order).intersection(eligible)
            _ = observe(updated, selecting: result.excluding(memory.settings.excluded), now: clock(), engaged: false)
            memory.watches[record.key]?.protected.formUnion(restored)
            memory.watches[record.key]?.reviewed(restored, at: clock())
            let remaining = Set(record.restorable(in: result))
            if remaining.isEmpty { memory.undo = nil }
            else { memory.undo?.targets = record.targets.filter { remaining.contains($0.key) } }
            let message = remaining.isEmpty ? "Restored \(restored.count) \(restored.count == 1 ? "tab" : "tabs")" :
                "Restored \(restored.count) tabs. You can retry the remaining moves."
            finish(message, presence: presence())
        } catch {
            report("Couldn't verify the undo. Check Ardia before trying again.")
        }
    }
}

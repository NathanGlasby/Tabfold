import AppKit
import ServiceManagement
import Observation
import TabfoldCore

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Overview", activity = "Activity", settings = "Settings", privacy = "Privacy"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: "rectangle.stack"
        case .activity: "clock.arrow.circlepath"
        case .settings: "gearshape"
        case .privacy: "hand.raised"
        }
    }
}

@MainActor @Observable
final class Runtime {
    let organizer: Organizer
    let updates: AppUpdates
    let demonstration: Bool
    @ObservationIgnored let probe: any Surroundings
    @ObservationIgnored private let tools: () -> Executables
    @ObservationIgnored private let catalog: () async -> [Model]
    @ObservationIgnored private let apple: () -> AppleIntelligence.State
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let events: ArdiaEvents?
    @ObservationIgnored private var eventWake: Task<Void, Never>?
    @ObservationIgnored private var browserChanged = false
    @ObservationIgnored private var previousDisplay = -Double.infinity
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private(set) var navigation: Task<Void, Never>?
    /// A context menu can outlive the page under the pointer. The tab's
    /// number alone doesn't identify a page after navigation.
    private struct PickOrigin: Equatable {
        let window: String
        let id: String
        let site: String
        let identity: String

        init?(_ id: String?, in space: Space?) {
            guard let id, let space, let tab = space.tabs.first(where: { $0.id == id }) else { return nil }
            self.window = space.key
            self.id = id
            self.site = tab.site
            self.identity = tab.identity
        }
    }
    private enum Request: Equatable { case organize, choose(GroupingAction, PickOrigin?), undo(UUID?) }
    /// What was pressed during one of the short reads. It goes next, in that order, instead of getting lost.
    @ObservationIgnored private var asked: [Request] = []
    @ObservationIgnored private var choosing = false
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var interruptible = false
    @ObservationIgnored private var previousScan = -Double.infinity
    @ObservationIgnored private(set) var resetIcon: Task<Void, Never>?
    @ObservationIgnored private(set) var revealTask: Task<Void, Never>?
    @ObservationIgnored private let thaw: Thaw

    /// True while the menu or the window can be seen. Then the list stays current whichever app is in front.
    @ObservationIgnored var onScreen: () -> Bool = { false }
    @ObservationIgnored var showWindow: (Pane) -> Void = { _ in }
    @ObservationIgnored var closeMenu: () -> Void = {}
    /// Something the person asked for has finished.
    @ObservationIgnored var onAnswer: () -> Void = {}

    var pane: Pane = .overview
    private var searchSession: UUID?
    var finding: Bool {
        get { searchSession != nil }
        set { if newValue != finding { searchSession = newValue ? UUID() : nil } }
    }
    @ObservationIgnored private var pickOrigin: PickOrigin?
    var firstPick: String? {
        guard let origin = pickOrigin, organizer.space?.key == origin.window,
              let draft = organizer.draft, draft.picking,
              draft.sections.first?.tabs.contains(where: {
                  $0.id == origin.id && $0.identity == origin.identity && $0.site == origin.site
              }) == true else { return nil }
        return origin.id
    }
    var login = false
    var needsApproval = false
    var loginError: String?
    var connected = false
    var missing: Missing?
    /// Something the person started is running, so the menu bar icon may show it.
    private(set) var byHand = false
    private(set) var away = false
    private(set) var now = Date()
    private(set) var copied = false
    private(set) var thawNote: String?
    private(set) var completion: String?

    /// Only the regular app creates a live browser, settings store and model catalog.
    convenience init(probe: ActivityProbe) {
        self.init(organizer: Organizer(), demonstration: false, probe: probe, tools: Executables.installed,
                  catalog: { await Codex().models() }, apple: { AppleIntelligence.state }, events: ArdiaEvents())
    }

    /// A sample must provide its own environment. Omitting a model catalog
    /// or a readiness check must never make the demo query a real account.
    init(organizer: Organizer, demonstration: Bool, thaw: Thaw = Thaw(),
         probe: any Surroundings, tools: @escaping () -> Executables,
         catalog: @escaping () async -> [Model] = { [] },
         apple: @escaping () -> AppleIntelligence.State = { .unsupported }, events: ArdiaEvents? = nil) {
        self.updates = AppUpdates(enabled: !demonstration)
        self.organizer = organizer
        self.demonstration = demonstration
        self.thaw = thaw
        self.probe = probe
        self.tools = tools
        self.catalog = catalog
        self.apple = apple
        self.events = demonstration ? nil : events
        self.events?.onChange = { [weak self] in self?.scheduleEventRead() }
        organizer.didGroup = { [weak self] message in self?.showCompletion(message) }
        findTools()
    }

    // MARK: Status

    var status: Status {
        let settings = organizer.settings
        var value = Status(Status.Facts(phase: organizer.phase, trouble: organizer.trouble, missing: missing, connected: connected,
                                   enabled: settings.enabled, canOrganize: organizer.canOrganize, away: away,
                                   elsewhere: organizer.elsewhere, pending: organizer.pending, moving: organizer.waitingToMove,
                                   allBusy: organizer.allBusy, othersBusy: organizer.othersBusy, asking: organizer.asking,
                                   asked: organizer.turn.short, first: settings.method == .chatGPT ? settings.first.short : settings.method.rawValue,
                                   activeRules: settings.method == .rules ? settings.siteRules.count(where: \.enabled) : nil,
                                   helper: organizer.helper?.short,
                                   several: settings.models.count > 1, upcoming: organizer.upcoming?.at, now: now))
        if let until = settings.resumeAt, value.actions.contains(.resume) {
            let time = until.formatted(date: Calendar.current.isDate(until, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
            value.detail = "Resumes at \(time)."
        }
        return value
    }
    var canFind: Bool { !byHand && connected && !finding && missing != .ardia && organizer.space != nil && organizer.draft == nil }
    var canPick: Bool { canFind && organizer.canOrganize }
    var canOrganize: Bool { obstacle == nil }
    /// Why the button is off.
    var obstacle: String? {
        if finding { return "Finish finding a tab first." }
        if missing != nil { return "Tabfold can’t run yet." }
        if !connected { return "Open Ardia first." }
        // The first moments of a request go into reading the sidebar. A second click must not become a second request.
        if byHand { return "Tabfold is already working." }
        return organizer.obstacle
    }
    /// The line near the button: the answer to the last request, or why the button is off.
    var hint: String? {
        guard !byHand, !organizer.phase.working else { return nil }
        // The status may have part of the answer already.
        let news = note?.replacing(status.detail, with: "").trimmingCharacters(in: .whitespaces)
        if let news, !news.isEmpty { return news }
        // The status names a problem or a missing window itself. A pause, lost settings or a problem with a model say nothing about the button.
        guard connected, missing == nil, organizer.trouble.map({ $0.kind == .model || $0.kind == .lost }) ?? true,
              ![.waiting, .connecting].contains(organizer.phase) else { return nil }
        return organizer.obstacle
    }
    /// While Ardia is silent, the status already says why nothing came of a request.
    private var note: String? { organizer.trouble?.kind == .ardia ? nil : organizer.note }
    var canUndo: Bool { connected && missing != .ardia && !byHand && !finding && organizer.draft == nil && organizer.canUndo }

    /// The grouping behind ⌘Z and the right-click menu. The way back of one in a closed window is only in the activity list.
    var undoTitle: String { organizer.latest.map { "Undo Grouping of \($0.count) Tab\($0.count == 1 ? "" : "s")" } ?? "Undo Last Grouping" }
    var canUndoLatest: Bool { canUndo && organizer.latest != nil }

    /// What came of the last request, in words, for someone who can't see the icon change.
    var answer: String {
        let status = status
        return outcome ?? ["\(status.headline). \(status.detail)", hint].compactMap { $0 }.joined(separator: " ")
    }
    /// The grouping and what it left open, if anything came of the last request.
    private var outcome: String? {
        let rest = [note, promise].compactMap { $0 }.joined(separator: " ")
        guard let result, !rest.hasPrefix(result) else { return rest.isEmpty ? nil : rest }
        return rest.isEmpty ? result : result + ". " + rest
    }
    /// What the person asked for and is still to come, in the words of the status.
    private var promise: String? {
        guard organizer.owesMoves, organizer.waitingToMove > 0 else { return nil }
        let status = status
        return "\(status.headline). \(status.detail)"
    }
    /// The grouping that just finished. Trying out the smile isn't one.
    private var result: String? { completion == Self.preview ? nil : completion }
    /// The dog's smile says that a grouping is done. Anything else needs words, unless they're on screen already.
    var answerNeedsMenu: Bool { (result == nil || (note != nil && note != result) || promise != nil) && !onScreen() }
    /// One line for the panes that don't show the status: a request at work, a problem, or the latest answer.
    var news: News? {
        let status = status
        if status.tone == .warning || (byHand && status.tone == .busy) { return News(text: status.headline, tone: status.tone) }
        if byHand { return nil }
        return outcome.map { News(text: $0, tone: result == nil && promise == nil ? .quiet : .active) }
    }
    struct News: Equatable { let text: String, tone: Status.Tone }

    /// The line at the bottom of the sidebar.
    var connection: (words: String, tone: Status.Tone) {
        if !connected { return ("Ardia closed", .quiet) }
        if missing == .ardia || organizer.trouble?.kind == .ardia { return ("Ardia not answering", .warning) }
        return organizer.phase == .connecting ? ("Connecting to Ardia", .quiet) : ("Ardia connected", .active)
    }
    /// An answer has been read once its menu or window closes.
    func forgetNote() { if !byHand { organizer.clearNote() } }

    /// The latest grouping while it's still news. Within twelve hours, a time of day can't be mistaken for another day.
    var recent: Outcome? { organizer.latest.flatMap { now.timeIntervalSince($0.when) < 43200 ? $0 : nil } }
    func title(of outcome: Outcome) -> String {
        "Grouped \(counted(outcome.count, "tab")) at \(outcome.when.formatted(date: .omitted, time: .shortened))"
    }
    /// The group names from the activity list, for a grouping that happened in another window.
    func names(of outcome: Outcome) -> String? {
        let names = organizer.memory.history.first { $0.id == outcome.entry }?.groups ?? []
        return names.isEmpty ? nil : names.joined(separator: ", ") + (connected ? ", elsewhere in Ardia" : "")
    }
    /// While a private or small window has the focus, the list still shows the regular one behind it.
    var windowTitle: String { organizer.elsewhere ? "Last regular window" : "Current window" }
    var requestsToday: Int { organizer.memory.attempts.count { Calendar.current.isDate($0, inSameDayAs: now) } }

    var menuIcon: Glyph {
        if completion != nil { return .complete }
        if byHand && organizer.phase.working { return .working }
        if missing != nil || (organizer.trouble != nil && !organizer.phase.working) { return .attention }
        return organizer.settings.enabled ? .brand : .paused
    }
    /// The status item: its picture and what VoiceOver says about it.
    struct Look: Equatable { let icon: Glyph, words: String }
    var look: Look { Look(icon: menuIcon, words: "Tabfold, " + (completion ?? status.headline)) }

    private func findTools() {
        let installed = tools()
        // Without Codex, Apple Intelligence can still do the work.
        let settings = organizer.settings
        let alone = settings.method != .chatGPT || (settings.usesAppleIntelligence && apple() == .ready)
        let found: Missing? = installed.ardia == nil ? .ardia : alone ? nil : installed.codex == nil ? .codex : installed.schema == nil ? .schema : nil
        if missing != found { missing = found }
    }

    // MARK: Models

    /// The models Codex has on offer. Empty until the settings have been open once.
    private var offered: [Model] = []
    /// What the person can pick from. Their own picks are always there, even if Codex can't be asked or no longer has them.
    var choices: [Model] {
        let settings = organizer.settings, known = offered.isEmpty ? [.luna] : offered
        return known + [settings.first, settings.second].compactMap { $0 }.filter { !known.contains($0) }
    }
    func findModels() async {
        guard organizer.settings.method == .chatGPT else { return }
        let found = await catalog()
        if !found.isEmpty { offered = found }
    }
    /// Whether macOS can help out, and what to do if not.
    var appleNote: (words: String, works: Bool) {
        switch apple() {
        case .ready: ("It runs on this Mac and costs nothing, but it finds fewer groups.", true)
        case .off: ("Turn on Apple Intelligence in System Settings first.", true)
        case .preparing: ("macOS is still getting it ready.", true)
        case .unsupported: ("This Mac can’t run Apple Intelligence.", false)
        }
    }
    /// What went wrong when this model was last asked.
    func setback(of model: Model?) -> String? {
        model.flatMap { organizer.setbacks[$0] }.map { "At \($0.when.formatted(date: .omitted, time: .shortened)): \($0.message)" }
    }

    // MARK: Menu bar icon

    /// Change the actual status item image once, then restore the current
    /// one. A second completion extends the same interval.
    func showCompletion(_ message: String = Runtime.preview, for duration: Duration = .seconds(Runtime.smile),
                       interactive: Bool = false) {
        resetIcon?.cancel()
        let deadline = ContinuousClock.now.advanced(by: duration)
        completion = message
        if useThaw && !demonstration {
            revealTask?.cancel()
            thawNote = nil
            revealTask = Task { [weak self, thaw] in
                guard !Task.isCancelled else { return }
                let note = await thaw.reveal(interactive)
                guard !Task.isCancelled else { return }
                self?.thawNote = note
            }
        }
        resetIcon = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.completion = nil
        }
    }
    static let preview = "Icon preview"
    /// Seconds.
    static let smile = 20

    private func clearCompletion() {
        resetIcon?.cancel()
        revealTask?.cancel()
        resetIcon = nil
        completion = nil
    }

    var useThaw: Bool { organizer.settings.revealInThaw == true }
    var showThawSetting: Bool { demonstration || useThaw || thaw.installed() }

    func setThaw(_ enabled: Bool) {
        guard enabled != useThaw else { return }
        edit { $0.revealInThaw = enabled }
        revealTask?.cancel()
        thawNote = nil
        if enabled && useThaw { showCompletion(interactive: true) }
    }

    // MARK: Following Ardia

    private var cadence: BrowserCadence {
        BrowserCadence(saver: organizer.settings.batterySaver,
                       lowPower: events != nil && ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func monitor(_ presence: Presence) {
        guard let events else { return }
        guard !quitting, connected, presence.awake, presence.frontmost, probe.attended,
              missing == nil, organizer.settings.enabled || organizer.owesMoves else {
            events.stop()
            eventWake?.cancel()
            eventWake = nil
            browserChanged = false
            return
        }
        let listening = events.listening
        events.follow(tools().ardia)
        // A new stream has no replay for changes made in the meantime.
        if !listening && events.listening { browserChanged = true }
    }

    /// A fixed window bounds the number of reads without starving an active
    /// browser. If a preview or a move gets in the way, the timer retries.
    private func scheduleEventRead() {
        guard !quitting, eventWake == nil else { return }
        let policy = cadence
        let elapsed = ProcessInfo.processInfo.systemUptime - previousScan
        let delay = max(policy.coalesce, policy.minimum - elapsed)
        eventWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            eventWake = nil
            browserChanged = true
            tick()
        }
    }

    func start() {
        updates.isIdle = { [weak self] in
            guard let self else { return false }
            return !quitting && task == nil && asked.isEmpty && !organizer.hasPendingChanges &&
                !writing && draft == nil && !finding && !onScreen()
        }
        updates.start()
        probe.start()
        probe.onInterrupt = { [weak self] in
            guard let self, self.interruptible, !self.organizer.phase.moving else { return }
            self.task?.cancel()
        }
        probe.onChange = { [weak self] in self?.follow() }
        readLogin()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 2
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    /// Notes who is where without reading any tabs. Returns true while the person is busy in Ardia.
    @discardableResult
    private func follow() -> Bool {
        let presence = probe.sample()
        let wasConnected = connected
        connected = probe.running
        away = !presence.frontmost
        monitor(presence)
        if !connected || !presence.awake {
            navigation?.cancel()
            dismissChoices()
        }
        if !connected { organizer.park(.waiting) }
        else if !wasConnected { read() }
        else if !presence.engaged { organizer.park(presence.frontmost ? .idle : .background) }
        now = Date()
        return presence.engaged
    }

    func tick() {
        guard !quitting else { return }
        organizer.updateTimers()
        findTools()
        let engaged = follow()
        guard task == nil, organizer.draft == nil, !finding else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let policy = cadence
        // A pause stops what is automatic. A plan the person asked for still gets its turn.
        if engaged, connected, missing == nil, organizer.settings.enabled || organizer.owesMoves {
            let listening = events?.listening == true
            let interval = policy.periodic(listening: listening, measuringFocus: organizer.settings.focus,
                waiting: listening && (organizer.owesMoves || organizer.waitingToMove > 0 ||
                    (organizer.upcoming?.at ?? .distantFuture) <= now))
            guard uptime - previousScan >= (browserChanged ? policy.minimum : interval) else { return }
            previousScan = uptime
            browserChanged = false
            begin(interruptible: true) { runtime in await runtime.organizer.check(.automatic) { runtime.probe.sample() } }
        } else if engaged, connected, missing != .ardia, organizer.hasCustomProfiles,
                  organizer.settings.enabled, uptime - previousScan >= policy.periodic(listening: false, measuringFocus: false, waiting: false) {
            // A profile that needs Codex must not obscure a switch to local grouping.
            previousScan = uptime
            read()
        } else if probe.attended {
            if onScreen() {
                guard uptime - previousDisplay >= policy.visible else { return }
                previousDisplay = uptime
                read()
            }
            // The warning in the menu bar has to go once its reason does, even during a pause or without Ardia.
            else if organizer.trouble != nil, uptime - previousScan >= 60 {
                previousScan = uptime
                read()
            }
        }
    }

    /// Reads the tabs for display. This never starts a request to a model.
    func refresh() {
        guard !quitting else { return }
        readLogin()
        findTools()
        follow()
        read()
    }

    private func read() {
        guard task == nil, organizer.draft == nil, !finding else { return }
        if connected && missing != .ardia { begin { runtime in await runtime.organizer.check(.refresh) { runtime.probe.sample() } } }
        else if organizer.trouble != nil { begin { runtime in await runtime.organizer.recheck() } }
    }

    /// Reads the tabs for something that can't change once it's open. Nobody notices a wait this short.
    func catchUp(within limit: Duration = .milliseconds(300)) async {
        refresh()
        let deadline = ContinuousClock.now + limit
        while task != nil, !organizer.phase.working, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func begin(byHand: Bool = false, interruptible: Bool = false, _ work: @escaping @MainActor (Runtime) async -> Void) {
        guard !quitting else { return }
        self.byHand = byHand
        self.interruptible = interruptible
        task = Task { [weak self] in
            guard let self else { return }
            let profile = organizer.space?.profile
            await work(self)
            if profile != organizer.space?.profile { findTools() }
            self.connected = probe.running
            self.away = !probe.frontmost
            self.byHand = false
            self.interruptible = false
            self.choosing = false
            self.task = nil
            self.now = Date()
            guard !quitting else { return }
            saveWishes()
            if byHand, !Task.isCancelled, organizer.draft == nil { onAnswer() }
            while task == nil, !asked.isEmpty {
                switch asked.removeFirst() {
                case .organize: organize()
                case .choose(let action, let origin): choose(action, origin: origin)
                case .undo(let entry): undo(entry)
                }
            }
        }
        if byHand { now = Date() }
    }

    /// An open right-click menu can't change, so an automatic run may have started since its buttons were drawn.
    private var overtaken: Bool { !byHand && organizer.phase.working }

    /// Puts a request in line if something is still running. An automatic look that hasn't asked anyone yet makes way.
    private func queue(_ request: Request) -> Bool {
        guard !quitting else { return true }
        guard task != nil else { return false }
        if !asked.contains(request) { asked.append(request) }
        if interruptible && !organizer.phase.working { task?.cancel() }
        return true
    }

    // MARK: What the person can do

    func organize() {
        saveWishes()
        guard canOrganize || overtaken, !queue(.organize) else { return }
        clearCompletion()
        begin(byHand: true) { runtime in await runtime.organizer.check(.manual) { runtime.probe.sample() } }
    }

    func choose(_ action: GroupingAction, startingWith id: String? = nil, in shown: Space? = nil) {
        choose(action, origin: PickOrigin(id, in: shown ?? organizer.space))
    }

    private func choose(_ action: GroupingAction, origin: PickOrigin?) {
        saveWishes()
        guard (action == .pick ? canPick : canOrganize), !queue(.choose(action, origin)) else { return }
        pickOrigin = origin
        choosing = true
        clearCompletion()
        begin(byHand: true) { runtime in
            await runtime.organizer.check(.manual, action: action) { runtime.probe.sample() }
            if runtime.organizer.draft != nil {
                if runtime.choosing && !Task.isCancelled && runtime.probe.running && runtime.probe.sample().awake {
                    runtime.open(.overview)
                } else { runtime.organizer.cancelDraft() }
            }
        }
    }

    func apply(_ selection: GroupingDraft.Selection) {
        guard task == nil, organizer.draft?.id == selection.draftID else { return }
        begin(byHand: true) { runtime in
            await runtime.organizer.apply(selection) { runtime.probe.sample() }
        }
    }

    func windowWillClose() {
        dismissChoices()
        saveWishes()
    }

    /// Closing a window also dismisses a sheet that is still waiting for
    /// the browser or the model. Organize Now and confirmed moves may finish.
    private func dismissChoices() {
        finding = false
        asked.removeAll { if case .choose = $0 { return true }; return false }
        if choosing {
            choosing = false
            if !organizer.phase.moving { task?.cancel() }
        }
        pickOrigin = nil
        organizer.cancelDraft()
    }

    func find() {
        guard canFind else { return }
        navigation?.cancel()
        finding = true
        open(.overview)
    }

    func switchTo(_ match: TabSearch.Match) async -> Bool {
        guard let session = searchSession, probe.running, probe.sample().awake else { return false }
        // Closing and reopening Find while Ardia is replying must not activate
        // a tab from the previous search, or dismiss the new one.
        let shown = await organizer.show(match) {
            guard self.searchSession == session, self.probe.running, self.probe.sample().awake else { return false }
            if !self.demonstration { NSApp?.yieldActivation(toApplicationWithBundleIdentifier: ActivityProbe.bundleID) }
            return true
        }
        // A sample browser never sends macOS an activation event. Read its
        // updated selection immediately instead of waiting for the next tick.
        if shown, demonstration, searchSession == session {
            await organizer.check(.refresh) { probe.sample() }
        }
        guard shown, searchSession == session else { return false }
        finding = false
        return true
    }

    func pause(until date: Date?) { edit { $0.pause(until: date) } }

    /// Undoes the grouping behind a line in the activity list, or the latest one.
    func undo(_ entry: UUID? = nil) {
        // The latest one is the one the person sees now, even if it's not their turn yet.
        let entry = entry ?? organizer.latest?.entry
        guard canUndo || (overtaken && organizer.latest != nil), !queue(.undo(entry)) else { return }
        clearCompletion()
        begin(byHand: true) { runtime in await runtime.organizer.undo(entry) { runtime.probe.sample() } }
    }

    func show(_ tab: Tab, in key: String) {
        navigation?.cancel()
        guard probe.running, probe.sample().awake, !finding else { return }
        closeMenu()
        navigation = Task { [weak self] in
            guard let self else { return }
            let shown = await organizer.show(tab, in: key) {
                guard self.probe.running, self.probe.sample().awake, !self.finding else { return false }
                if !self.demonstration { NSApp?.yieldActivation(toApplicationWithBundleIdentifier: ActivityProbe.bundleID) }
                return true
            }
            guard !Task.isCancelled, probe.running, probe.sample().awake else { return }
            if demonstration || !shown { await organizer.check(.refresh) { probe.sample() } }
        }
    }

    func openArdia() {
        guard !demonstration, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ActivityProbe.bundleID) else { return }
        closeMenu()
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: ActivityProbe.bundleID)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func act(on action: Status.Action) {
        switch action {
        case .openArdia: openArdia()
        case .resume: toggle()
        case .settings: open(.settings)
        case .showFile: showFile()
        case .startFresh:
            organizer.startFresh()
            refresh()
        case .getCodex:
            if !demonstration { NSWorkspace.shared.open(URL(string: "https://developers.openai.com/codex/cli/")!) }
        case .copyLogin:
            guard !demonstration else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("codex login", forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }

    func showFile() {
        guard !demonstration else { return }
        let file = LocalStore.standard.file
        let place = FileManager.default.fileExists(atPath: file.path) ? file : file.deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting([place])
    }

    func edit(_ change: (inout Settings) -> Void) {
        let old = organizer.settings
        // Only a change to what the model is told, or a pause, stops a request that is already on its way.
        if organizer.configure(change) { task?.cancel() }
        findTools()
        if old.excluded != organizer.settings.excluded { finding = false }
        if old.enabled != organizer.settings.enabled { clearCompletion() }
        if events != nil { monitor(probe.sample()) }
        now = Date()
    }

    /// Leaves a site alone from now on. False if that isn't the name of one, or if nothing can be saved at the moment.
    func skip(_ entry: String) -> Bool {
        var name = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        // Subdomains always count, so *.example.com means the same as example.com.
        if name.hasPrefix("*.") { name.removeFirst(2) }
        guard let site = Privacy.site(name.contains("://") ? name : "https://" + name) else { return false }
        edit {
            if !$0.excluded.contains(site) { $0.excluded.append(site); $0.excluded.sort() }
        }
        return organizer.settings.excluded.contains(site)
    }

    func toggle() { edit { $0.enabled.toggle() } }
    func open(_ target: Pane) { pane = target; showWindow(target) }

    // MARK: Wishes

    /// What the person types in the wishes field, exactly as it stands there, until it's saved.
    private var draft: String?
    private var wishesProfile: String?
    private var currentProfile: String? { organizer.hasProfileSettings ? organizer.space?.profile : nil }
    func separateSettings(_ enabled: Bool) {
        guard !organizer.busy else { return }
        saveWishes()
        organizer.useProfileSettings(enabled)
        findTools()
        refresh()
    }

    func merge(_ suggestion: GroupMerge) {
        guard task == nil, !finding, organizer.draft == nil else { return }
        begin(byHand: true) { runtime in
            await runtime.organizer.merge(suggestion) { runtime.probe.sample() }
        }
    }
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// True while the caret is in the field.
    @ObservationIgnored var writing = false { didSet { if !writing { saveWishes() } } }

    var wishes: String {
        get { wishesProfile == currentProfile ? draft ?? organizer.settings.preferences : organizer.settings.preferences }
        set {
            guard newValue != wishes else { return }
            wishesProfile = currentProfile
            draft = newValue
            saving?.cancel()
            saving = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.saveWishes()
            }
        }
    }
    /// Says so before the text gets too long, and what happens if it does.
    var wishesRoom: String? {
        let left = Settings.preferenceLimit - wishes.trimmingCharacters(in: .whitespacesAndNewlines).count
        if left < 0 { return "\(counted(-left, "character")) too long. \(organizer.settings.first.short) gets the first \(Settings.preferenceLimit)." }
        return left <= 30 ? "\(counted(left, "character")) left" : nil
    }

    /// A request on its way gets to finish with the old wishes. The new ones are saved right after it.
    func saveWishes() {
        saving?.cancel()
        guard let draft, !byHand, !organizer.phase.working else { return }
        store(draft)
    }

    private func store(_ draft: String) {
        guard currentProfile == wishesProfile else { self.draft = nil; return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        edit { $0.preferences = text }
        // The field shows what is saved again, unless that would take words away from the person.
        if !writing && organizer.settings.preferences == text { self.draft = nil }
    }

    // MARK: Login item

    func readLogin() {
        guard !demonstration else { return }
        let status = SMAppService.mainApp.status
        login = status == .enabled
        needsApproval = status == .requiresApproval
    }

    func setLogin(_ enabled: Bool) {
        guard !demonstration else { return }
        loginError = nil
        let service = SMAppService.mainApp
        do {
            if enabled && service.status != .enabled && service.status != .requiresApproval { try service.register() }
            else if !enabled && service.status == .enabled { try service.unregister() }
        } catch {
            let detail = error as NSError
            loginError = "Login item error \(detail.code). \(detail.localizedDescription)"
        }
        readLogin()
    }

    // MARK: Quitting

    /// Lets a move that has started run to its end, so its undo gets saved. Ardia normally needs well under a second.
    func settleBeforeQuitting(within limit: Duration = .seconds(12)) async {
        prepareToQuit()
        let deadline = ContinuousClock.now + limit
        while organizer.phase.moving, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func prepareToQuit() {
        updates.stop()
        quitting = true
        asked.removeAll()
        probe.onChange = nil
        probe.onInterrupt = nil
        timer?.invalidate()
        eventWake?.cancel()
        eventWake = nil
        events?.stop()
        navigation?.cancel()
        dismissChoices()
    }

    func stop() {
        prepareToQuit()
        clearCompletion()
        if !organizer.phase.moving {
            organizer.quit()
            task?.cancel()
        }
        // Quitting is the last chance to keep what was typed.
        saving?.cancel()
        if let draft { store(draft) }
    }
}

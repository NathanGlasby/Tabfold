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
    let demonstration: Bool
    @ObservationIgnored let probe: any Surroundings
    @ObservationIgnored private let tools: () -> Executables
    @ObservationIgnored private let catalog: () async -> [Model]
    @ObservationIgnored private let apple: () -> AppleIntelligence.State
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    private enum Request: Equatable { case organize, undo(UUID?) }
    /// What was pressed during one of the short reads. It goes next, in that order, instead of getting lost.
    @ObservationIgnored private var asked: [Request] = []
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

    /// A demonstration runs on a make-believe browser and leaves everything outside Tabfold alone.
    init(organizer: Organizer = Organizer(), demonstration: Bool = false, thaw: Thaw = Thaw(),
         probe: any Surroundings = ActivityProbe(), tools: @escaping () -> Executables = Executables.installed,
         catalog: @escaping () async -> [Model] = { await Codex().models() },
         apple: @escaping () -> AppleIntelligence.State = { AppleIntelligence.state }) {
        self.organizer = organizer
        self.demonstration = demonstration
        self.thaw = thaw
        self.probe = probe
        self.tools = tools
        self.catalog = catalog
        self.apple = apple
        organizer.didGroup = { [weak self] message in self?.showCompletion(message) }
        findTools()
    }

    // MARK: Status

    var status: Status {
        let settings = organizer.memory.settings
        return Status(Status.Facts(phase: organizer.phase, trouble: organizer.trouble, missing: missing, connected: connected,
                                   enabled: settings.enabled, canOrganize: organizer.canOrganize, away: away,
                                   elsewhere: organizer.elsewhere, pending: organizer.pending, moving: organizer.waitingToMove,
                                   allBusy: organizer.allBusy, othersBusy: organizer.othersBusy, asking: organizer.asking,
                                   asked: organizer.turn.short, first: settings.first.short, helper: organizer.helper?.short,
                                   several: settings.models.count > 1, upcoming: organizer.upcoming?.at, now: now))
    }
    var canOrganize: Bool { obstacle == nil }
    /// Why the button is off.
    var obstacle: String? {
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
    var canUndo: Bool { connected && missing != .ardia && !byHand && organizer.canUndo }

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
        return organizer.memory.settings.enabled ? .brand : .paused
    }
    /// The status item: its picture and what VoiceOver says about it.
    struct Look: Equatable { let icon: Glyph, words: String }
    var look: Look { Look(icon: menuIcon, words: "Tabfold, " + (completion ?? status.headline)) }

    private func findTools() {
        let installed = tools()
        // Without Codex, Apple Intelligence can still do the work.
        let alone = organizer.memory.settings.usesAppleIntelligence && apple() == .ready
        let found: Missing? = installed.ardia == nil ? .ardia : installed.codex == nil && !alone ? .codex : installed.schema == nil ? .schema : nil
        if missing != found { missing = found }
    }

    // MARK: Models

    /// The models Codex has on offer. Empty until the settings have been open once.
    private var offered: [Model] = []
    /// What the person can pick from. Their own picks are always there, even if Codex can't be asked or no longer has them.
    var choices: [Model] {
        let settings = organizer.memory.settings, known = offered.isEmpty ? [.luna] : offered
        return known + [settings.first, settings.second].compactMap { $0 }.filter { !known.contains($0) }
    }
    func findModels() async {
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

    var useThaw: Bool { organizer.memory.settings.revealInThaw == true }
    var showThawSetting: Bool { demonstration || useThaw || thaw.installed() }

    func setThaw(_ enabled: Bool) {
        guard enabled != useThaw else { return }
        edit { $0.revealInThaw = enabled }
        revealTask?.cancel()
        thawNote = nil
        if enabled && useThaw { showCompletion(interactive: true) }
    }

    // MARK: Following Ardia

    func start() {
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
        if !connected { organizer.park(.waiting) }
        else if !wasConnected { read() }
        else if !presence.engaged { organizer.park(presence.frontmost ? .idle : .background) }
        now = Date()
        return presence.engaged
    }

    func tick() {
        findTools()
        let engaged = follow()
        guard task == nil else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        // A pause stops what is automatic. A plan the person asked for still gets its turn.
        if engaged, connected, missing == nil, organizer.memory.settings.enabled || organizer.owesMoves {
            guard uptime - previousScan >= 15 else { return }
            previousScan = uptime
            begin(interruptible: true) { runtime in await runtime.organizer.check(.automatic) { runtime.probe.sample() } }
        } else if probe.attended {
            if onScreen() { read() }
            // The warning in the menu bar has to go once its reason does, even during a pause or without Ardia.
            else if organizer.trouble != nil, uptime - previousScan >= 60 {
                previousScan = uptime
                read()
            }
        }
    }

    /// Reads the tabs for display. This never starts a request to a model.
    func refresh() {
        readLogin()
        findTools()
        follow()
        read()
    }

    private func read() {
        guard task == nil else { return }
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
        self.byHand = byHand
        self.interruptible = interruptible
        task = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.connected = probe.running
            self.away = !probe.frontmost
            self.byHand = false
            self.interruptible = false
            self.task = nil
            self.now = Date()
            saveWishes()
            if byHand { onAnswer() }
            while task == nil, !asked.isEmpty {
                switch asked.removeFirst() {
                case .organize: organize()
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

    /// Undoes the grouping behind a line in the activity list, or the latest one.
    func undo(_ entry: UUID? = nil) {
        // The latest one is the one the person sees now, even if it's not their turn yet.
        let entry = entry ?? organizer.latest?.entry
        guard canUndo || (overtaken && organizer.latest != nil), !queue(.undo(entry)) else { return }
        clearCompletion()
        begin(byHand: true) { runtime in await runtime.organizer.undo(entry) { runtime.probe.sample() } }
    }

    func show(_ tab: Tab) {
        guard !demonstration else { return }
        closeMenu()
        // macOS only lets another app come forward if the one in front agrees.
        NSApp?.yieldActivation(toApplicationWithBundleIdentifier: ActivityProbe.bundleID)
        Task {
            if await !organizer.show(tab.id) { openArdia() }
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
        let enabled = organizer.memory.settings.enabled
        // Only a change to what the model is told, or a pause, stops a request that is already on its way.
        if organizer.configure(change) { task?.cancel() }
        findTools()
        if enabled != organizer.memory.settings.enabled { clearCompletion() }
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
        return organizer.memory.settings.excluded.contains(site)
    }

    func toggle() { edit { $0.enabled.toggle() } }
    func open(_ target: Pane) { pane = target; showWindow(target) }

    // MARK: Wishes

    /// What the person types in the wishes field, exactly as it stands there, until it's saved.
    private var draft: String?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// True while the caret is in the field.
    @ObservationIgnored var writing = false { didSet { if !writing { saveWishes() } } }

    var wishes: String {
        get { draft ?? organizer.memory.settings.preferences }
        set {
            guard newValue != wishes else { return }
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
        if left < 0 { return "\(counted(-left, "character")) too long. \(organizer.memory.settings.first.short) gets the first \(Settings.preferenceLimit)." }
        return left <= 30 ? "\(counted(left, "character")) left" : nil
    }

    /// A request on its way gets to finish with the old wishes. The new ones are saved right after it.
    func saveWishes() {
        saving?.cancel()
        guard let draft, !byHand, !organizer.phase.working else { return }
        store(draft)
    }

    private func store(_ draft: String) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        edit { $0.preferences = text }
        // The field shows what is saved again, unless that would take words away from the person.
        if !writing && organizer.memory.settings.preferences == text { self.draft = nil }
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
        let deadline = ContinuousClock.now + limit
        while organizer.phase.moving, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func stop() {
        timer?.invalidate()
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

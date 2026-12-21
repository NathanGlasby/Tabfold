import AppKit
import CoreGraphics
import ServiceManagement
import Observation
import TabfoldCore

@MainActor
final class ActivityProbe: NSObject {
    static let bundleID = "com.ardia.browser"
    private var activeSince = ProcessInfo.processInfo.systemUptime
    private var sleeping = false
    private var locked = false
    private var switched = false
    var onSuspend: (() -> Void)?
    var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }
    var frontmost: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspend(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resume(_:)), name: name, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(lockScreen), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(unlockScreen), name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func changed(_ notification: Notification) {
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
        }
        activeSince = ProcessInfo.processInfo.systemUptime
        if !frontmost { onSuspend?() }
    }
    @objc private func suspend(_ notification: Notification) {
        if notification.name == NSWorkspace.sessionDidResignActiveNotification { switched = true }
        else { sleeping = true }
        onSuspend?()
    }
    @objc private func resume(_ notification: Notification) {
        if notification.name == NSWorkspace.sessionDidBecomeActiveNotification { switched = false }
        else { sleeping = false }
        activeSince = ProcessInfo.processInfo.systemUptime
    }
    @objc private func lockScreen() { locked = true; onSuspend?() }
    @objc private func unlockScreen() { locked = false; activeSince = ProcessInfo.processInfo.systemUptime }

    /// Read seconds since input. No key codes, clicks, coordinates or text.
    func sample() -> Presence {
        let awake = !sleeping && !locked && !switched && CGDisplayIsAsleep(CGMainDisplayID()) == 0
        let active = frontmost
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let age = awake && active ? types.map {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
        }.min() ?? .infinity : .infinity
        return Presence(frontmost: active, awake: awake, inputAge: age,
                        sinceActivation: ProcessInfo.processInfo.systemUptime - activeSince)
    }
}


enum Pane: String, CaseIterable, Identifiable {
    case overview = "Overview", activity = "Activity", settings = "Settings", privacy = "Privacy"
    var id: String { rawValue }
    var icon: Glyph {
        switch self {
        case .overview: .stack
        case .activity: .clock
        case .settings: .settings
        case .privacy: .shield
        }
    }
}

@MainActor @Observable
final class Runtime {
    let organizer: Organizer
    @ObservationIgnored let probe = ActivityProbe()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private(set) var resetIcon: Task<Void, Never>?
    @ObservationIgnored private(set) var revealTask: Task<Void, Never>?
    @ObservationIgnored private let thaw: Thaw
    @ObservationIgnored private var automaticTask = false
    @ObservationIgnored private var previousScan = Date.distantPast
    @ObservationIgnored var showWindow: (Pane) -> Void = { _ in }
    @ObservationIgnored var onChange: () -> Void = {}
    var pane: Pane = .overview
    var login = false
    var needsApproval = false
    var loginError: String?
    var connected = false
    var missingTool: String?
    private(set) var thawNote: String?
    var useThaw: Bool { organizer.memory.settings.revealInThaw == true }
    var showThawSetting: Bool { demonstration || useThaw || thaw.installed() }
    private(set) var completion: String?
    var menuIcon: Glyph {
        if completion != nil { return .complete }
        return organizer.memory.settings.enabled ? .brand : .paused
    }
    let demonstration: Bool

    init(organizer: Organizer = Organizer(), demonstration: Bool = false, thaw: Thaw = Thaw()) {
        self.organizer = organizer
        self.demonstration = demonstration
        self.thaw = thaw
        organizer.didGroup = { [weak self] message in self?.showCheckmark(message) }
        if !demonstration {
            let installed = Executables.installed()
            if installed.ardia == nil { missingTool = "Install the Ardia CLI." }
            else if installed.codex == nil { missingTool = "Install the Codex CLI." }
            else if installed.schema == nil { missingTool = "Use the packaged Tabfold app." }
        }
    }

    /// Change the actual status item image once, then restore the current
    /// idle or paused image. A second completion extends the same interval.
    func showCheckmark(_ message: String = "Icon preview", for duration: Duration = .seconds(20),
                       interactive: Bool = false) {
        resetIcon?.cancel()
        let deadline = ContinuousClock.now.advanced(by: duration)
        completion = message
        onChange()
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
            guard !Task.isCancelled, let self else { return }
            self.completion = nil
            self.onChange()
        }
    }

    func setThaw(_ enabled: Bool) {
        guard enabled != useThaw else { return }
        edit { $0.revealInThaw = enabled }
        revealTask?.cancel()
        thawNote = nil
        if enabled && useThaw { showCheckmark(interactive: true) }
    }

    private func clearCheckmark() {
        resetIcon?.cancel()
        revealTask?.cancel()
        resetIcon = nil
        completion = nil
    }

    func start() {
        guard !demonstration else { return }
        probe.start()
        probe.onSuspend = { [weak self] in
            guard let self else { return }
            if self.automaticTask && self.organizer.phase != .applying { self.task?.cancel() }
            self.organizer.park(self.probe.running ? .background : .waiting)
            self.onChange()
        }
        readLogin()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 2
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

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

    func tick() {
        guard task == nil, missingTool == nil else { return }
        guard organizer.memory.settings.enabled else { organizer.park(.paused); return }
        let status = probe.sample()
        guard status.engaged else {
            connected = probe.running
            organizer.park(!connected ? .waiting : status.frontmost ? .idle : .background)
            onChange()
            return
        }
        guard Date().timeIntervalSince(previousScan) >= 15 else { return }
        previousScan = Date()
        perform(.automatic)
    }

    func refresh() {
        guard !demonstration else { return }
        readLogin()
        connected = probe.running
        if connected { perform(.refresh) }
        else { organizer.park(.waiting); onChange() }
    }

    func perform(_ mode: Mode) {
        guard !demonstration, task == nil else { return }
        guard probe.running else { connected = false; organizer.park(.waiting); return }
        automaticTask = mode == .automatic
        task = Task { [weak self] in
            guard let self else { return }
            await organizer.check(mode) { self.probe.sample() }
            connected = probe.running
            automaticTask = false
            task = nil
            onChange()
        }
    }

    func undo() {
        guard !demonstration, task == nil, organizer.canUndo else { return }
        clearCheckmark()
        onChange()
        task = Task { [weak self] in
            guard let self else { return }
            await organizer.undo { self.probe.sample() }
            task = nil
            onChange()
        }
    }

    func edit(_ change: (inout Settings) -> Void) {
        if organizer.phase == .thinking { task?.cancel() }
        let enabled = organizer.memory.settings.enabled
        organizer.configure(change)
        if enabled != organizer.memory.settings.enabled { clearCheckmark() }
        onChange()
    }

    func toggle() { edit { $0.enabled.toggle() } }
    func open(_ target: Pane) { pane = target; showWindow(target) }

    func stop() {
        timer?.invalidate()
        clearCheckmark()
        if organizer.phase != .applying && organizer.phase != .restoring { task?.cancel() }
    }
}

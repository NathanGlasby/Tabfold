import AppKit
import CoreGraphics
import TabfoldCore

/// Where the person is and what they're doing, as far as Tabfold needs to know.
@MainActor
protocol Surroundings: AnyObject {
    /// Ardia came, went or lost the front spot, or the Mac was locked or woke up.
    var onChange: (() -> Void)? { get set }
    /// The Mac is about to sleep or someone else takes over, so a request can't finish.
    var onInterrupt: (() -> Void)? { get set }
    var running: Bool { get }
    var frontmost: Bool { get }
    /// Somebody is at this Mac, whichever app they're in.
    var attended: Bool { get }
    func start()
    func sample() -> Presence
}

final class ActivityProbe: NSObject, Surroundings {
    static let bundleID = "com.ardia.browser"
    private var activeSince = ProcessInfo.processInfo.systemUptime
    private var sleeping = false
    private var locked = false
    private var switched = false
    /// The app the person used before they came to Tabfold.
    private(set) var previous: NSRunningApplication?
    var onChange: (() -> Void)?
    var onInterrupt: (() -> Void)?
    var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }
    var frontmost: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        previous = NSWorkspace.shared.frontmostApplication
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(cameOrWent(_:)), name: name, object: nil)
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

    @objc private func activated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app != .current { previous = app }
        activeSince = ProcessInfo.processInfo.systemUptime
        onChange?()
    }
    @objc private func cameOrWent(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == Self.bundleID else { return }
        activeSince = ProcessInfo.processInfo.systemUptime
        onChange?()
    }
    @objc private func suspend(_ notification: Notification) {
        if notification.name == NSWorkspace.sessionDidResignActiveNotification { switched = true }
        else { sleeping = true }
        // A dark screen alone doesn't stop the Mac, and an answer that arrives now can wait.
        if notification.name != NSWorkspace.screensDidSleepNotification { onInterrupt?() }
        onChange?()
    }
    @objc private func resume(_ notification: Notification) {
        if notification.name == NSWorkspace.sessionDidBecomeActiveNotification { switched = false }
        else { sleeping = false }
        activeSince = ProcessInfo.processInfo.systemUptime
        onChange?()
    }
    @objc func lockScreen() { locked = true; onChange?() }
    @objc func unlockScreen() { locked = false; activeSince = ProcessInfo.processInfo.systemUptime; onChange?() }

    private var awake: Bool { !sleeping && !locked && !switched && CGDisplayIsAsleep(CGMainDisplayID()) == 0 }

    /// What counts as using the Mac. A mouse also moves when somebody bumps into the table.
    static let input: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    /// Seconds since the last input. No key codes, clicks, coordinates or text.
    private var inputAge: TimeInterval {
        Self.input.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    var attended: Bool { awake && inputAge < 120 }

    func sample() -> Presence {
        let awake = awake, active = frontmost
        return Presence(frontmost: active, awake: awake, inputAge: awake && active ? inputAge : .infinity,
                        sinceActivation: ProcessInfo.processInfo.systemUptime - activeSince)
    }
}

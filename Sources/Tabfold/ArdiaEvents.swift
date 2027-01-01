import Foundation

/// The events command is an optional hint. The browser snapshot and readiness
/// check remain the only sources of tab data and permission to move something.
@MainActor
final class ArdiaEvents {
    static let arguments = [
        "events", "window.opened", "window.closed", "window.focused", "profile.switched",
        "tab.opened", "tab.closed", "tab.activated", "tab.navigated", "tab.moved",
        "media.started", "media.stopped", "split.created", "split.closed",
        "pin.added", "pin.removed", "--json"
    ]

    private var process: Process?
    private var pipe: Pipe?
    private var retryAfter: TimeInterval = 0
    private var backoff: TimeInterval = 30
    private let launch: (Process) throws -> Void
    var onChange: (() -> Void)?
    var listening: Bool { process?.isRunning == true }

    init(launch: @escaping (Process) throws -> Void = { try $0.run() }) {
        self.launch = launch
    }

    func follow(_ executable: URL?, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let executable else { stop(); return }
        if process?.executableURL != executable { stop() }
        guard process == nil, uptime >= retryAfter else { return }

        let child = Process()
        child.executableURL = executable
        child.arguments = Self.arguments
        child.currentDirectoryURL = URL(filePath: "/")
        let inherited = ProcessInfo.processInfo.environment
        var environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                           "LANG": "en_US.UTF-8", "NO_COLOR": "1"]
        for key in ["TMPDIR", "USER", "LOGNAME", "__CF_USER_TEXT_ENCODING"] {
            environment[key] = inherited[key]
        }
        child.environment = environment
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let output = Pipe()
        child.standardOutput = output

        // Never decode, log or retain event data. A burst may share one read.
        output.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            guard !handle.availableData.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in
                guard let self, let child, self.process === child else { return }
                self.backoff = 30
                self.onChange?()
            }
        }
        child.terminationHandler = { [weak self] child in
            Task { @MainActor in
                guard let self, self.process === child else { return }
                self.failed(at: ProcessInfo.processInfo.systemUptime)
            }
        }
        process = child
        pipe = output
        do { try launch(child) }
        catch { failed(at: uptime) }
    }

    private func failed(at uptime: TimeInterval) {
        stop()
        retryAfter = uptime + backoff
        backoff = min(600, backoff * 2)
    }

    func stop() {
        let old = process
        process = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        old?.terminationHandler = nil
        if let old, old.isRunning { old.terminate() }
    }

    isolated deinit { stop() }
}

/// Intervals in seconds. Keep a periodic check even with a live stream:
/// group renames don't emit a tab event, and a busy browser can drop events.
struct BrowserCadence {
    let conserving: Bool

    init(saver: Bool, lowPower: Bool) { conserving = saver || lowPower }

    var coalesce: TimeInterval { conserving ? 2.5 : 0.6 }
    var minimum: TimeInterval { conserving ? 10 : 3 }
    var visible: TimeInterval { conserving ? 25 : 0 }

    func periodic(listening: Bool, measuringFocus: Bool, waiting: Bool) -> TimeInterval {
        if !listening || waiting { return conserving ? 30 : 15 }
        // FocusSession counts only samples up to 50 seconds apart.
        if measuringFocus { return conserving ? 38 : 28 }
        return conserving ? 120 : 60
    }
}

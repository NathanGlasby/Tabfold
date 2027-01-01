import AppKit
import Observation
import Sparkle

@MainActor
protocol UpdateDriver: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var canCheckForUpdates: Bool { get }
    func start() throws
    func checkForUpdates()
}

extension SPUUpdater: UpdateDriver {}

/// Sparkle owns the schedule, preferences, verification, and installation.
/// Tabfold decides when an unattended restart won't interrupt browser work.
@MainActor @Observable
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    private static let releases = "https://github.com/NathanGlasby/Tabfold/releases/latest"
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var driver: (any UpdateDriver)?
    @ObservationIgnored private var pendingInstall: (() -> Void)?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored var isIdle: () -> Bool = { false }
    private let enabled: Bool
    private(set) var status = ""
    private(set) var busy = false
    private(set) var available = false
    private var optedIn = false

    var automatic: Bool {
        get { optedIn }
        set {
            guard let driver, available else { return }
            driver.automaticallyChecksForUpdates = newValue
            driver.automaticallyDownloadsUpdates = newValue
            syncPreference()
            if pendingInstall != nil {
                status = automatic ? "Tabfold will restart when idle." : "This update will install when you quit."
            }
        }
    }

    init(enabled: Bool = true) {
        self.enabled = enabled
        super.init()
    }

    static func trustedConfiguration(_ info: [String: Any]) -> Bool {
        guard info["CFBundleIdentifier"] as? String == "app.tabfold.macos",
              info["SUFeedURL"] as? String == releases + "/download/appcast.xml",
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32
        else { return false }
        return ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"]
            .allSatisfy { info[$0] as? Bool == true }
            && info["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false
            && info["SUEnableAutomaticChecks"] as? Bool == false
            && info["SUAutomaticallyUpdate"] as? Bool == false
    }

    func start() {
        guard enabled, driver == nil else { return }
        guard Self.trustedConfiguration(Bundle.main.infoDictionary ?? [:]) else {
            status = "Check GitHub for the latest version."
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        start(using: controller.updater)
    }

    func start(using driver: any UpdateDriver) {
        guard enabled, self.driver == nil else { return }
        do {
            try driver.start()
            self.driver = driver
            available = true
            syncPreference()
        } catch {
            status = "Couldn’t start the updater. Check GitHub for the latest version."
        }
    }

    private func syncPreference() {
        guard let driver else { return }
        optedIn = driver.automaticallyChecksForUpdates && driver.automaticallyDownloadsUpdates
    }

    func check() {
        guard enabled, !busy else { return }
        guard let driver else { reveal(); return }
        guard driver.canCheckForUpdates else { return }
        busy = true
        status = "Checking for updates…"
        driver.checkForUpdates()
    }

    func reveal() {
        guard enabled, let url = URL(string: Self.releases) else { return }
        NSWorkspace.shared.open(url)
    }

    func stop() {
        cancelPendingRestart()
        busy = false
        available = false
        driver = nil
        controller = nil
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        scheduleRestart(install)
    }

    func scheduleRestart(_ install: @escaping () -> Void) -> Bool {
        syncPreference()
        guard available, automatic, pendingInstall == nil else { return false }
        busy = true
        status = "Tabfold will restart when idle."
        pendingInstall = install
        // Return control to Sparkle before invoking its installation block.
        retry = Task { [weak self] in
            while !Task.isCancelled, self?.pendingInstall != nil {
                self?.restartIfIdle()
                if self?.pendingInstall == nil { break }
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
            }
        }
        return true
    }

    func restartIfIdle() {
        guard let install = pendingInstall, available, automatic, isIdle() else { return }
        cancelPendingRestart()
        status = "Installing the update…"
        install()
    }

    private func cancelPendingRestart() {
        retry?.cancel()
        retry = nil
        pendingInstall = nil
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        finish(error: error as NSError?)
    }

    func finish(error: NSError?) {
        cancelPendingRestart()
        busy = false
        syncPreference()
        guard let error else { status = ""; return }
        if error.domain == SUSparkleErrorDomain, error.code == SUError.noUpdateError.rawValue {
            status = "No update is available for this Mac."
        } else if error.domain == SUSparkleErrorDomain, error.code == SUError.installationCanceledError.rawValue {
            status = "Installation cancelled."
        } else {
            status = "Couldn’t update Tabfold. Try again later or check GitHub."
        }
    }
}

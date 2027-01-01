import Foundation
import Sparkle
import Testing
@testable import Tabfold

@MainActor @Suite("Signed app updates")
struct AppUpdatesTests {
    @MainActor private final class Driver: UpdateDriver {
        var automaticallyChecksForUpdates = false
        var automaticallyDownloadsUpdates = false
        var canCheckForUpdates = true
        var starts = 0, checks = 0
        var fail = false

        func start() throws {
            starts += 1
            if fail { throw CocoaError(.fileReadCorruptFile) }
        }

        func checkForUpdates() { checks += 1 }
    }

    @Test func onlyProductionBundlesWithSignedFeedsCanStart() {
        let info: [String: Any] = [
            "CFBundleIdentifier": "app.tabfold.macos",
            "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
            "SUFeedURL": "https://github.com/NathanGlasby/Tabfold/releases/latest/download/appcast.xml",
            "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
            "SURequireFeedBundleIdentifier": true, "SUAllowsKeyRotationBeforeExtraction": false,
            "SUEnableAutomaticChecks": false, "SUAutomaticallyUpdate": false
        ]
        #expect(AppUpdates.trustedConfiguration(info))
        for key in info.keys {
            var altered = info
            altered[key] = nil
            #expect(!AppUpdates.trustedConfiguration(altered))
        }
        for (key, value) in ["CFBundleIdentifier": "app.tabfold.macos.demo", "SUPublicEDKey": "invalid",
                             "SUFeedURL": "https://example.com/feed.xml"] {
            var altered = info
            altered[key] = value
            #expect(!AppUpdates.trustedConfiguration(altered))
        }
    }

    @Test func demoNeverStartsChecksOrRestarts() {
        let driver = Driver(), updates = AppUpdates(enabled: false)
        updates.start(using: driver)
        updates.automatic = true
        updates.check()
        #expect(!updates.available)
        #expect(!updates.automatic)
        #expect(driver.starts == 0 && driver.checks == 0)
        #expect(!updates.scheduleRestart({ Issue.record("Unexpected restart") }))
        updates.stop()
    }

    @Test func manualChecksAreIndependentOfAutomaticDownloads() {
        let driver = Driver(), updates = AppUpdates()
        updates.start(using: driver)
        updates.start(using: driver)
        #expect(driver.starts == 1 && driver.checks == 0)
        #expect(!updates.automatic)
        driver.canCheckForUpdates = false
        updates.check()
        #expect(driver.checks == 0)
        driver.canCheckForUpdates = true
        updates.check()
        updates.check()
        #expect(updates.busy && driver.checks == 1)
        #expect(!driver.automaticallyChecksForUpdates && !driver.automaticallyDownloadsUpdates)
        updates.finish(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        #expect(!updates.busy && updates.status.contains("No update"))
        updates.check()
        #expect(driver.checks == 2)
        updates.finish(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.signatureError.rawValue)))
        #expect(!updates.busy && updates.status.contains("Couldn’t"))
        updates.stop()
    }

    @Test func restartWaitsForIdleAndRechecksConsent() async {
        let driver = Driver(), updates = AppUpdates()
        updates.start(using: driver)
        var restarts = 0
        #expect(!updates.scheduleRestart({ restarts += 1 }))
        updates.automatic = true
        #expect(driver.automaticallyChecksForUpdates && driver.automaticallyDownloadsUpdates)
        #expect(updates.scheduleRestart({ restarts += 1 }))
        await Task.yield()
        updates.restartIfIdle()
        #expect(restarts == 0)
        updates.automatic = false
        updates.isIdle = { true }
        updates.restartIfIdle()
        #expect(restarts == 0)
        updates.automatic = true
        updates.restartIfIdle()
        updates.restartIfIdle()
        #expect(restarts == 1)
        updates.stop()
    }

    @Test func existingOptInIsRespectedAndStoppingCancelsQueuedRestart() {
        let driver = Driver(), updates = AppUpdates()
        driver.automaticallyChecksForUpdates = true
        driver.automaticallyDownloadsUpdates = true
        updates.start(using: driver)
        #expect(updates.automatic)
        #expect(updates.scheduleRestart({ Issue.record("Restarted after shutdown") }))
        updates.stop()
        updates.isIdle = { true }
        updates.restartIfIdle()
        #expect(driver.automaticallyChecksForUpdates && driver.automaticallyDownloadsUpdates)
    }

    @Test func startupFailureDoesNotArmAutomaticInstallation() {
        let driver = Driver(), updates = AppUpdates()
        driver.fail = true
        updates.start(using: driver)
        updates.automatic = true
        #expect(!updates.automatic && !updates.available && !updates.status.isEmpty)
        #expect(!driver.automaticallyChecksForUpdates && !driver.automaticallyDownloadsUpdates)
        updates.stop()
    }
}

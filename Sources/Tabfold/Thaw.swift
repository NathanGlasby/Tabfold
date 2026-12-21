import AppKit

/// Thaw owns the reveal duration. A one-shot request never holds an item
/// open and contains only Tabfold's bundle identifier.
@MainActor
struct Thaw {
    nonisolated static let bundleID = "com.stonerl.Thaw"
    nonisolated static let tabfoldID = "app.tabfold.macos"
    nonisolated static let request = URL(string: "thaw://reveal-item?bundle=" + tabfoldID)!

    var installed: @MainActor () -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
    var reveal: @MainActor (_ interactive: Bool) async -> String? = { interactive in
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.isFinishedLaunching && !$0.isTerminated }),
              let target = app.bundleURL else {
            return interactive ? "Open Thaw to try the reveal." : nil
        }

        // Only an explicit setup or test may initiate an authorization prompt.
        // Never write to Thaw's preferences. Thaw verifies the sender itself.
        let enabled = CFPreferencesCopyAppValue("SettingsURIEnabled" as CFString, bundleID as CFString) as? Bool
        guard enabled == true else { return "Enable Settings URI in Thaw, then click Test icon." }
        let allowed = CFPreferencesCopyAppValue("SettingsURIWhitelist" as CFString, bundleID as CFString) as? [String]
        guard interactive || allowed?.contains(tabfoldID) == true else {
            return "Click Test icon to request permission from Thaw."
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = false
        do {
            _ = try await NSWorkspace.shared.open([request], withApplicationAt: target, configuration: config)
            return nil
        } catch {
            return "Tabfold couldn’t reach Thaw. Open Thaw and try again."
        }
    }
}

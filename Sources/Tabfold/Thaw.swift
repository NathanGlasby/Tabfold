import AppKit

/// Thaw owns the reveal duration. A one-shot request never holds an item
/// open and contains only Tabfold's bundle identifier.
@MainActor
struct Thaw {
    nonisolated static let bundleID = "com.stonerl.Thaw"
    nonisolated static let tabfoldID = "app.tabfold.macos"
    nonisolated static let request = URL(string: "thaw://reveal-item?bundle=" + tabfoldID)!

    /// Why Thaw can't be asked yet. Only an explicit setup or test may bring up Thaw's own question.
    nonisolated static func refusal(enabled: Bool?, allowed: [String]?, interactive: Bool) -> String? {
        guard enabled == true else { return "Turn on Settings URI in Thaw, then click Test." }
        return interactive || allowed?.contains(tabfoldID) == true ? nil : "Click Test to ask Thaw for permission."
    }

    var installed: @MainActor () -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
    var reveal: @MainActor (_ interactive: Bool) async -> String? = { interactive in
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.isFinishedLaunching && !$0.isTerminated }),
              let target = app.bundleURL else {
            return interactive ? "Open Thaw to try the reveal." : nil
        }

        // Never write to Thaw's preferences. Thaw verifies the sender itself.
        let enabled = CFPreferencesCopyAppValue("SettingsURIEnabled" as CFString, bundleID as CFString) as? Bool
        let allowed = CFPreferencesCopyAppValue("SettingsURIWhitelist" as CFString, bundleID as CFString) as? [String]
        if let refusal = refusal(enabled: enabled, allowed: allowed, interactive: interactive) { return refusal }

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

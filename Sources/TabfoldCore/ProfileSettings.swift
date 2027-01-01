import Foundation

extension Settings {
    // Keep overrides with the settings so recovery preserves a local-only profile.
    // An override is always a leaf, never a copy of other profiles.
    func effective(for profile: String?) -> Settings {
        if let profile, let local = profiles?[Privacy.digest(profile)] {
            var result = local
            result.inheritShared(from: self)
            result.profiles = nil
            return result
        }
        var result = self
        result.profiles = nil
        return result
    }

    private mutating func inheritShared(from source: Settings) {
        enabled = source.enabled
        if let date = source.resumeAt { pause(until: date) }
        shareTitles = source.shareTitles
        excluded = source.excluded
        batterySaver = source.batterySaver
        revealInThaw = source.revealInThaw
    }

    mutating func save(_ value: Settings, for profile: String?) {
        if let profile, profiles?[Privacy.digest(profile)] != nil {
            inheritShared(from: value)
            profiles?[Privacy.digest(profile)] = value
        } else {
            let existing = profiles
            self = value
            profiles = existing
        }
    }
}

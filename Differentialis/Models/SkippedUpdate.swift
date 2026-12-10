import Foundation

/// Sparkle's own record of the update the user skipped, as Settings ▸ Updates shows and clears it.
///
/// The banner's **Skip** answers Sparkle's update session with `.skip`, so Sparkle writes these
/// keys itself (`SPUSkippedUpdate` in Sparkle) and honors them on scheduled checks. Sparkle clears
/// them at the start of every user-initiated check (**Check for Updates…**, **Check Now**). Sparkle keeps them in the host app's standard
/// defaults because the updater's host bundle is the main bundle. Sparkle has no public call to
/// read or clear a skip, so this reads and removes the same three keys `SPUSkippedUpdate` uses.
enum SkippedUpdate {
    /// Build skipped by a regular update (`SUSkippedMinorVersionKey`).
    static let minorVersionKey = "SUSkippedVersion"
    /// Minimum autoupdate version of a skipped major upgrade (`SUSkippedMajorVersionKey`).
    static let majorVersionKey = "SUSkippedMajorVersion"
    /// Build of a skipped major upgrade (`SUSkippedMajorSubreleaseVersionKey`).
    static let majorSubreleaseVersionKey = "SUSkippedMajorSubreleaseVersion"
    static let sparkleKeys = [minorVersionKey, majorVersionKey, majorSubreleaseVersionKey]

    /// The app's own key from 0.6.0 and earlier, which Sparkle never read. Moved into Sparkle's
    /// key once by `migrateLegacySkip(in:)`.
    static let legacyKey = "skippedUpdateBuild"
    /// Display version of the build that was skipped, so Settings can say "0.7.0" rather than the
    /// build number Sparkle stores. A label only: it never decides what is skipped.
    static let displayVersionKey = "skippedUpdateDisplayVersion"

    /// True when Sparkle has any skip recorded.
    static func isSkipping(in defaults: UserDefaults) -> Bool {
        sparkleKeys.contains { nonEmpty(defaults.string(forKey: $0)) != nil }
    }

    /// The skipped build (`CFBundleVersion`), or nil when nothing is skipped or only a major
    /// upgrade's minimum version is recorded. Sparkle never clears one kind of skip when it
    /// writes the other, so a regular skip (the common case) wins over a leftover major one.
    static func skippedBuild(in defaults: UserDefaults) -> String? {
        nonEmpty(defaults.string(forKey: minorVersionKey))
            ?? nonEmpty(defaults.string(forKey: majorSubreleaseVersionKey))
    }

    /// What Settings shows for the skipped update: its display version when the label still
    /// matches Sparkle's record, otherwise the build number. Nil when nothing is skipped.
    static func label(in defaults: UserDefaults) -> String? {
        guard isSkipping(in: defaults) else { return nil }
        guard let build = skippedBuild(in: defaults) else { return "a major upgrade" }
        if let stored = defaults.dictionary(forKey: displayVersionKey),
           stored["build"] as? String == build,
           let version = nonEmpty(stored["version"] as? String) {
            return version
        }
        return "build \(build)"
    }

    /// Remembers how to name `build` once Sparkle has recorded it as skipped.
    static func rememberDisplayVersion(_ version: String, forBuild build: String, in defaults: UserDefaults) {
        defaults.set(["build": build, "version": version], forKey: displayVersionKey)
    }

    /// Forgets the skip, so the next scheduled check offers that version again.
    static func clear(in defaults: UserDefaults) {
        for key in sparkleKeys + [legacyKey, displayVersionKey] { defaults.removeObject(forKey: key) }
    }

    /// Carries a skip made by 0.6.0 or earlier over to Sparkle's key, when that build is still
    /// newer than the app (`isNewer`) and Sparkle has no record of its own, and removes the old
    /// key either way.
    static func migrateLegacySkip(in defaults: UserDefaults, isNewer: (String) -> Bool) {
        guard let legacy = defaults.string(forKey: legacyKey) else { return }
        defaults.removeObject(forKey: legacyKey)
        guard let build = nonEmpty(legacy), isNewer(build), !isSkipping(in: defaults) else { return }
        defaults.set(build, forKey: minorVersionKey)
    }

    /// Forgets a skip the app has already updated past (Sparkle clears skips only on a manual
    /// check, so installing a later version from a scheduled offer leaves the old record), so
    /// Settings never reports a skip that no longer holds anything back.
    static func dropReachedSkip(in defaults: UserDefaults, isNewer: (String) -> Bool) {
        if let build = nonEmpty(defaults.string(forKey: minorVersionKey)), !isNewer(build) {
            defaults.removeObject(forKey: minorVersionKey)
        }
        if let build = nonEmpty(defaults.string(forKey: majorSubreleaseVersionKey)), !isNewer(build) {
            defaults.removeObject(forKey: majorSubreleaseVersionKey)
            defaults.removeObject(forKey: majorVersionKey)
        }
        if !isSkipping(in: defaults) { defaults.removeObject(forKey: displayVersionKey) }
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let string, !string.isEmpty else { return nil }
        return string
    }
}

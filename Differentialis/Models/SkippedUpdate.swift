import Foundation

/// Sparkle's own record of the update the user skipped, as Settings ▸ Updates shows and clears it.
///
/// The banner's **Skip** answers Sparkle's update session with `.skip`, so Sparkle writes these
/// keys itself (`SPUSkippedUpdate` in Sparkle) and honors them on scheduled checks while a manual
/// **Check for Updates…** still offers the version. Sparkle keeps them in the host app's standard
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

    /// The skipped build (`CFBundleVersion`), or nil when nothing is skipped.
    static func skippedBuild(in defaults: UserDefaults) -> String? {
        if let build = nonEmpty(defaults.string(forKey: majorSubreleaseVersionKey)) { return build }
        if let build = nonEmpty(defaults.string(forKey: minorVersionKey)) { return build }
        return nonEmpty(defaults.string(forKey: majorVersionKey))
    }

    /// What Settings shows for the skipped update: its display version when the label still
    /// matches Sparkle's record, otherwise the build number. Nil when nothing is skipped.
    static func label(in defaults: UserDefaults) -> String? {
        guard let build = skippedBuild(in: defaults) else { return nil }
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

    /// Carries a skip made by 0.6.0 or earlier over to Sparkle's key, unless Sparkle already has
    /// its own record, and removes the old key either way.
    static func migrateLegacySkip(in defaults: UserDefaults) {
        guard let legacy = defaults.string(forKey: legacyKey) else { return }
        defaults.removeObject(forKey: legacyKey)
        guard let build = nonEmpty(legacy), skippedBuild(in: defaults) == nil else { return }
        defaults.set(build, forKey: minorVersionKey)
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let string, !string.isEmpty else { return nil }
        return string
    }
}

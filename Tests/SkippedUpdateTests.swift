import Foundation
import Testing
@testable import Differentialis

/// `SkippedUpdate` reads and clears the keys Sparkle's own Skip writes (`SPUSkippedUpdate`).
@Suite("Skipped update state")
struct SkippedUpdateTests {
    /// A throwaway defaults domain, so the tests never touch the app's real skip.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "differentialis-skip-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func nothingSkipped() {
        withDefaults { defaults in
            #expect(SkippedUpdate.skippedBuild(in: defaults) == nil)
            #expect(SkippedUpdate.label(in: defaults) == nil)
        }
    }

    @Test func regularSkipIsLabelledWithItsDisplayVersion() {
        withDefaults { defaults in
            defaults.set("812", forKey: "SUSkippedVersion")
            #expect(SkippedUpdate.label(in: defaults) == "build 812")
            SkippedUpdate.rememberDisplayVersion("0.7.0", forBuild: "812", in: defaults)
            #expect(SkippedUpdate.label(in: defaults) == "0.7.0")
        }
    }

    @Test func staleDisplayVersionIsIgnored() {
        withDefaults { defaults in
            SkippedUpdate.rememberDisplayVersion("0.7.0", forBuild: "812", in: defaults)
            #expect(SkippedUpdate.label(in: defaults) == nil)
            defaults.set("900", forKey: "SUSkippedVersion")
            #expect(SkippedUpdate.label(in: defaults) == "build 900")
        }
    }

    @Test func majorUpgradeSkipNamesTheSubreleaseBuild() {
        withDefaults { defaults in
            defaults.set("700", forKey: "SUSkippedMajorVersion")
            defaults.set("950", forKey: "SUSkippedMajorSubreleaseVersion")
            #expect(SkippedUpdate.skippedBuild(in: defaults) == "950")
            // A later regular skip doesn't clear the major keys; it is the one to name.
            defaults.set("990", forKey: "SUSkippedVersion")
            #expect(SkippedUpdate.skippedBuild(in: defaults) == "990")
        }
    }

    @Test func majorVersionAloneIsNotCalledABuild() {
        withDefaults { defaults in
            defaults.set("700", forKey: "SUSkippedMajorVersion")
            #expect(SkippedUpdate.isSkipping(in: defaults))
            #expect(SkippedUpdate.skippedBuild(in: defaults) == nil)
            #expect(SkippedUpdate.label(in: defaults) == "a major upgrade")
        }
    }

    @Test func clearRemovesEverySkipKey() {
        withDefaults { defaults in
            for key in SkippedUpdate.sparkleKeys + [SkippedUpdate.legacyKey] { defaults.set("1", forKey: key) }
            SkippedUpdate.rememberDisplayVersion("0.7.0", forBuild: "1", in: defaults)
            SkippedUpdate.clear(in: defaults)
            for key in SkippedUpdate.sparkleKeys + [SkippedUpdate.legacyKey, SkippedUpdate.displayVersionKey] {
                #expect(defaults.object(forKey: key) == nil)
            }
        }
    }

    /// Builds are compared as integers here, like the release workflow's commit counts.
    private func newerThan(_ current: Int) -> (String) -> Bool { { (Int($0) ?? 0) > current } }

    @Test func legacySkipMovesIntoSparklesKey() {
        withDefaults { defaults in
            defaults.set("640", forKey: "skippedUpdateBuild")
            SkippedUpdate.migrateLegacySkip(in: defaults, isNewer: newerThan(600))
            #expect(defaults.string(forKey: "SUSkippedVersion") == "640")
            #expect(defaults.object(forKey: "skippedUpdateBuild") == nil)
        }
    }

    @Test func legacySkipTheAppAlreadyPassedIsDropped() {
        withDefaults { defaults in
            defaults.set("640", forKey: "skippedUpdateBuild")
            SkippedUpdate.migrateLegacySkip(in: defaults, isNewer: newerThan(700))
            #expect(defaults.object(forKey: "SUSkippedVersion") == nil)
            #expect(defaults.object(forKey: "skippedUpdateBuild") == nil)
        }
    }

    @Test func legacySkipNeverOverridesSparklesOwnRecord() {
        withDefaults { defaults in
            defaults.set("640", forKey: "skippedUpdateBuild")
            defaults.set("700", forKey: "SUSkippedVersion")
            SkippedUpdate.migrateLegacySkip(in: defaults, isNewer: newerThan(600))
            #expect(defaults.string(forKey: "SUSkippedVersion") == "700")
            #expect(defaults.object(forKey: "skippedUpdateBuild") == nil)
        }
    }

    @Test func skipTheAppUpdatedPastIsForgotten() {
        withDefaults { defaults in
            defaults.set("812", forKey: "SUSkippedVersion")
            SkippedUpdate.rememberDisplayVersion("0.7.0", forBuild: "812", in: defaults)
            SkippedUpdate.dropReachedSkip(in: defaults, isNewer: newerThan(800))
            #expect(SkippedUpdate.label(in: defaults) == "0.7.0")

            SkippedUpdate.dropReachedSkip(in: defaults, isNewer: newerThan(812))
            #expect(SkippedUpdate.label(in: defaults) == nil)
            #expect(defaults.object(forKey: SkippedUpdate.displayVersionKey) == nil)
        }
    }

    @Test func reachedMajorUpgradeSkipIsForgottenWithItsMinimumVersion() {
        withDefaults { defaults in
            defaults.set("700", forKey: "SUSkippedMajorVersion")
            defaults.set("950", forKey: "SUSkippedMajorSubreleaseVersion")
            SkippedUpdate.dropReachedSkip(in: defaults, isNewer: newerThan(960))
            #expect(!SkippedUpdate.isSkipping(in: defaults))
        }
    }
}


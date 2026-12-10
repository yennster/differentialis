import Foundation
import AppKit
import Observation
import Sparkle

extension AvailableUpdate {
    init(from item: SUAppcastItem) {
        self.init(
            version: item.displayVersionString,
            notes: item.itemDescription ?? "",
            format: NotesFormat(sparkleFormat: item.itemDescriptionFormat),
            releaseURL: Self.releaseURL(info: item.infoURL,
                                        fullReleaseNotes: item.fullReleaseNotesURL,
                                        releaseNotes: item.releaseNotesURL))
    }
}

/// Sparkle-backed updater that performs real in-app updates — download → EdDSA-verify →
/// swap the app bundle → relaunch — instead of opening the DMG in a browser.
///
/// Sparkle does the heavy lifting; we keep Differentialis's own Liquid Glass `UpdateBanner`
/// as the notification UI via Sparkle's "gentle reminders" (`SPUStandardUserDriverDelegate`).
/// When a scheduled check finds a newer version we suppress Sparkle's standard alert and
/// publish `available` to drive the banner; the banner's "Update" button hands control back
/// to Sparkle to download and install, and its "Skip" answers Sparkle's own update session
/// (see `BannerUserDriver`), so Sparkle records the skip and ends the session.
///
/// The `SPUStandardUserDriverDelegate` callbacks are declared `nonisolated` because the
/// protocol isn't main-actor isolated; Sparkle invokes them on the main thread, so each one
/// re-enters the main actor via `assumeIsolated` to touch our state safely.
/// `SPUUpdaterDelegate` is main-actor isolated already.
@MainActor
@Observable
final class SparkleUpdater: NSObject, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    /// Non-nil when a newer version is waiting; drives `UpdateBanner`.
    var available: AvailableUpdate?
    /// Mirrors Sparkle's `canCheckForUpdates`; drives "Check for Updates…" and Settings' Check Now.
    var canCheckForUpdates = false

    /// Settings ▸ Updates. Each mirrors the Sparkle property of the same name (kept in step by
    /// KVO) and writes through to it, so Sparkle persists the choice in its own defaults.
    var automaticallyChecksForUpdates = false {
        didSet {
            if updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            }
        }
    }
    var automaticallyDownloadsUpdates = false {
        didSet {
            if updater.automaticallyDownloadsUpdates != automaticallyDownloadsUpdates {
                updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
            }
        }
    }
    /// False when the app or the automatic-check setting rules out automatic downloads.
    var allowsAutomaticUpdates = false
    var lastUpdateCheckDate: Date?
    /// What Settings shows for the version the banner's Skip recorded, if any.
    private(set) var skippedVersionLabel: String?

    /// How many comparisons a `differentialis --wait` launcher is still blocked on. Set by
    /// `AppModel`; read when Sparkle is about to relaunch into an update.
    @ObservationIgnored var activeCommandLineWaits: @MainActor () -> Int = { 0 }

    @ObservationIgnored private var userDriver: BannerUserDriver!
    @ObservationIgnored private var sparkle: SPUUpdater!
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// The item Sparkle is currently offering, so "Skip" can label it in Settings.
    @ObservationIgnored private var pendingItem: SUAppcastItem?
    /// Sparkle's go-ahead to relaunch, held while `--wait` comparisons are still open.
    @ObservationIgnored private var postponedRelaunch: (() -> Void)?
    private let defaults = UserDefaults.standard

    /// True when the app is hosting the unit tests (`DifferentialisTests` runs inside the app).
    private static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    override init() {
        super.init()
        SkippedUpdate.migrateLegacySkip(in: defaults)
        // `SPUStandardUpdaterController` can't take a custom user driver, so this builds the same
        // pieces it would: the standard driver (subclassed only to hold Skip's reply) and an
        // updater over the main bundle. Under `xcodebuild test` the updater is left stopped so a
        // test run never checks the network for updates.
        userDriver = BannerUserDriver(hostBundle: .main, delegate: self)
        sparkle = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                             userDriver: userDriver, delegate: self)
        if !Self.isHostingTests {
            do { try sparkle.start() } catch { NSLog("Differentialis: Sparkle failed to start: \(error)") }
        }
        syncFromSparkle()
        // KVO handlers are Sendable closures, but `SPUUpdater` is main-thread-only, so Sparkle
        // posts these changes on the main thread — re-enter the main actor to apply them.
        let sync: @Sendable (SPUUpdater) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromSparkle() }
        }
        observations = [
            sparkle.observe(\.canCheckForUpdates, options: [.new]) { updater, _ in sync(updater) },
            sparkle.observe(\.automaticallyChecksForUpdates, options: [.new]) { updater, _ in sync(updater) },
            sparkle.observe(\.automaticallyDownloadsUpdates, options: [.new]) { updater, _ in sync(updater) },
            sparkle.observe(\.lastUpdateCheckDate, options: [.new]) { updater, _ in sync(updater) },
        ]
    }

    private var updater: SPUUpdater { sparkle }

    /// Copies Sparkle's state into the observable properties; each assignment is conditional so
    /// the write-through `didSet`s don't bounce back into Sparkle.
    private func syncFromSparkle() {
        if canCheckForUpdates != updater.canCheckForUpdates { canCheckForUpdates = updater.canCheckForUpdates }
        if automaticallyChecksForUpdates != updater.automaticallyChecksForUpdates {
            automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        }
        if automaticallyDownloadsUpdates != updater.automaticallyDownloadsUpdates {
            automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        }
        if allowsAutomaticUpdates != updater.allowsAutomaticUpdates {
            allowsAutomaticUpdates = updater.allowsAutomaticUpdates
        }
        if lastUpdateCheckDate != updater.lastUpdateCheckDate { lastUpdateCheckDate = updater.lastUpdateCheckDate }
        refreshSkippedVersion()
    }

    /// Re-reads Sparkle's skip record (Sparkle writes it after the session's reply is handled).
    func refreshSkippedVersion() {
        let label = SkippedUpdate.label(in: defaults)
        if skippedVersionLabel != label { skippedVersionLabel = label }
    }

    // MARK: - Commands

    /// Manual check (menu, Settings ▸ Check Now). Uses Sparkle's standard UI, including "you're
    /// up to date", and offers a skipped version too.
    func checkForUpdates() { updater.checkForUpdates() }

    /// Banner "Update": hide our banner and let Sparkle take over the download/install/relaunch.
    func installAvailable() {
        available = nil
        updater.checkForUpdates()
    }

    /// Banner "Notes".
    func openReleaseNotes() {
        guard let update = available else { return }
        NSWorkspace.shared.open(update.releaseURL)
    }

    /// Banner "Skip": answers Sparkle's session with `.skip`, so Sparkle records the version in
    /// its own skip state (honored by scheduled checks only) and ends the session.
    func skipAvailable() {
        if let item = pendingItem {
            SkippedUpdate.rememberDisplayVersion(item.displayVersionString, forBuild: item.versionString,
                                                 in: defaults)
        }
        available = nil
        userDriver.replyToPendingUpdate(.skip)
        refreshSkippedVersion()
    }

    /// Banner "Later": dismiss for now; the next scheduled check will offer it again.
    func dismissAvailable() { available = nil }

    /// Settings ▸ Clear Skipped Version: the next scheduled check offers that version again.
    func clearSkippedVersion() {
        SkippedUpdate.clear(in: defaults)
        refreshSkippedVersion()
    }

    // MARK: - SPUUpdaterDelegate (relaunch while `--wait` is open)

    /// Relaunching quits the app, which answers every waiting `differentialis --wait` launcher
    /// (`AppDelegate.applicationWillTerminate`), so git would move on mid-review. Ask first, and
    /// let the user hold the relaunch until those comparisons are closed.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let waiting = activeCommandLineWaits()
        guard waiting > 0 else { return false }
        postponedRelaunch = installHandler
        let version = item.displayVersionString
        // Return first so Sparkle isn't left inside this callback while the alert runs.
        Task { @MainActor [weak self] in self?.askBeforeRelaunching(waiting: waiting, version: version) }
        return true
    }

    private func askBeforeRelaunching(waiting: Int, version: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = waiting == 1
            ? "A command-line comparison is still open"
            : "\(waiting) command-line comparisons are still open"
        alert.informativeText = """
            Relaunching to install Differentialis \(version) closes \(waiting == 1 ? "it" : "them"), \
            and the waiting differentialis --wait (for example git difftool or git mergetool) \
            continues as if \(waiting == 1 ? "it was" : "they were") closed. An unsaved merge is \
            reported as unresolved.
            """
        alert.addButton(withTitle: "Relaunch When Closed")
        alert.addButton(withTitle: "Relaunch Now")
        if alert.runModal() == .alertSecondButtonReturn {
            resumePostponedRelaunch()
        } else {
            relaunchWhenWaitsFinish()
        }
    }

    /// Re-checks whenever the open comparisons change and relaunches once none is waiting.
    /// A launcher that exits on its own (Ctrl-C) is noticed at the next change.
    private func relaunchWhenWaitsFinish() {
        guard postponedRelaunch != nil else { return }
        guard activeCommandLineWaits() > 0 else { return resumePostponedRelaunch() }
        withObservationTracking {
            _ = activeCommandLineWaits()
        } onChange: { [weak self] in
            // `onChange` runs before the change is applied; look again once it has been.
            Task { @MainActor in self?.relaunchWhenWaitsFinish() }
        }
    }

    private func resumePostponedRelaunch() {
        guard let relaunch = postponedRelaunch else { return }
        postponedRelaunch = nil
        relaunch()
    }

    // MARK: - SPUStandardUserDriverDelegate (gentle reminders)

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Tell Sparkle not to show its own alert for scheduled updates — we use our banner.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        MainActor.assumeIsolated {
            pendingItem = update
            // When Sparkle is handling the UI itself (a user-initiated check), leave it alone.
            // A skipped version never gets here from a scheduled check: Sparkle filters it out.
            guard !handleShowingUpdate else { return }
            available = AvailableUpdate(from: update)
        }
    }

    /// The user engaged with the update elsewhere (e.g. Sparkle's UI took over) — clear our banner.
    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { available = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            available = nil
            pendingItem = nil
            // A skip from Sparkle's own alert is recorded by now too.
            refreshSkippedVersion()
        }
    }
}

/// Sparkle's standard user driver, holding the reply to the update it is offering so the
/// banner's Skip can answer the session the way Sparkle's own alert does. Everything else is the
/// standard driver's behavior.
@MainActor
private final class BannerUserDriver: SPUStandardUserDriver {
    /// Calls the wrapped reply at most once, whoever answers first (the banner or Sparkle's alert).
    private final class Reply {
        private var reply: ((SPUUserUpdateChoice) -> Void)?
        init(_ reply: @escaping (SPUUserUpdateChoice) -> Void) { self.reply = reply }
        func callAsFunction(_ choice: SPUUserUpdateChoice) {
            guard let reply else { return }
            self.reply = nil
            reply(choice)
        }
    }

    private var pendingReply: Reply?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let once = Reply(reply)
        pendingReply = once
        super.showUpdateFound(with: appcastItem, state: state) { choice in once(choice) }
    }

    override func dismissUpdateInstallation() {
        pendingReply = nil
        super.dismissUpdateInstallation()
    }

    /// Answers the update being offered; does nothing when no session is waiting on a reply.
    func replyToPendingUpdate(_ choice: SPUUserUpdateChoice) {
        guard let reply = pendingReply else { return }
        pendingReply = nil
        reply(choice)
    }
}

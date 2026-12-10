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
                syncFromSparkle()
            }
        }
    }
    var automaticallyDownloadsUpdates = false {
        didSet {
            if updater.automaticallyDownloadsUpdates != automaticallyDownloadsUpdates {
                updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
                // Sparkle ignores this when automatic updates aren't allowed; show what it kept.
                syncFromSparkle()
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
    @ObservationIgnored private var relaunchGate = RelaunchGate()
    @ObservationIgnored private var relaunchTimer: Timer?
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
        userDriver.confirmInstall = { [weak self] in self?.confirmInstallWithOpenWaits() ?? true }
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
            // Sparkle posts the checks change before it updates this, so watch it on its own.
            sparkle.observe(\.allowsAutomaticUpdates, options: [.new]) { updater, _ in sync(updater) },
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
    /// up to date". Sparkle clears a skipped version when a check is user-initiated.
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
        // Sparkle writes the skip asynchronously; `standardUserDriverWillFinishUpdateSession`
        // refreshes the Settings label once it has.
        userDriver.replyToPendingUpdate(.skip)
    }

    /// Banner "Later": ends Sparkle's session with `.dismiss`, so the next scheduled check offers
    /// the update again (a session left waiting would hold off further scheduled checks).
    func dismissAvailable() {
        available = nil
        userDriver.replyToPendingUpdate(.dismiss)
    }

    /// Settings ▸ Clear Skipped Version: the next scheduled check offers that version again.
    func clearSkippedVersion() {
        SkippedUpdate.clear(in: defaults)
        refreshSkippedVersion()
    }

    // MARK: - Installing while `--wait` is open

    /// Installing relaunches the app, and quitting answers every waiting `differentialis --wait`
    /// launcher (`AppDelegate.applicationWillTerminate`), so git would move on mid-review.
    /// Called when the user chooses Install in Sparkle's UI; false answers Sparkle with Dismiss,
    /// which keeps a downloaded update for later.
    private func confirmInstallWithOpenWaits() -> Bool {
        let waiting = activeCommandLineWaits()
        guard waiting > 0 else { return true }
        let alert = waitAlert(waiting: waiting, version: nil)
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: "Install and Relaunch")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The fallback for a comparison opened after Install was confirmed (while the update was
    /// downloading): ask again, and optionally hold the relaunch until those comparisons close.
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
        let alert = waitAlert(waiting: waiting, version: version)
        alert.addButton(withTitle: "Relaunch When Closed")
        alert.addButton(withTitle: "Relaunch Now")
        if alert.runModal() == .alertSecondButtonReturn {
            resumePostponedRelaunch()
        } else {
            relaunchGate = RelaunchGate()
            relaunchTimer?.invalidate()
            // Polled rather than observed: a launcher can exit on its own (Ctrl-C) without its
            // comparison closing, and git opens the next file's comparison only after the last
            // one closed, so the gate wants an idle stretch, not one moment with none open.
            relaunchTimer = Timer.scheduledTimer(withTimeInterval: RelaunchGate.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollPostponedRelaunch() }
            }
        }
    }

    private func pollPostponedRelaunch() {
        if relaunchGate.poll(waiting: activeCommandLineWaits()) { resumePostponedRelaunch() }
    }

    private func resumePostponedRelaunch() {
        relaunchTimer?.invalidate()
        relaunchTimer = nil
        guard let relaunch = postponedRelaunch else { return }
        postponedRelaunch = nil
        relaunch()
    }

    private func waitAlert(waiting: Int, version: String?) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = waiting == 1
            ? "A command-line comparison is still open"
            : "\(waiting) command-line comparisons are still open"
        let update = version.map { "Differentialis \($0)" } ?? "the update"
        alert.informativeText = """
            Installing \(update) relaunches the app and closes \(waiting == 1 ? "it" : "them"). \
            The waiting differentialis --wait (for example git difftool or git mergetool) then \
            continues as if \(waiting == 1 ? "it was" : "they were") closed, and an unsaved merge is \
            reported as unresolved.
            """
        return alert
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
    /// Asked when the user chooses Install; false turns the choice into Dismiss.
    var confirmInstall: @MainActor () -> Bool = { true }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let once = Reply(reply)
        pendingReply = once
        super.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            once(self?.confirmed(choice, informationOnly: appcastItem.isInformationOnlyUpdate) ?? choice)
        }
    }

    /// The "Ready to Install" window's Install and Relaunch.
    override func showReadyToInstallAndRelaunch(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.showReadyToInstallAndRelaunch { [weak self] choice in
            reply(self?.confirmed(choice, informationOnly: false) ?? choice)
        }
    }

    private func confirmed(_ choice: SPUUserUpdateChoice, informationOnly: Bool) -> SPUUserUpdateChoice {
        guard choice == .install, !informationOnly else { return choice }
        return confirmInstall() ? .install : .dismiss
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

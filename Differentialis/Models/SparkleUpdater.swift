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
/// to Sparkle to download and install, and its "Skip" and "Later" answer Sparkle's own update
/// session (see `BannerUserDriver`), so Sparkle records a skip itself and ends the session.
///
/// The `SPUStandardUserDriverDelegate` callbacks are declared `nonisolated` because the
/// protocol isn't main-actor isolated; Sparkle invokes them on the main thread, so each one
/// re-enters the main actor via `assumeIsolated` to touch our state safely.
@MainActor
@Observable
final class SparkleUpdater: NSObject, SPUStandardUserDriverDelegate {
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
    /// `AppModel`; read when the user chooses to install and relaunch.
    @ObservationIgnored var activeCommandLineWaits: @MainActor () -> Int = { 0 }

    @ObservationIgnored private var userDriver: BannerUserDriver!
    @ObservationIgnored private var sparkle: SPUUpdater!
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    private let defaults = UserDefaults.standard

    /// True when the app is hosting the unit tests (`DifferentialisTests` runs inside the app).
    private static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    override init() {
        super.init()
        SkippedUpdate.migrateLegacySkip(in: defaults, isNewer: Self.isNewerThanApp)
        SkippedUpdate.dropReachedSkip(in: defaults, isNewer: Self.isNewerThanApp)
        // `SPUStandardUpdaterController` can't take a custom user driver, so this builds the same
        // pieces it would: the standard driver (subclassed to hold the offered update's reply and
        // to check open `--wait` comparisons before a relaunch) and an updater over the main
        // bundle. Under `xcodebuild test` the updater is left stopped so a
        // test run never checks the network for updates.
        userDriver = BannerUserDriver(hostBundle: .main, delegate: self)
        userDriver.confirmRelaunch = { [weak self] version in
            self?.confirmRelaunchWithOpenWaits(version: version) ?? true
        }
        userDriver.didSkip = { [weak self] item in
            guard let self else { return }
            SkippedUpdate.rememberDisplayVersion(item.displayVersionString, forBuild: item.versionString,
                                                 in: self.defaults)
        }
        sparkle = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                             userDriver: userDriver, delegate: nil)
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

    /// Whether `build` (a `CFBundleVersion`) is newer than the running app, by Sparkle's rules.
    private static func isNewerThanApp(_ build: String) -> Bool {
        guard let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return true }
        return SUStandardVersionComparator().compareVersion(build, toVersion: current) == .orderedDescending
    }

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

    // MARK: - Relaunching while `--wait` is open

    /// Installing relaunches the app, and quitting answers every waiting `differentialis --wait`
    /// launcher (`AppDelegate.applicationWillTerminate`), so git would move on mid-review. Asked
    /// right before Sparkle relaunches (see `BannerUserDriver`); false answers Sparkle with
    /// Dismiss, which leaves the prepared update to install when the app quits.
    private func confirmRelaunchWithOpenWaits(version: String?) -> Bool {
        let waiting = activeCommandLineWaits()
        guard waiting > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = waiting == 1
            ? "A command-line comparison is still open"
            : "\(waiting) command-line comparisons are still open"
        let update = version.map { "Differentialis \($0)" } ?? "the update"
        alert.informativeText = """
            Installing \(update) now relaunches the app and closes \(waiting == 1 ? "it" : "them"), \
            and the waiting differentialis --wait (for example git difftool or git mergetool) \
            continues as if \(waiting == 1 ? "it was" : "they were") closed. With Not Now, the \
            update installs the next time you quit Differentialis.
            """
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: "Install and Relaunch")
        return alert.runModal() == .alertSecondButtonReturn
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
            // Sparkle has recorded a skip (from the banner or its own alert) by now.
            refreshSkippedVersion()
        }
    }
}

/// Sparkle's standard user driver, holding the reply to the update it is offering so the banner's
/// Skip and Later can answer the session the way Sparkle's own alert does, and checking open
/// `--wait` comparisons before an Install that relaunches right away. Everything else is the
/// standard driver's behavior.
///
/// Sparkle relaunches only from two replies: Install on an update that is already installing
/// (`showUpdateFound` at the `.installing` stage) and Install and Relaunch in the Ready to Install
/// window. Install at an earlier stage only downloads, and the Ready window follows, so the
/// question is asked once, just before the relaunch.
@MainActor
private final class BannerUserDriver: SPUStandardUserDriver {
    /// Calls the wrapped reply at most once, whoever answers first (the banner or Sparkle's alert),
    /// and never after the session it belongs to has ended.
    private final class Reply {
        private var reply: ((SPUUserUpdateChoice) -> Void)?
        init(_ reply: @escaping (SPUUserUpdateChoice) -> Void) { self.reply = reply }
        func callAsFunction(_ choice: SPUUserUpdateChoice) {
            guard let reply else { return }
            self.reply = nil
            reply(choice)
        }
        func cancel() { reply = nil }
        var isPending: Bool { reply != nil }
    }

    private var pendingReply: Reply?
    /// The offered update's reply as the banner should send it: through `answer`, like the alert.
    private var pendingAnswer: ((SPUUserUpdateChoice) -> Void)?
    private var readyReply: Reply?
    /// Asked before a relaunching Install, with the version when known; false turns it into Dismiss.
    var confirmRelaunch: @MainActor (String?) -> Bool = { _ in true }
    /// Called when the session is answered with Skip, from the banner or Sparkle's alert.
    var didSkip: @MainActor (SUAppcastItem) -> Void = { _ in }
    private var offeredVersion: String?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let once = Reply(reply)
        pendingReply = once
        offeredVersion = appcastItem.displayVersionString
        let relaunches = state.stage == .installing && !appcastItem.isInformationOnlyUpdate
        let answered: (SPUUserUpdateChoice) -> Void = { [weak self] choice in
            // A late second answer mustn't ask about `--wait` or label a skip that is dropped.
            guard once.isPending else { return }
            once(self?.answer(choice, for: appcastItem, relaunches: relaunches) ?? choice)
        }
        pendingAnswer = answered
        super.showUpdateFound(with: appcastItem, state: state) { choice in answered(choice) }
    }

    /// The Ready to Install window's Install and Relaunch.
    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let once = Reply(reply)
        readyReply = once
        super.showReady { [weak self] choice in
            guard once.isPending else { return }
            guard let self else { return once(choice) }
            once(choice == .install && !self.confirmRelaunch(self.offeredVersion) ? .dismiss : choice)
        }
    }

    private func answer(_ choice: SPUUserUpdateChoice, for item: SUAppcastItem,
                        relaunches: Bool) -> SPUUserUpdateChoice {
        switch choice {
        case .skip:
            didSkip(item)
            return choice
        case .install where relaunches:
            return confirmRelaunch(item.displayVersionString) ? .install : .dismiss
        default:
            return choice
        }
    }

    override func dismissUpdateInstallation() {
        // An answer still pending (say, from an alert left open across the session's end) is
        // dropped rather than sent to a finished session.
        pendingReply?.cancel()
        readyReply?.cancel()
        pendingReply = nil
        pendingAnswer = nil
        readyReply = nil
        offeredVersion = nil
        super.dismissUpdateInstallation()
    }

    /// Answers the update being offered; does nothing when no session is waiting on a reply.
    func replyToPendingUpdate(_ choice: SPUUserUpdateChoice) {
        guard let answer = pendingAnswer else { return }
        pendingAnswer = nil
        answer(choice)
    }
}

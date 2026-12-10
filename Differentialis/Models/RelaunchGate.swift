import Foundation

/// Decides when an update relaunch held back for open `differentialis --wait` comparisons may go
/// ahead: only once none has been waiting for `settlePolls` polls in a row. A multi-file
/// `git difftool` or `git mergetool` opens the next file's comparison just after the previous one
/// closes, so a single moment with none open isn't the end of the session. (If git is paused at
/// its own "Launch?" prompt for longer than that, the relaunch can still land in between.)
struct RelaunchGate {
    static let pollInterval: TimeInterval = 2
    static let settlePolls = 5

    private(set) var idlePolls = 0

    /// Records one poll; true when the relaunch may go ahead.
    mutating func poll(waiting: Int) -> Bool {
        idlePolls = waiting > 0 ? 0 : idlePolls + 1
        return idlePolls >= Self.settlePolls
    }
}

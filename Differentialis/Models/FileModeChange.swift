import Foundation

/// A git file mode that differs between a comparison's two sides (`chmod +x`, or a file that became
/// a link). The contents may match exactly, in which case this is the only change there is.
struct FileModeChange: Equatable, Sendable {
    /// Git's octal modes, such as `100644`.
    var old: String
    var new: String

    /// Nil unless both modes are known and differ.
    init?(old: String?, new: String?) {
        guard let old, let new, old != new else { return nil }
        self.old = old
        self.new = new
    }

    /// The same change with the sides swapped.
    var reversed: FileModeChange {
        var change = self
        (change.old, change.new) = (new, old)
        return change
    }

    var title: String { "File mode changed: \(old) → \(new)" }

    /// What the two modes mean.
    var explanation: String { "A is \(Self.kind(old)); B is \(Self.kind(new))." }

    private static func kind(_ mode: String) -> String {
        switch mode {
        case GitEntry.fileMode: return "a regular file"
        case GitEntry.executableMode: return "an executable file"
        case GitEntry.symlinkMode: return "a symbolic link"
        case GitEntry.submoduleMode: return "a submodule"
        default: return "a file with mode \(mode)"
        }
    }
}

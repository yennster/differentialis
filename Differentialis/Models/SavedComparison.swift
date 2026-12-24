import Foundation

/// One selectable side of a custom git comparison.
enum CustomSide: Codable, Hashable {
    case reference(String)        // e.g. "HEAD", "main", "origin/main"
    case commit(String)           // SHA
    case workingCopy(WorkingScope)

    var refString: String {
        switch self {
        case .reference(let name): return name
        case .commit(let sha): return sha
        case .workingCopy: return "HEAD"
        }
    }

    var label: String { label(among: []) }

    /// With the repository's refs, a full ref name shows git's own unambiguous short name
    /// (`heads/same` and `tags/same` when a branch and a tag share a name).
    func label(among refs: [GitRef]) -> String {
        switch self {
        case .reference(let name):
            return refs.first { $0.fullName == name }?.name ?? Self.displayName(forReference: name)
        case .commit(let sha): return Self.isFullHash(sha) ? String(sha.prefix(7)) : sha
        case .workingCopy(let scope): return "Working Copy · \(scope.label)"
        }
    }

    /// Whether a commit side holds a whole SHA-1 or SHA-256 hash. The commit field also takes any
    /// other revision (`origin/main`, `HEAD~10`, a date tag like `20261224`), shown as typed.
    private static func isFullHash(_ revision: String) -> Bool {
        [40, 64].contains(revision.utf8.count) && revision.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte | 0x20)
        }
    }

    var isWorkingCopy: Bool {
        if case .workingCopy = self { return true }
        return false
    }

    /// Git parses an argument beginning with `-` as an option, so such a value is never a usable
    /// ref; this is checked when entering, decoding and running a comparison.
    static func isOptionLike(_ ref: String) -> Bool { ref.hasPrefix("-") }

    var hasOptionLikeRef: Bool { !isWorkingCopy && Self.isOptionLike(refString) }

    /// A reference or commit side with nothing in it (an emptied commit field) can't be compared.
    var isEmptyRef: Bool {
        !isWorkingCopy && refString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The picker stores full ref names (`refs/heads/x`, `refs/remotes/origin/x`, `refs/tags/x`) so
    /// a branch and a tag sharing a name stay distinct to git; labels show the familiar short form.
    static func displayName(forReference name: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where name.hasPrefix(prefix) {
            let short = String(name.dropFirst(prefix.count))
            if !short.isEmpty { return short }
        }
        return name
    }

    /// The title of a custom comparison. Working Copy · Unstaged always compares the index with the
    /// working tree, whatever Side A says, so the title names that instead of the unused Side A.
    /// A merge-base comparison uses git's three-dot spelling, `A…B`.
    static func title(a: CustomSide, b: CustomSide, sinceMergeBase: Bool, refs: [GitRef] = []) -> String {
        if case .workingCopy(.unstaged) = b { return "Index ↔ \(b.label)" }
        let aLabel = a.label(among: refs), bLabel = b.label(among: refs)
        if sinceMergeBase { return "\(aLabel)…\(bLabel)" }
        return "\(aLabel) ↔ \(bLabel)"
    }
}

/// A named custom comparison the user has saved to revisit later.
struct SavedComparison: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var repoPath: String
    var a: CustomSide
    var b: CustomSide
    /// Compare from the common ancestor of A and B (`git diff A...B`), so only B's own changes show.
    var sinceMergeBase: Bool = false
    var createdAt: Date

    var repoURL: URL { URL(fileURLWithPath: repoPath) }
    var repoName: String { (repoPath as NSString).lastPathComponent }
    var sidesLabel: String { sidesLabel(refs: []) }
    func sidesLabel(refs: [GitRef]) -> String {
        CustomSide.title(a: a, b: b, sinceMergeBase: sinceMergeBase, refs: refs)
    }

    init(id: UUID = UUID(), name: String, repoPath: String, a: CustomSide, b: CustomSide,
         sinceMergeBase: Bool = false, createdAt: Date) {
        self.id = id
        self.name = name
        self.repoPath = repoPath
        self.a = a
        self.b = b
        self.sinceMergeBase = sinceMergeBase
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, repoPath, a, b, sinceMergeBase, createdAt
    }

    // Files saved before `sinceMergeBase` existed have no such key; they decode as two-dot.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        repoPath = try container.decode(String.self, forKey: .repoPath)
        a = try container.decode(CustomSide.self, forKey: .a)
        b = try container.decode(CustomSide.self, forKey: .b)
        sinceMergeBase = try container.decodeIfPresent(Bool.self, forKey: .sinceMergeBase) ?? false
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
}

/// The fully resolved file list + sides for a custom comparison.
struct ResolvedChangeset {
    var files: [GitChangedFile]
    var a: GitSide
    var aLabel: String
    var b: GitSide
    var bLabel: String
}

import Foundation
// Absent on Linux, where scripts/test-linux.sh builds this file for the engine and git tests.
#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers
#endif

/// Where one side of a comparison gets its bytes from.
enum ComparisonSource: Hashable {
    case file(URL)
    /// A symbolic link inside a folder comparison, compared by the destination path it stores
    /// rather than by what it points to (see `FolderEntry.comparison`). `.file` follows links, so a
    /// link the person picked to open still compares its target.
    case symlink(URL)
    case text(content: String, name: String)
    case gitBlob(repo: URL, ref: String, path: String, label: String)
    case workingCopy(repo: URL, path: String)
    case empty(name: String)

    /// `ComparisonSource` is exhaustively switched over by a few presentation helpers. Keeping the
    /// index representation behind this explicit constructor lets Git comparisons model the index
    /// without making those unrelated switches aware of Git's storage layers.
    private static let indexReference = "\u{1f}differentialis-index\u{1f}"

    static func gitIndex(repo: URL, path: String) -> ComparisonSource {
        .gitBlob(repo: repo, ref: indexReference, path: path, label: "Index")
    }

    static func isIndexReference(_ ref: String) -> Bool {
        ref == indexReference
    }

    private static let checkpointPrefix = "\u{1f}differentialis-checkpoint\u{1f}"

    /// `path` as a checkpoint kept it, in `file`. A git snapshot in all but where its bytes are, so
    /// it is one here too, like the index: read-only, and patched and labeled by its path.
    static func checkpoint(_ file: URL, repo: URL, path: String) -> ComparisonSource {
        .gitBlob(repo: repo, ref: checkpointPrefix + file.path, path: path, label: "Checkpoint")
    }

    /// Where a checkpoint's copy is, for a source made by `checkpoint(_:repo:path:)`.
    var checkpointFile: URL? {
        guard case .gitBlob(_, let ref, _, _) = self, ref.hasPrefix(Self.checkpointPrefix) else { return nil }
        return URL(fileURLWithPath: String(ref.dropFirst(Self.checkpointPrefix.count)))
    }

    /// The git mode the file had at the checkpoint.
    var checkpointMode: String? { checkpointFile?.pathExtension }

    enum ContentKind { case text, image, folder, binary }

    /// True when this side represents an absent file (added/deleted) rather than an empty file.
    var isAbsent: Bool {
        if case .empty = self { return true }
        return false
    }

    var displayName: String {
        snapshotLabel.map { "\(name) — \($0)" } ?? name
    }

    /// The first part of `displayName`: the file's name, or what a side without a file is called.
    var name: String {
        switch self {
        case .file(let url), .symlink(let url): return url.lastPathComponent
        case .text(_, let name), .empty(let name): return name
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path): return (path as NSString).lastPathComponent
        }
    }

    /// Which version of a repository file this is (Working Copy, Index, a ref's label); nil for
    /// anything else. Kept apart from `name` so a path bar can shorten the name and still show it.
    var snapshotLabel: String? {
        switch self {
        case .gitBlob(_, let ref, _, let label): return Self.isIndexReference(ref) ? "Index" : label
        case .workingCopy: return "Working Copy"
        case .file, .symlink, .text, .empty: return nil
        }
    }

    /// The absolute path of the file, link, or folder this side reads, or nil when it isn't on
    /// disk (a git snapshot, pasted text, an absent side).
    var diskPath: String? {
        switch self {
        case .file(let url), .symlink(let url): return url.path
        case .workingCopy(let repo, let path): return Self.workingCopyPath(repo: repo, path: path)
        case .gitBlob, .text, .empty: return nil
        }
    }

    /// The path of a git snapshot inside its repository. It has no `diskPath`: the file there now
    /// may differ from the snapshot, or be gone.
    var repositoryPath: String? {
        if case .gitBlob(_, _, let path, _) = self { return path }
        return nil
    }

    /// Everything a path bar may have to shorten, for its tooltip: the full path, or a git
    /// snapshot's revision, path, and repository, under the name and label of a repository file.
    var pathTooltip: String {
        switch self {
        case .file(let url), .symlink(let url): return url.path
        case .workingCopy(let repo, let path):
            return "\(displayName)\n\(Self.workingCopyPath(repo: repo, path: path))"
        case .gitBlob(let repo, _, _, _): return "\(displayName)\n\(subtitle)\nRepository: \(repo.path)"
        case .text(_, let name), .empty(let name): return name
        }
    }

    /// What a conflict marker calls this side (`<<<<<<< Ours`), the way git names a branch: a git
    /// side by its label (Ours, Theirs, a ref), anything else by its file or pasted-text name.
    /// `ThreeWayMerge.conflictMarkerLabels` makes it a single line.
    var conflictMarkerName: String {
        switch self {
        case .file(let url), .symlink(let url): return url.lastPathComponent
        case .text(_, let name), .empty(let name): return name
        case .gitBlob(_, let ref, _, let label): return Self.isIndexReference(ref) ? "Index" : label
        case .workingCopy: return "Working Copy"
        }
    }

    /// A short subtitle for path bars / shelves.
    var subtitle: String {
        switch self {
        case .file(let url): return url.deletingLastPathComponent().path
        case .symlink(let url): return "Symbolic link · \(url.deletingLastPathComponent().path)"
        case .text(let content, _):
            guard !content.isEmpty else { return "Pasted text · empty" }
            let lines = ComparisonSource.lineCount(of: content)
            return "Pasted text · \(lines) line\(lines == 1 ? "" : "s")"
        case .gitBlob(_, let ref, let path, let label):
            if Self.isIndexReference(ref) { return "Index · \(path)" }
            if checkpointFile != nil { return "Checkpoint · \(path)" }
            if ref == ":1" || ref == ":2" || ref == ":3" { return "\(label) · \(path)" }
            return "\(ref):\(path)"
        case .workingCopy(_, let path): return path
        case .empty: return ""
        }
    }

    /// Line count matching `LineDiff.split` (CR, LF, and CRLF terminators; a final newline does
    /// not start another line), without allocating the lines themselves.
    static func lineCount(of text: String) -> Int {
        var count = 0
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 0x0A {
                if previous != 0x0D { count += 1 }
            } else if byte == 0x0D {
                count += 1
            }
            previous = byte
        }
        let endsWithNewline = previous == 0x0A || previous == 0x0D
        return endsWithNewline ? count : count + 1
    }

    var fileExtension: String? {
        switch self {
        case .file(let url): return url.pathExtension.lowercased()
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path):
            return (path as NSString).pathExtension.lowercased()
        case .symlink, .text, .empty: return nil
        }
    }

    /// The syntax-highlighting language implied by this source's file name, if any.
    var syntaxLanguage: SyntaxLanguage? {
        switch self {
        case .file(let url): return SyntaxLanguage(fileName: url.lastPathComponent)
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path): return SyntaxLanguage(fileName: path)
        case .symlink, .text, .empty: return nil
        }
    }

    var isNotebook: Bool { fileExtension == "ipynb" }

    /// MDX by name, whose components and code the Markdown preview reads apart from its text.
    var isMDX: Bool { fileExtension == "mdx" }

    /// The languages to highlight two loaded sides in (`SyntaxLanguage.forSides`), if any.
    static func syntaxLanguages(_ a: ComparisonSource, text aText: String,
                                _ b: ComparisonSource, text bText: String)
        -> (left: SyntaxLanguage, right: SyntaxLanguage)? {
        SyntaxLanguage.forSides(left: (a.syntaxLanguage, a.allowsShebangDetection ? aText : nil),
                                right: (b.syntaxLanguage, b.allowsShebangDetection ? bText : nil))
    }

    /// The language of this source on its own: from its file name, else `text`'s `#!` line.
    func syntaxLanguage(text: String) -> SyntaxLanguage? {
        syntaxLanguage ?? (allowsShebangDetection ? SyntaxLanguage(shebangOf: text) : nil)
    }

    /// Whether a `#!` line in this source's content may pick its language: only for files, not a
    /// link's destination or pasted text.
    private var allowsShebangDetection: Bool {
        switch self {
        case .file, .gitBlob, .workingCopy: return true
        case .symlink, .text, .empty: return false
        }
    }

    var isDirectory: Bool {
        if case .file(let url) = self {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
        return false
    }

    /// The on-disk path of a working-copy entry. Joined as a string: `URL.appendingPathComponent`
    /// may add a trailing slash for a link to a folder, and a trailing slash makes `lstat` follow it.
    static func workingCopyPath(repo: URL, path: String) -> String {
        (repo.path as NSString).appendingPathComponent(path)
    }

    /// The type of the item at `path` itself, without following a symbolic link (`lstat`).
    static func itemType(atPath path: String) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }

    /// A source whose bytes are text describing an entry rather than the entry's own bytes: a
    /// symbolic link (its destination), or in a working copy a submodule's folder (its commit).
    /// One `lstat`, so it stays cheap enough for `kind`.
    var isLinkOrSubmoduleOnDisk: Bool {
        switch self {
        case .symlink: return true
        case .workingCopy(let repo, let path):
            let type = Self.itemType(atPath: Self.workingCopyPath(repo: repo, path: path))
            return type == .typeSymbolicLink || type == .typeDirectory
        case .file, .text, .gitBlob, .empty: return false
        }
    }

    private var sourceFileName: String? {
        switch self {
        case .file(let url): return url.lastPathComponent.lowercased()
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path):
            return (path as NSString).lastPathComponent.lowercased()
        case .symlink, .text, .empty: return nil
        }
    }

    /// Common developer filenames (often extensionless or dotfiles) that are always text.
    /// Matching these before `sniffPrefix()` avoids synchronous disk reads during SwiftUI layout.
    private static let knownTextFileNames: Set<String> = [
        "makefile", "gnumakefile", "dockerfile", "containerfile", "cmakelists.txt",
        "license", "licence", "copying", "notice", "readme", "authors", "contributors",
        "gemfile", "podfile", "rakefile", "fastfile", "appfile", "brewfile", "justfile",
        "procfile", "vagrantfile", "cartfile", "cartfile.resolved", "podfile.lock",
        ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig", ".dockerignore",
        ".npmignore", ".eslintignore", ".prettierignore", ".env", ".bashrc", ".zshrc",
        ".bash_profile", ".zprofile", ".profile",
    ]

    /// Extensions that are always text, checked before `UTType` binary checks (notably `.ts`,
    /// which macOS registers as MPEG-2 transport stream video).
    private static let knownTextExtensions: Set<String> = [
        "ts", "tsx", "mts", "cts", "mjs", "cjs", "jsx", "toml", "ini", "cfg", "conf",
        "env", "lock", "mdx", "qmd", "rmd", "rst", "tf", "tfvars", "hcl", "graphql", "gql", "proto",
        "prisma", "sql", "nix", "zig", "rs", "go", "kt", "kts", "rb", "php", "lua",
        "ex", "exs", "erl", "hs", "ml", "mli", "vue", "svelte", "astro", "scss", "sass",
        "less", "gradle", "groovy", "cmake", "mk", "yml", "yaml", "jsonc", "json5",
        "jsonl", "ndjson", "ipynb", "csv", "tsv", "diff", "patch", "xcconfig", "entitlements",
        "pbxproj", "strings", "xcstrings",
    ]

    /// Extensions that are always binary, so `.gitBlob` sources don't open as Latin-1 mojibake
    /// when `sniffPrefix()` isn't available.
    private static let knownBinaryExtensions: Set<String> = [
        "zip", "gz", "bz2", "xz", "zst", "tar", "tgz", "rar", "7z", "dmg", "pkg", "iso",
        "pdf", "wasm", "pyc", "pyo", "o", "a", "so", "dylib", "dll", "exe", "class",
        "jar", "war", "ear", "ipa", "apk", "whl", "sqlite", "sqlite3", "db", "woff",
        "woff2", "ttf", "otf", "eot", "mp3", "mp4", "m4a", "m4v", "mov", "wav", "flac",
        "ogg", "webm", "avi", "mkv", "docx", "xlsx", "pptx", "pages", "numbers",
        "car", "nib", "mom",
    ]

    /// Extensions shared by text and binary formats: `.ts`/`.mts` (TypeScript or MPEG transport
    /// stream video), `.key` (PEM private key or Keynote), `.db`. On-disk sources are sniffed;
    /// git blobs, which can't be sniffed cheaply, get the more likely kind here.
    private static let ambiguousExtensions: [String: ContentKind] = [
        "ts": .text, "mts": .text, "key": .text, "db": .binary,
    ]

    /// Best-effort content classification. This is called from `Comparison.mode(for:)` inside
    /// SwiftUI view bodies, so it MUST stay cheap and MUST NOT shell out to git: a synchronous
    /// `Process.waitUntilExit` re-enters the SwiftUI update loop and crashes (see GitChangeset).
    /// It therefore decides from the filename/extension first, and only sniffs a bounded prefix of
    /// on-disk sources with unrecognized extensions — never the whole file, never an NSImage
    /// decode, never a git subprocess.
    var kind: ContentKind {
        if isDirectory { return .folder }
        if isLinkOrSubmoduleOnDisk { return .text }
        if let name = sourceFileName, Self.knownTextFileNames.contains(name) { return .text }
        if let ext = fileExtension, !ext.isEmpty {
            if let fallback = Self.ambiguousExtensions[ext] {
                if let sample = sniffPrefix() {
                    return Self.classifySniffedPrefix(sample, truncated: sample.count == Self.sniffLimit)
                }
                return fallback
            }
            if Self.knownTextExtensions.contains(ext) { return .text }
            #if canImport(AppKit)
            if let type = UTType(filenameExtension: ext) {
                // SVG conforms to `.image`, but it is XML that AppKit can't decode into pixels, so
                // it opens as a text diff instead of an image view that can only report a failure.
                if type.conforms(to: .svg) { return .text }
                if type.conforms(to: .image) { return .image }
                if type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .plainText) {
                    return .text
                }
                if type.conforms(to: .archive)
                    || type.conforms(to: .audiovisualContent)
                    || type.conforms(to: .pdf)
                    || type.conforms(to: .font)
                    || type.conforms(to: .executable)
                    || type.conforms(to: .diskImage)
                    || type.conforms(to: .spreadsheet)
                    || type.conforms(to: .presentation)
                    || type.conforms(to: .database) {
                    return .binary
                }
            }
            #endif
            if Self.knownBinaryExtensions.contains(ext) { return .binary }
        }
        // Cheap byte sniff for on-disk sources only (git blobs would require a subprocess, so
        // unrecognized git extensions default to text). Reads at most 4 KB.
        if let sample = sniffPrefix() {
            return Self.classifySniffedPrefix(sample, truncated: sample.count == Self.sniffLimit)
        }
        return .text
    }

    /// How many leading bytes `kind` reads from an on-disk source with an unrecognised extension.
    static let sniffLimit = 4096

    /// Classifies a sniffed prefix as text or binary. `truncated` means the prefix may end partway
    /// through the file (and so partway through a multi-byte UTF-8 character). Follows what
    /// `decodeText` handles well: BOM-marked UTF-8/UTF-16/UTF-32, plain UTF-8, and NUL-free 8-bit
    /// text (shown via its Latin-1 fallback) count as text; NULs or many control bytes mean binary.
    /// BOM-less UTF-16 still sniffs as binary because of its NULs.
    static func classifySniffedPrefix(_ sample: Data, truncated: Bool) -> ContentKind {
        if sample.isEmpty { return .text }
        if sample.starts(with: [0xFF, 0xFE, 0x00, 0x00])        // UTF-32 LE BOM
            || sample.starts(with: [0x00, 0x00, 0xFE, 0xFF])    // UTF-32 BE BOM
            || sample.starts(with: [0xEF, 0xBB, 0xBF])          // UTF-8 BOM
            || sample.starts(with: [0xFF, 0xFE])                // UTF-16 LE BOM
            || sample.starts(with: [0xFE, 0xFF]) {              // UTF-16 BE BOM
            return .text
        }
        if sample.contains(0) { return .binary }                // NUL byte ⇒ binary
        let utf8 = truncated ? trimmingIncompleteUTF8Tail(sample) : sample
        if String(data: utf8, encoding: .utf8) != nil { return .text }
        // Not UTF-8 and no NULs: 8-bit text (decoded via the Latin-1 fallback) has almost no C0
        // control bytes besides tab/LF/FF/CR/ESC, whereas compressed or packed data is full of them.
        let controls = sample.reduce(0) { count, byte in
            switch byte {
            case 0x09, 0x0A, 0x0C, 0x0D, 0x1B: return count       // tab, LF, FF, CR, ESC
            case 0x00..<0x20, 0x7F: return count + 1
            default: return count
            }
        }
        return controls * 100 <= sample.count ? .text : .binary   // ≤ 1% control bytes ⇒ text
    }

    /// Drops a final UTF-8 sequence that the prefix cut short (a lead byte followed by fewer
    /// continuation bytes than it announces), so a character straddling the sniff boundary
    /// doesn't make an otherwise valid UTF-8 prefix fail to decode. Anything else is left as is.
    static func trimmingIncompleteUTF8Tail(_ data: Data) -> Data {
        let bytes = [UInt8](data.suffix(4))
        var continuations = 0
        var index = bytes.count - 1
        while index >= 0, bytes[index] & 0xC0 == 0x80, continuations < 3 {
            continuations += 1
            index -= 1
        }
        guard index >= 0 else { return data }
        let expected: Int
        switch bytes[index] {
        case 0xC2...0xDF: expected = 1
        case 0xE0...0xEF: expected = 2
        case 0xF0...0xF4: expected = 3
        default: return data
        }
        guard continuations < expected else { return data }
        return data.prefix(data.count - continuations - 1)
    }

    /// The on-disk URL backing this source, if any (nil for git blobs, in-memory text, empty).
    private var onDiskURL: URL? {
        switch self {
        case .file(let url): return url
        case .workingCopy(let repo, let path): return URL(fileURLWithPath: Self.workingCopyPath(repo: repo, path: path))
        default: return checkpointFile
        }
    }

    /// Reads a bounded prefix for text/binary sniffing without loading the whole file.
    private func sniffPrefix(_ limit: Int = ComparisonSource.sniffLimit) -> Data? {
        guard let url = onDiskURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }

    func loadData() throws -> Data {
        switch self {
        case .file(let url): return try Data(contentsOf: url)
        case .symlink(let url): return try Self.entryData(atPath: url.path)
        case .text(let content, _): return Data(content.utf8)
        case .gitBlob(let repo, let ref, let path, _):
            if Self.isIndexReference(ref) {
                return try GitRepository(url: repo).indexData(path: path)
            }
            if let checkpointFile {
                guard let data = try? Data(contentsOf: checkpointFile) else {
                    throw GitError.commandFailed("The checkpoint this was compared with has been replaced or removed.")
                }
                return data
            }
            return try GitRepository(url: repo).blobData(ref: ref, path: path)
        case .workingCopy(let repo, let path):
            let fullPath = Self.workingCopyPath(repo: repo, path: path)
            if Self.itemType(atPath: fullPath) == .typeDirectory {
                return try GitRepository.submoduleWorkingData(at: URL(fileURLWithPath: fullPath, isDirectory: true))
            }
            return try Self.entryData(atPath: fullPath)
        case .empty: return Data()
        }
    }

    /// A symbolic link's destination path, as git stores a link (no trailing newline), or for any
    /// other file its contents. The link is never followed, so a link to a folder or a broken link
    /// still compares.
    static func entryData(atPath path: String) throws -> Data {
        if itemType(atPath: path) == .typeSymbolicLink {
            return Data(try FileManager.default.destinationOfSymbolicLink(atPath: path).utf8)
        }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    func loadText() throws -> String {
        Self.decodeText(try loadData())
    }

    /// Decodes text with BOM/UTF-16/UTF-32 detection so Unicode files don't render as mojibake,
    /// falling back to Latin-1. `TextFileEncoding.decode` also says which encoding it used.
    static func decodeText(_ data: Data) -> String {
        TextFileEncoding.decode(data).text
    }

    #if canImport(AppKit)
    func loadImage() -> NSImage? {
        guard let data = try? loadData() else { return nil }
        return ImageDecoder.image(from: data)
    }
    #endif
}

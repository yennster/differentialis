import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Where git and Git LFS write when they download something for a repository, and the links there that
/// lead somewhere else. Both follow such a link, so one planted in an archive could have a download
/// replace any file of the person's (`~/.zshrc`, say) with content from a server the repository picks.
struct RepositoryWrites {
    /// The git directory, and the one a linked worktree shares. Git LFS can take either for its own.
    var gitDirectory: String
    var commonDirectory: String
    /// Whether git downloads missing objects.
    var downloadsObjects = false
    /// Whether Git LFS can run, and whether it has. It adds a setting the first time.
    var usesLFS = false
    var hasUsedLFS = false
    /// Where settings put Git LFS's files, relative to the git directory, and whether the repository's do.
    var lfsStorage: String?
    var ownsLFSStorage = false

    struct Unreadable: Error {}

    /// The most places to list. An archive could hold any number, and nobody would read them.
    private static let limit = 50

    /// Every place outside the git directory that a download would write to. Where the repository's settings
    /// pick Git LFS's folder, also the folder to tell it to use: the one looked at here, as it reads settings
    /// a little differently. (Elsewhere that would keep it from finding files in a remote on this Mac.)
    /// Throws when a place can't be told or nobody could answer for it.
    func outsidePlaces(listings: FolderListings) throws -> (places: [RepositoryProgram], lfsStorage: String?) {
        guard downloadsObjects || usesLFS else { return ([], nil) }
        guard let base = Self.realPath(commonDirectory), let own = Self.realPath(gitDirectory) else { throw Unreadable() }
        let inside = [base, own]
        var places: [RepositoryProgram] = []
        // A file with a second name is that other file, wherever it is, so none may be written to. The ones
        // git and Git LFS themselves give a second name aren't looked at: they are only ever put there whole.
        func check(_ path: String, _ name: String, within allowed: [String]) throws {
            guard Self.kind(of: path) == .link else { return }
            let destination = Self.destination(of: path)
            if let destination, allowed.contains(where: { Self.realPath($0).map { Self.contains($0, destination) } ?? false }) {
                guard !Self.hasOtherNames(destination) else { throw Unreadable() }
                return
            }
            guard let shown = destination ?? Self.linkText(path) else { throw Unreadable() }
            try add(name, shown)
        }
        func add(_ name: String, _ destination: String) throws {
            let place = RepositoryProgram(setting: RepositoryProgram.outsidePrefix + name, command: destination)
            guard !places.contains(place) else { return }
            guard places.count < Self.limit else { throw Unreadable() }
            places.append(place)
        }
        /// Checks what's in `folder`, and in the folders there, or that links there lead to, down to `depth`.
        func walk(_ folder: String, _ name: String, depth: Int, within allowed: [String],
                  mayHaveOtherNames: (String) -> Bool = { _ in false }) throws {
            let allowed = allowed + [folder]
            for entry in try listings.entries(of: folder) {
                let path = folder + "/" + entry.name, entryName = name + "/" + entry.name
                switch entry.kind {
                case .link:
                    try check(path, entryName, within: allowed)
                    if depth > 1 { fallthrough }
                case .folder where depth > 1:
                    try walk(path, entryName, depth: depth - 1, within: allowed, mayHaveOtherNames: mayHaveOtherNames)
                case .file where !mayHaveOtherNames(entry.name):
                    if Self.hasOtherNames(path) { throw Unreadable() }
                default: break
                }
            }
        }

        func walkLFS(_ folder: String, _ name: String) throws {
            try check(folder, name, within: inside)
            // Down to the folders that hold downloaded files.
            try walk(folder, name, depth: 3, within: inside)
        }

        if downloadsObjects || hasUsedLFS { try check(commonDirectory + "/config", "config", within: inside) }
        if downloadsObjects {
            let objects = commonDirectory + "/objects"
            try check(commonDirectory + "/shallow", "shallow", within: inside)
            try check(objects, "objects", within: inside)
            // A local clone shares its packs, and the files about them, with the original.
            let shared = [".pack", ".idx", ".rev", ".bitmap", ".promisor", ".keep", ".mtimes"]
            for folder in ["", "/pack", "/info"] {
                try walk(objects + folder, "objects" + folder, depth: 1, within: inside) { name in
                    folder == "/info" || name == "multi-pack-index" || shared.contains { name.hasSuffix($0) }
                }
            }
        }
        guard usesLFS else { return (places, nil) }
        for directory in Set([commonDirectory, gitDirectory]).sorted() { try walkLFS(directory + "/lfs", "lfs") }
        // Git LFS finds the shared git directory by itself, and passes it over for one with its own objects.
        guard base == own || Self.kind(of: gitDirectory + "/objects") == nil else { throw Unreadable() }
        if let data = FileManager.default.contents(atPath: gitDirectory + "/commondir"), !data.isEmpty {
            // Which characters count as space around it differs, so there may be none.
            let end = data.lastIndex { $0 != 0x0A && $0 != 0x0D } ?? data.startIndex
            guard let shared = String(validating: data[...end], as: UTF8.self), shared.utf8.first != 0x20, shared.utf8.last != 0x20,
                  shared.utf8.elementsEqual(RepositoryProgram.visible(shared).utf8) else { throw Unreadable() }
            guard Self.realPath(try Self.unambiguous(shared, in: gitDirectory)) == base else { throw Unreadable() }
        }
        guard let lfsStorage, !lfsStorage.isEmpty else { return (places, nil) }
        let storage = try Self.unambiguous(lfsStorage, in: commonDirectory)
        let destination = Self.destination(of: storage)
        let isInside = destination.map { place in inside.contains { Self.contains($0, place) } } ?? false
        if !isInside, ownsLFSStorage { try add("lfs.storage", destination ?? storage) }
        guard ownsLFSStorage else {
            // Relative, it's a folder that came with the repository, wherever it is.
            if isInside || !lfsStorage.isAbsolutePath { try walkLFS(storage, "lfs.storage") }
            return (places, nil)
        }
        try walkLFS(storage, "lfs.storage")
        // Git LFS before 3.8 would take what follows a line break for another setting.
        guard !storage.utf8.contains(0x0A) else { throw Unreadable() }
        return (places, storage)
    }

    /// Whether `path` is a link that leads out of `folder`.
    static func leavesFolder(_ path: String, _ folder: String) -> Bool {
        guard kind(of: path) == .link else { return false }
        guard let base = realPath(folder), let destination = destination(of: path) else { return true }
        return !contains(base, destination)
    }

    static func isLink(_ path: String) -> Bool { kind(of: path) == .link }

    // MARK: - Files

    enum Kind { case link, folder, file, other }

    private static func contains(_ folder: String, _ path: String) -> Bool {
        path.utf8.elementsEqual(folder.utf8) || path.utf8.starts(with: (folder == "/" ? "/" : folder + "/").utf8)
    }

    private static func status(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private static func kind(of path: String) -> Kind? {
        status(path).map { info in
            switch info.st_mode & S_IFMT {
            case S_IFLNK: .link
            case S_IFDIR: .folder
            case S_IFREG: .file
            default: .other
            }
        }
    }

    private static func hasOtherNames(_ path: String) -> Bool {
        status(path).map { $0.st_mode & S_IFMT == S_IFREG && $0.st_nlink > 1 } ?? false
    }

    /// `path` without `..`. Git LFS drops the folder before one as text and the system follows it, so where
    /// that differs the path could be read two ways.
    private static func unambiguous(_ path: String, in folder: String) throws -> String {
        let path = path.isAbsolutePath ? path : folder + "/" + path
        let all = path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
        var parts: [String] = []
        for part in all where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        let clean = "/" + parts.joined(separator: "/")
        guard all.contains("..") else { return clean }
        guard let followed = destination(of: path), let dropped = destination(of: clean),
              followed.utf8.elementsEqual(dropped.utf8) else { throw Unreadable() }
        return clean
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    private static func linkText(_ path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = buffer.withUnsafeMutableBytes { bytes in
            readlink(path, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count)
        }
        return count > 0 && count < buffer.count ? String(validating: buffer[..<count], as: UTF8.self) : nil
    }

    /// Where writing to `path` ends up, following links the way the system does, even to a file that isn't
    /// there yet. Nil when that can't be told.
    private static func destination(of path: String) -> String? {
        var current = path
        for _ in 0..<40 {
            let (folder, name) = current.pathParts
            guard kind(of: current) == .link else {
                if let resolved = realPath(current) { return resolved }
                guard name != "..", name != ".", let parent = destination(of: folder, depth: 1) else { return nil }
                return parent == "/" ? "/" + name : parent + "/" + name
            }
            guard let text = linkText(current) else { return nil }
            current = text.isAbsolutePath ? text : folder + "/" + text
        }
        return nil
    }

    /// `destination` for the folder of a file that isn't there, itself perhaps still to be made.
    private static func destination(of folder: String, depth: Int) -> String? {
        if let resolved = realPath(folder) { return resolved }
        let (parent, name) = folder.pathParts
        guard depth < 100, !folder.isEmpty, name != "..", name != ".", kind(of: folder) == nil,
              let resolved = destination(of: parent, depth: depth + 1) else { return nil }
        return resolved == "/" ? "/" + name : resolved + "/" + name
    }

    /// What's in `folder`, or nothing when it isn't there.
    fileprivate static func entries(of folder: String) throws -> [(name: String, kind: Kind)] {
        guard let directory = opendir(folder) else {
            if errno == ENOENT || errno == ENOTDIR { return [] }
            throw Unreadable()
        }
        defer { closedir(directory) }
        var result: [(name: String, kind: Kind)] = []
        while let entry = readdir(directory) {
            let type = Int32(entry.pointee.d_type)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingCString: $0) }
            }
            guard let name else { throw Unreadable() }
            if name == "." || name == ".." { continue }
            let kind: Kind? = switch type {
            case Int32(DT_LNK): .link
            case Int32(DT_DIR): .folder
            case Int32(DT_REG): .file
            case Int32(DT_UNKNOWN): Self.kind(of: folder + "/" + name)
            default: .other
            }
            if let kind { result.append((name, kind)) }
        }
        return result
    }
}

/// What's in folders that hold only other folders, as nearly all of Git LFS's 256 do: a folder on a server
/// takes several requests to list and one to see that it hasn't changed. Adding a link or a file, or
/// putting one in a folder's place, changes the folder it's in. Others are listed every time, since a
/// file can get a second name, or a link lead elsewhere, without that.
final class FolderListings: @unchecked Sendable {
    typealias Entry = (name: String, kind: RepositoryWrites.Kind)

    /// The most names to keep. A full Git LFS folder has 65,536.
    private static let limit = 400_000

    private let lock = NSLock()
    private let keepsEveryAnswer: Bool
    private var known: [Data: (status: FileState.Status, entries: [Entry])] = [:]
    private var names = 0
    private var listed = 0

    /// `keepsEveryAnswer` is for tests, as in `RepositoryTrust`.
    init(keepsEveryAnswer: Bool = false) { self.keepsEveryAnswer = keepsEveryAnswer }

    /// How many folders had to be listed so far.
    var listedCount: Int { lock.withLock { listed } }

    func entries(of folder: String) throws -> [Entry] {
        let key = Data(folder.utf8), started = Date().timeIntervalSince1970
        let status = FileState.status(folder)
        if let status, let entries = lock.withLock({ known[key].flatMap { $0.status == status ? $0.entries : nil } }) { return entries }
        let entries = try RepositoryWrites.entries(of: folder)
        let state = FileState(of: folder)
        let keeps = status?.isFolder == true && state.link == status && entries.allSatisfy { $0.kind == .folder }
            && (keepsEveryAnswer || state.isSettled(at: started))
        lock.withLock {
            listed += 1
            if let old = known.removeValue(forKey: key) { names -= old.entries.count + 1 }
            guard keeps, let status, entries.count < Self.limit else { return }
            if names + entries.count >= Self.limit { (known, names) = ([:], 0) }
            known[key] = (status, entries)
            names += entries.count + 1
        }
        return entries
    }
}

/// Paths taken apart as the system does, by byte. Swift joins a slash to a combining mark after it.
extension String {
    var isAbsolutePath: Bool { utf8.first == UInt8(ascii: "/") }

    /// The last name in a path, and the folder it's in.
    var pathParts: (folder: String, name: String) {
        let slash = UInt8(ascii: "/")
        let bytes = Array(utf8)
        guard let end = bytes.lastIndex(where: { $0 != slash }) else { return (self, "") }
        guard let last = bytes[...end].lastIndex(of: slash) else { return ("", String(decoding: bytes[...end], as: UTF8.self)) }
        let folder = bytes[..<last].lastIndex { $0 != slash }.map { String(decoding: bytes[...$0], as: UTF8.self) } ?? "/"
        return (folder, String(decoding: bytes[(last + 1)...end], as: UTF8.self))
    }
}

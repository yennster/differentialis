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
    /// Whether Git LFS can run.
    var usesLFS = false
    /// Where settings put Git LFS's files, relative to the git directory, and whether the repository's do.
    var lfsStorage: String?
    var ownsLFSStorage = false

    struct Unreadable: Error {}

    /// The most places to list. An archive could hold any number, and nobody would read them.
    private static let limit = 50

    /// Every place outside the git directory that a download would write to. Throws when that can't be told
    /// or nobody could answer for it.
    func outsidePlaces() throws -> [RepositoryProgram] {
        guard downloadsObjects || usesLFS else { return [] }
        guard let base = Self.realPath(commonDirectory), let own = Self.realPath(gitDirectory) else { throw Unreadable() }
        let inside = [base, own]
        var places: [RepositoryProgram] = []
        // A file with a second name is that other file, wherever it is, so none may be written to. The ones
        // git and Git LFS themselves give a second name aren't looked at: they are only ever put there whole.
        func check(_ path: String, _ name: String, within allowed: [String]) throws {
            guard Self.kind(of: path) == .link else { return }
            let destination = Self.destination(of: path)
            if let destination, allowed.contains(where: { Self.contains($0, destination) }) {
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
            let allowed = allowed + (Self.realPath(folder).map { [$0] } ?? [])
            for entry in try Self.entries(of: folder) {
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

        try check(commonDirectory + "/config", "config", within: inside)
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
        if usesLFS {
            for directory in Set([commonDirectory, gitDirectory]).sorted() {
                try walkLFS(directory + "/lfs", "lfs")
                guard let lfsStorage, !lfsStorage.isEmpty else { continue }
                let path = try Self.unambiguous(lfsStorage.hasPrefix("/") ? lfsStorage : directory + "/" + lfsStorage)
                let destination = Self.destination(of: path)
                let isInside = destination.map { place in inside.contains { Self.contains($0, place) } } ?? false
                if !isInside, ownsLFSStorage { try add("lfs.storage", destination ?? path) }
                if isInside || ownsLFSStorage { try walkLFS(path, "lfs.storage") }
            }
            // Git LFS reads this file itself, and not quite as git does.
            if let text = try? String(contentsOfFile: gitDirectory + "/commondir", encoding: .utf8) {
                let shared = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let path = try Self.unambiguous(shared.hasPrefix("/") ? shared : gitDirectory + "/" + shared)
                guard Self.realPath(path) == base else { throw Unreadable() }
            }
        }
        return places
    }

    /// Whether `path` is a link that leads out of `folder`.
    static func leavesFolder(_ path: String, _ folder: String) -> Bool {
        guard kind(of: path) == .link else { return false }
        guard let base = realPath(folder), let destination = destination(of: path) else { return true }
        return !contains(base, destination)
    }

    static func isLink(_ path: String) -> Bool { kind(of: path) == .link }

    // MARK: - Files

    private enum Kind { case link, folder, file, other }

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
    private static func unambiguous(_ path: String) throws -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        let clean = "/" + parts.joined(separator: "/")
        guard path.split(separator: "/").contains("..") else { return clean }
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
            let folder = (current as NSString).deletingLastPathComponent, name = (current as NSString).lastPathComponent
            guard kind(of: current) == .link else {
                if let resolved = realPath(current) { return resolved }
                guard name != "..", name != ".", let parent = destination(of: folder, depth: 1) else { return nil }
                return parent == "/" ? "/" + name : parent + "/" + name
            }
            guard let text = linkText(current) else { return nil }
            current = text.hasPrefix("/") ? text : folder + "/" + text
        }
        return nil
    }

    /// `destination` for the folder of a file that isn't there, itself perhaps still to be made.
    private static func destination(of folder: String, depth: Int) -> String? {
        if let resolved = realPath(folder) { return resolved }
        let parent = (folder as NSString).deletingLastPathComponent, name = (folder as NSString).lastPathComponent
        guard depth < 100, !folder.isEmpty, name != "..", name != ".", kind(of: folder) == nil,
              let resolved = destination(of: parent, depth: depth + 1) else { return nil }
        return resolved == "/" ? "/" + name : resolved + "/" + name
    }

    /// What's in `folder`, or nothing when it isn't there.
    private static func entries(of folder: String) throws -> [(name: String, kind: Kind)] {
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

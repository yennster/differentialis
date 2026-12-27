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
    /// The shared git directory.
    var gitDirectory: String
    /// Whether git downloads missing objects.
    var downloadsObjects = false
    /// Whether Git LFS can run.
    var usesLFS = false
    /// Where the repository's settings put Git LFS's files, relative to the git directory.
    var lfsStorage: String?

    struct Unreadable: Error {}

    /// The most places to list. An archive could hold any number, and nobody would read them.
    private static let limit = 50

    /// Every place outside the git directory that a download would write to. Throws when that can't be told
    /// or nobody could answer for it.
    func outsidePlaces() throws -> [RepositoryProgram] {
        guard downloadsObjects || usesLFS else { return [] }
        guard let base = Self.realPath(gitDirectory) else { throw Unreadable() }
        var places: [RepositoryProgram] = []
        func check(_ path: String, _ name: String, within allowed: [String]) throws {
            guard Self.kind(of: path) == .link else { return }
            let destination = Self.destination(of: path)
            if let destination, allowed.contains(where: { Self.contains($0, destination) }) { return }
            guard let shown = destination ?? Self.linkText(path) else { throw Unreadable() }
            try add(name, shown)
        }
        func add(_ name: String, _ destination: String) throws {
            guard places.count < Self.limit else { throw Unreadable() }
            places.append(RepositoryProgram(setting: RepositoryProgram.outsidePrefix + name, command: destination))
        }
        /// Checks what's in `folder`, and in the folders there, or that links there lead to, down to `depth`.
        /// A file with a second name is that other file, wherever it is, so one that is written in place
        /// can't have one.
        func walk(_ folder: String, _ name: String, depth: Int, within allowed: [String],
                  isWrittenInPlace: (String) -> Bool) throws {
            let allowed = allowed + (Self.realPath(folder).map { [$0] } ?? [])
            for entry in try Self.entries(of: folder) {
                let path = folder + "/" + entry.name, entryName = name + "/" + entry.name
                switch entry.kind {
                case .link:
                    try check(path, entryName, within: allowed)
                    if depth > 1 { fallthrough }
                case .folder where depth > 1:
                    try walk(path, entryName, depth: depth - 1, within: allowed, isWrittenInPlace: isWrittenInPlace)
                case .file where isWrittenInPlace(entryName):
                    if Self.hasOtherNames(path) { throw Unreadable() }
                default: break
                }
            }
        }

        try check(gitDirectory + "/config", "config", within: [base])
        if downloadsObjects {
            let objects = gitDirectory + "/objects"
            try check(gitDirectory + "/shallow", "shallow", within: [base])
            try check(objects, "objects", within: [base])
            try walk(objects, "objects", depth: 1, within: [base]) { _ in false }
            for folder in ["pack", "info"] {
                try walk(objects + "/" + folder, "objects/" + folder, depth: 1, within: [base]) { $0.hasSuffix(".temp") }
            }
        }
        if usesLFS {
            var folders = [(path: gitDirectory + "/lfs", name: "lfs")]
            if let lfsStorage, !lfsStorage.isEmpty {
                let path = lfsStorage.hasPrefix("/") ? lfsStorage : gitDirectory + "/" + lfsStorage
                folders.append((path, "lfs.storage"))
                let destination = Self.destination(of: path)
                if destination.map({ Self.contains(base, $0) }) != true { try add("lfs.storage", destination ?? path) }
            }
            for folder in folders {
                try check(folder.path, folder.name, within: [base])
                // Down to the folders that hold downloaded files, which are only ever put there whole.
                try walk(folder.path, folder.name, depth: 3, within: [base]) { $0.contains("/incomplete/") }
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

    private static func hasOtherNames(_ path: String) -> Bool { status(path).map { $0.st_nlink > 1 } ?? true }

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

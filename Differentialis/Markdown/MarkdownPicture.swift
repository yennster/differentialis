import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A picture a document shows, read from beside the document and never downloaded.
struct MarkdownPicture: Hashable, Sendable {
    /// The same for the same content, however it was read; says why otherwise.
    var id: String
    /// Nil when there is nothing to show.
    var data: Data?

    /// The largest picture shown, and all of one side's.
    static let maximumBytes = 20 << 20
    static let maximumTotalBytes = 100 << 20
    /// Pictures past those are still read, to tell whether they changed: the largest, all of them, and how many.
    /// Any past these counts as changed.
    static let maximumReadBytes = 200 << 20
    static let maximumTotalReadBytes = 1 << 30
    static let maximumCount = 500

    /// Pictures the preview shows: common ones, since every format decoded is one more that a damaged or
    /// hostile file could be made for.
    static let extensions: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    init(id: String, data: Data? = nil) {
        self.id = id
        self.data = data
    }

    init(_ data: Data) {
        var hash = PictureHash()
        hash.update(data)
        self.init(data, hash: hash)
    }

    private init(_ data: Data, hash: PictureHash) {
        if let pointer = GitLFSPointer(data: data) {
            // The checked-out file has the bytes this names, so the two count as the same picture.
            id = "sha256 \(pointer.oid)"
        } else {
            id = "sha256 \(hash.text)"
            self.data = data
        }
    }

    // MARK: - Where it is

    /// The path of the picture at `address` in a document at `document`, both within the same folder, or
    /// nil for anything that isn't a picture inside it: web addresses, absolute paths, and paths that lead out.
    /// Compared by bytes, as the file system does: to Swift, a slash beside some marks is another character.
    static func path(_ address: String, from document: String) -> PicturePath? {
        let place = address.utf8.prefix { $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#") }
        guard !place.isEmpty, place.count <= 4_096, let path = String(decoding: place, as: UTF8.self).removingPercentEncoding,
              path.utf8.first != UInt8(ascii: "/"), !path.utf8.contains(UInt8(ascii: ":")), !path.utf8.contains(UInt8(ascii: "\\")),
              path.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) else { return nil }
        var parts = document.utf8.split(separator: UInt8(ascii: "/")).dropLast().map { Data($0) }
        for part in path.utf8.split(separator: UInt8(ascii: "/")) where !part.elementsEqual(".".utf8) {
            if part.elementsEqual("..".utf8) {
                guard parts.popLast() != nil else { return nil }
            } else {
                parts.append(Data(part))
            }
        }
        // macOS ignores case and invisible characters in names, so `.GIT` is that folder too.
        guard parts.count <= 100, !parts.contains(where: { part in
            let name = String(decoding: part, as: UTF8.self).unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
            return String(String.UnicodeScalarView(name)).lowercased() == ".git"
        }), let name = parts.last, let dot = name.lastIndex(of: UInt8(ascii: ".")),
        extensions.contains(String(decoding: name[(dot + 1)...], as: UTF8.self).lowercased()) else { return nil }
        return PicturePath(parts: parts)
    }

    // MARK: - Reading

    /// What one side's document shows.
    struct Side: Sendable {
        /// By address. Those that aren't pictures beside the document are left out.
        var pictures: [ExactText: MarkdownPicture] = [:]
        /// Where they are on disk, to notice when one is replaced.
        var files: [ComparisonSource] = []
    }

    /// The pictures at `addresses` in the document `source` holds, from the same folder, commit, or index.
    /// Nil when it has no place to read them from, such as pasted text or a checkpoint. `side` keeps what
    /// wasn't read on one side from counting as the same on the other.
    static func read(_ addresses: [String], in source: ComparisonSource, side: String) -> Side? {
        let document: String
        switch source {
        case .file(let url): document = url.lastPathComponent
        case .workingCopy(_, let path): document = path
        case .gitBlob(_, _, let path, _):
            guard source.checkpointFile == nil else { return nil }
            document = path
        case .symlink, .text: return nil
        case .empty: return Side()
        }
        var places: [ExactText: PicturePath] = [:]
        var seen: Set<PicturePath> = []
        var paths: [PicturePath] = []
        for address in addresses where places[ExactText(address)] == nil {
            guard let path = path(address, from: document) else { continue }
            places[ExactText(address)] = path
            if seen.insert(path).inserted, paths.count < maximumCount { paths.append(path) }
        }
        var reader = Reader(side: side)
        switch source {
        case .file(let url): reader.readFiles(paths, in: url.deletingLastPathComponent(), repository: nil)
        case .workingCopy(let repo, _): reader.readFiles(paths, in: repo, repository: repo)
        case .gitBlob(let repo, let ref, _, _): reader.readBlobs(paths, at: ref, in: GitRepository(url: repo))
        case .symlink, .text, .empty: break
        }
        return Side(pictures: places.mapValues { reader.pictures[$0] ?? reader.unread($0) }, files: reader.files)
    }

    private struct Reader {
        let side: String
        var pictures: [PicturePath: MarkdownPicture] = [:]
        var files: [ComparisonSource] = []
        private var shown = MarkdownPicture.maximumTotalBytes
        private var left = MarkdownPicture.maximumTotalReadBytes

        init(side: String) { self.side = side }

        /// Never the same as on the other side, so that what wasn't looked at isn't taken for unchanged.
        func unread(_ path: PicturePath) -> MarkdownPicture { MarkdownPicture(id: "unread \(side) \(path.text)") }

        static let missing = MarkdownPicture(id: "missing")

        private mutating func add(_ picture: MarkdownPicture, at path: PicturePath) {
            var picture = picture
            if let count = picture.data?.count {
                if count > MarkdownPicture.maximumBytes || count > shown { picture.data = nil } else { shown -= count }
            }
            pictures[path] = picture
        }

        mutating func readFiles(_ paths: [PicturePath], in folder: URL, repository: URL?) {
            for path in paths {
                if Task.isCancelled { return }
                let file = ContainedFile.read(path, in: folder.path, keeping: min(MarkdownPicture.maximumBytes, shown),
                                              limit: min(MarkdownPicture.maximumReadBytes, left), inRepository: repository != nil)
                switch file {
                case .file(let data, let hash, let size):
                    left -= size
                    add(data.map { MarkdownPicture($0, hash: hash) } ?? MarkdownPicture(id: "sha256 \(hash.text)"), at: path)
                case .link(let destination):
                    // As git stores a link.
                    add(MarkdownPicture(id: MarkdownPicture(destination).id), at: path)
                // Git keeps no other kind of item, so a commit has nothing there.
                case .missing, .outside, .notAFile: add(Self.missing, at: path)
                case .notRead(let state): add(MarkdownPicture(id: "unread \(side) \(state)"), at: path)
                }
                // Watching a path goes where its folders lead, so one that leads out isn't watched.
                if file == .outside { continue }
                files.append(repository.map { .workingCopy(repo: $0, path: path.text) }
                    ?? .symlink(folder.appendingPathComponent(path.text)))
            }
        }

        mutating func readBlobs(_ paths: [PicturePath], at ref: String, in repository: GitRepository) {
            guard let blobs = try? repository.storedBlobs(at: ref, paths: paths.map(\.text), limit: MarkdownPicture.maximumReadBytes,
                                                          totalLimit: left, { index, data in
                let picture = MarkdownPicture(data)
                add(picture, at: paths[index])
            }) else { return }
            for (index, path) in paths.enumerated() where pictures[path] == nil && blobs[index] == .missing {
                add(Self.missing, at: path)
            }
        }
    }
}

/// A path inside a folder, by the bytes of its names.
struct PicturePath: Hashable, Sendable {
    var parts: [Data]

    var text: String { String(decoding: Array(parts.joined(separator: [UInt8(ascii: "/")])), as: UTF8.self) }
}

/// SHA-256, fed piece by piece.
struct PictureHash: Equatable {
    #if canImport(CryptoKit)
    private var hash = SHA256()

    mutating func update(_ data: Data) { hash.update(data: data) }

    var text: String { hash.finalize().map { String(format: "%02x", $0) }.joined() }
    #else
    private var bytes = Data()

    mutating func update(_ data: Data) { bytes.append(data) }

    var text: String { bytes.base64EncodedString() }
    #endif

    static func == (lhs: PictureHash, rhs: PictureHash) -> Bool { lhs.text == rhs.text }
}

/// Reads a file inside a folder without ever leaving it.
enum ContainedFile {
    enum Result: Equatable {
        /// The bytes are left out of a file larger than asked for.
        case file(Data?, PictureHash, size: Int)
        case missing
        /// Past a link or a nested repository. Git has nothing there either.
        case outside
        /// A link, with where it goes. It isn't followed.
        case link(Data)
        case notAFile
        /// Too large, only in the cloud, or unreadable, with something that changes when the file does.
        case notRead(String)
    }

    /// Opens each folder on the way from the one before it, following no link, so that a link put there
    /// while this runs can't lead out either. `folder` itself is the one the person opened.
    static func read(_ path: PicturePath, in folder: String, keeping kept: Int, limit: Int, inRepository: Bool) -> Result {
        // One name each: a slash or a zero inside one would take the system elsewhere.
        guard let name = path.parts.last, path.parts.allSatisfy({ part in
            !part.isEmpty && !part.contains(0) && !part.contains(UInt8(ascii: "/")) && !part.elementsEqual("..".utf8)
        }) else { return .outside }
        var directory = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return .notRead("folder") }
        defer { close(directory) }
        for part in path.parts.dropLast() {
            let next = withName(part) { openat(directory, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard next >= 0 else {
                return errno == ENOENT ? .missing : [ENOTDIR, ELOOP].contains(errno) ? .outside : .notRead("folder")
            }
            close(directory)
            directory = next
            guard inRepository else { continue }
            var status = stat()
            if fstatat(directory, ".git", &status, AT_SYMLINK_NOFOLLOW) == 0 { return .outside }
            if !isNamed(part, directory) { return .missing }
        }
        // Looked at before it is opened: opening a pipe or a device can have effects of its own.
        var status = stat()
        guard withName(name, { fstatat(directory, $0, &status, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            return errno == ENOENT ? .missing : .notRead("file")
        }
        if status.st_mode & S_IFMT == S_IFLNK {
            var destination = [UInt8](repeating: 0, count: Int(PATH_MAX))
            let count = destination.withUnsafeMutableBytes { bytes in
                withName(name) { readlinkat(directory, $0, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count) }
            }
            return count < 0 ? .notRead("link") : .link(Data(destination.prefix(count)))
        }
        if let refusal = refusal(status, limit: limit) { return refusal }
        let file = withName(name) { openat(directory, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard file >= 0 else { return .notRead("file") }
        defer { close(file) }
        guard fstat(file, &status) == 0 else { return .notRead("file") }
        if let refusal = refusal(status, limit: limit) { return refusal }
        if inRepository, !isNamed(name, file) { return .missing }
        var hash = PictureHash()
        var data: Data? = Data()
        var size = 0
        // One buffer for the whole file: on a Mac a `FileHandle`'s pieces stay in memory until all is read.
        var buffer = Data(count: 1 << 20)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                var count = systemRead(file, bytes)
                while count < 0, errno == EINTR { count = systemRead(file, bytes) }
                return count
            }
            guard !Task.isCancelled, count >= 0 else { return .notRead("file") }
            if count == 0 { return .file(data, hash, size: size) }
            let piece = buffer.prefix(count)
            size += piece.count
            guard size <= limit else { return .notRead("\(size)") }
            hash.update(piece)
            if size <= kept { data?.append(piece) } else { data = nil }
        }
    }

    private static func systemRead(_ file: Int32, _ bytes: UnsafeMutableRawBufferPointer) -> Int {
        #if canImport(Darwin)
        Darwin.read(file, bytes.baseAddress, bytes.count)
        #else
        Glibc.read(file, bytes.baseAddress, bytes.count)
        #endif
    }

    private static func withName<T>(_ name: Data, _ body: (UnsafePointer<CChar>) -> T) -> T {
        (name.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    private static func refusal(_ status: stat, limit: Int) -> Result? {
        guard status.st_mode & S_IFMT == S_IFREG else { return .notAFile }
        #if canImport(Darwin)
        // Reading a file that is only in iCloud would download it.
        let isInCloud = status.st_flags & UInt32(SF_DATALESS) != 0
        let changed = status.st_mtimespec.tv_sec
        #else
        let isInCloud = false
        let changed = status.st_mtim.tv_sec
        #endif
        return isInCloud || status.st_size > limit ? .notRead("\(status.st_ino) \(status.st_size) \(changed)") : nil
    }

    /// Whether an open file has just this name. Most Macs find `a.png` as `A.PNG` too, where git has no such file.
    private static func isNamed(_ name: Data, _ file: Int32) -> Bool {
        #if canImport(Darwin)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &path) == 0 else { return true }
        let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard let last = bytes.split(separator: UInt8(ascii: "/")).last else { return true }
        // Equal however its accents are written, which git evens out on a Mac. A file with several names
        // (hard links) can come back under another one altogether.
        let real = String(decoding: last, as: UTF8.self), asked = String(decoding: name, as: UTF8.self)
        return real == asked || real.lowercased() != asked.lowercased()
        #else
        return true
        #endif
    }
}

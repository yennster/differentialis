import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A program a repository's own configuration names, which git (or Git LFS) would run while the app
/// reads the repository. Or a place outside its git directory that a download would write to
/// (`RepositoryWrites`), which is asked about the same way.
struct RepositoryProgram: Codable, Hashable, Sendable {
    /// The configuration key, such as `filter.assets.clean`, or `outsidePrefix` and what leads outside.
    var setting: String
    /// Its value: a shell command, or the place.
    var command: String

    /// No configuration key can start with it.
    static let outsidePrefix = "outside:"
    var isOutsidePlace: Bool { setting.utf8.starts(with: Self.outsidePrefix.utf8) }

    // Byte for byte: `String` also calls differently composed text equal, which a shell doesn't.
    static func == (a: Self, b: Self) -> Bool {
        a.setting.utf8.elementsEqual(b.setting.utf8) && a.command.utf8.elementsEqual(b.command.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(setting.utf8))
        hasher.combine(Data(command.utf8))
    }

    /// What the program is for, as the trust dialog names it.
    var title: String {
        if isOutsidePlace {
            let place = setting.dropFirst(Self.outsidePrefix.count)
            return place == "config" ? "Settings file" : place.hasPrefix("lfs") ? "Git LFS files" : "Downloads"
        }
        let key = ConfigurationKey(Data(setting.utf8))
        func named(_ kind: String) -> String { key.subsection.isEmpty ? kind : "\(kind) “\(key.subsection)”" }
        switch (key.section, key.name) {
        case ("filter", _): return named("Filter")
        case ("lfs", "args"): return named("Git LFS arguments")
        case ("lfs", _): return named("Git LFS")
        case ("remote", _): return named("Download")
        case ("credential", _): return named("Sign-in")
        case ("alias", _): return "Alias “\(key.aliasName)”"
        case ("core", "sshcommand"): return "SSH"
        case ("core", "askpass"): return "Password prompt"
        case ("core", "gitproxy"): return "Proxy"
        default: return setting
        }
    }

    /// `text` with every character that could hide or reorder part of it (line breaks, invisible and
    /// right-to-left marks, odd spaces) written as its code, so what's shown is what would run.
    static func visible(_ text: String) -> String {
        text.unicodeScalars.reduce(into: "") { result, scalar in
            let hides: Bool = switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse, .surrogate: true
            case .spaceSeparator: scalar != " "
            default: scalar.properties.isDefaultIgnorableCodePoint
            }
            if hides { result += scalar.escaped(asASCII: true) } else { result.unicodeScalars.append(scalar) }
        }
    }
}

/// Every program one repository names, and where trust in them holds.
struct RepositoryProgramSet: Codable, Hashable, Sendable {
    /// The working tree's root (the git directory when there is none). It is part of what's trusted, as
    /// a command can name a script in it: another folder can point at a trusted repository's git directory.
    var folder: String
    /// The git directory that holds the configuration, shared by linked worktrees.
    var gitDirectory: String
    var programs: [RepositoryProgram]

    /// Where the set applies, byte for byte.
    struct Place: Hashable { var folder: Data, gitDirectory: Data }
    var place: Place { Place(folder: Data(folder.utf8), gitDirectory: Data(gitDirectory.utf8)) }
}

/// Programs to ask the person about, all kept off while running git in the repository at `url`.
struct RepositoryTrustRequest: Identifiable, Sendable {
    struct Row: Hashable, Sendable { var title: String, command: String }

    let id = UUID()
    let url: URL
    let sets: [RepositoryProgramSet]

    var name: String { RepositoryProgram.visible(url.lastPathComponent) }

    var question: String {
        let programs = sets.flatMap(\.programs)
        guard programs.contains(where: \.isOutsidePlace) else { return "Let “\(name)” run its own programs?" }
        return programs.allSatisfy(\.isOutsidePlace) ? "Let “\(name)” write outside its folder?"
            : "Let “\(name)” run its own programs and write outside its folder?"
    }

    /// One row per command. A submodule's says where it is, as a relative command differs there.
    var rows: [Row] {
        var seen: Set<Row> = []
        let root = url.resolvingSymlinksInPath().path
        return sets.flatMap { set -> [Row] in
            let folder = URL(fileURLWithPath: set.folder).resolvingSymlinksInPath()
            let place = folder.path == root ? "" : " in \(folder.lastPathComponent)"
            return set.programs.map {
                Row(title: RepositoryProgram.visible($0.title + place), command: RepositoryProgram.visible($0.command))
            }
        }
        .filter { seen.insert($0).inserted }
    }
}

/// `section.subsection.name`, where the subsection can hold dots. Split as bytes, as git does: a `String`
/// joins a dot to a combining mark after it.
private struct ConfigurationKey {
    var section: String
    var subsection = ""
    var name = ""

    init(_ key: Data) {
        let dot = UInt8(ascii: ".")
        func text(_ bytes: Data) -> String { String(decoding: bytes, as: UTF8.self) }
        guard let first = key.firstIndex(of: dot), let last = key.lastIndex(of: dot) else {
            section = text(key).lowercased()
            return
        }
        section = text(key[..<first]).lowercased()
        name = text(key[(last + 1)...]).lowercased()
        if first < last { subsection = text(key[(first + 1)..<last]) }
    }

    /// Whether `key`, as git lists it, is this one. A subsection can be empty (`[lfs ""]`), which makes it another setting.
    static func isPlain(_ key: Data, _ name: String) -> Bool { key == Data(name.utf8) }

    /// `alias.x`, or `alias.x.command` in newer versions of git.
    var aliasName: String { subsection.isEmpty ? name : subsection }
}

/// The index of a repository several people share (`core.sharedRepository`), while git runs. One that git
/// puts in its place gets the permissions the old one had, so the others can still read it. Git isn't told about
/// the setting (`GitRepository.safeConfiguration`): it would pass it on to Git LFS, other programs, and submodules,
/// which can write in the person's other folders, and it changes permissions by path, which can lead to any file.
/// The setting doesn't say which permissions to give, as someone could swap folders between reading it and here:
/// whichever folder this is, its index stays as open as it was.
final class SharedIndex {
    /// With the modification date, as a new file can get the number of one just deleted.
    private struct Identity: Equatable { var device: dev_t, number: ino_t, seconds: Int, nanoseconds: Int }

    private struct Directory: Hashable { var device: dev_t, number: ino_t }

    /// The permissions in every directory where git runs now, and how many runs there are. One that starts
    /// between another's new index and its permissions would otherwise take the wrong ones for the old index's.
    private static let runs = Runs()
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [Directory: (permissions: mode_t, count: Int)] = [:]

        func start(in directory: Directory, read: () -> mode_t?) -> mode_t? {
            lock.withLock {
                guard let permissions = known[directory]?.permissions ?? read() else { return nil }
                known[directory, default: (permissions, 0)].count += 1
                return permissions
            }
        }

        func end(in directory: Directory) {
            lock.withLock {
                known[directory]?.count -= 1
                if known[directory]?.count == 0 { known[directory] = nil }
            }
        }
    }

    /// Kept open, since another folder can take its place.
    private let directory: Int32
    private var run: Directory?
    /// The old index's, but the owner can always read and write, and nobody outside the group can write.
    private var permissions: mode_t = 0
    private var old: [String: Identity] = [:]

    /// Whether a value of the setting, or nil for a setting without one, shares the repository.
    static func isShared(setting: Data?) -> Bool {
        guard let setting else { return true }
        let text = String(decoding: setting, as: UTF8.self).lowercased()
        return !["", "umask", "false", "no", "off"].contains(text) && Int(text) != 0
    }

    /// Fails when there is no index to keep the permissions of.
    init?(gitDirectory: String) {
        directory = open(gitDirectory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard directory >= 0, fstat(directory, &info) == 0, let files = files() else { return nil }
        let place = Directory(device: info.st_dev, number: info.st_ino)
        guard let permissions = Self.runs.start(in: place, read: {
            guard fstatat(directory, "index", &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return info.st_mode & 0o664 | 0o600
        }) else { return nil }
        self.permissions = permissions
        run = place
        old = files
    }

    deinit {
        if let run { Self.runs.end(in: run) }
        if directory >= 0 { close(directory) }
    }

    /// The index, and the files a split index lists changes to.
    private func files() -> [String: Identity]? {
        let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        guard let listing = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(listing) }
        var files: [String: Identity] = [:]
        while let entry = readdir(listing) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingCString: $0) }
            }
            guard let name, name == "index" || name.hasPrefix("sharedindex.") else { continue }
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            #if canImport(Darwin)
            let modified = info.st_mtimespec
            #else
            let modified = info.st_mtim
            #endif
            files[name] = Identity(device: info.st_dev, number: info.st_ino, seconds: modified.tv_sec, nanoseconds: modified.tv_nsec)
        }
        return files
    }

    /// Gives the permissions to every file put there since. Each has to be an index of the person's with no
    /// other name, and is opened first, never through a link.
    func keepPermissions() {
        for (name, identity) in files() ?? [:] where old[name] != identity {
            let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { continue }
            defer { close(file) }
            var info = stat()
            var signature = [UInt8](repeating: 0, count: 4)
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
                  read(file, &signature, 4) == 4, signature == Array("DIRC".utf8) else { continue }
            _ = fchmod(file, permissions)
        }
    }
}

/// Settings that tell Git LFS which folder to use in one repository alone. A plain `lfs.storage` in the environment
/// would hold wherever Git LFS runs git: in submodules, and in a remote on the same Mac, where it would look for
/// the remote's files in the wrong folder. Git takes a setting for one git directory only by including a file, and
/// the files go away with this object.
final class LFSStorageSettings {
    struct Storage {
        var gitDirectory: String
        var folder: String
    }

    private let folder: URL
    /// The file for git to include, whichever repository it runs in.
    var file: String { folder.appendingPathComponent("settings").path }

    init?(_ storages: [Storage], in temporaryFolder: URL = FileManager.default.temporaryDirectory) {
        folder = temporaryFolder.appendingPathComponent("lfs-storage-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var settings = Data()
            for (index, storage) in storages.enumerated() {
                settings += Data("[includeIf \"gitdir:".utf8) + Self.quoted(Self.pattern(for: storage.gitDirectory)) + Data("\"]\n\tpath = \(index)\n".utf8)
                try (Data("[lfs]\n\tstorage = \"".utf8) + Self.quoted(Data(storage.folder.utf8)) + Data("\"\n".utf8))
                    .write(to: folder.appendingPathComponent("\(index)"))
            }
            try settings.write(to: URL(fileURLWithPath: file))
        } catch {
            return nil
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func escaped(_ text: Data, _ characters: String) -> Data {
        Data(text.flatMap { characters.utf8.contains($0) ? [UInt8(ascii: "\\"), $0] : [$0] })
    }

    private static func quoted(_ text: Data) -> Data { escaped(text, "\"\\") }

    /// A pattern that matches only `path`, or one with another character for a line break, which can't be written there.
    static func pattern(for path: String) -> Data {
        Data(escaped(Data(path.utf8), "*?[\\").map { $0 == 0x0A ? UInt8(ascii: "?") : $0 })
    }
}

/// One repository's configuration, as far as running programs goes.
struct RepositoryConfiguration {
    /// Programs to ask about: those the repository itself names. The same ones in the person's own
    /// (global or system) configuration don't count.
    private(set) var programs: [RepositoryProgram] = []
    /// Every filter's name, whoever defined it.
    private(set) var filters: Set<Data> = []
    /// Git LFS's filters, when the repository's settings would have them run a program but it has never
    /// used Git LFS. They go off without a question, which would come up in every repository with, say,
    /// its own SSH key once Git LFS is installed.
    private(set) var filtersToKeepOff: Set<Data> = []
    /// Hooks the repository's settings define. They never run, trusted or not.
    private(set) var hooks: Set<Data> = []
    /// URLs the repository's settings have git save cookies for, and when they name a cookie file, the ones
    /// anyone's settings do: never saved, trusted or not. Git prefers these to the plain setting, which `GitRepository` turns off.
    private(set) var cookieURLs: Set<Data> = []
    /// Where the settings say the working tree is, relative to the git directory.
    private(set) var workTree: String?
    /// Whether git downloads objects it finds missing.
    private(set) var canDownload = false
    /// Git LFS's filters, whoever defined them.
    private(set) var lfsFilters: Set<Data> = []
    /// Where settings put Git LFS's files, and whether they are the repository's.
    private(set) var lfsStorage: String?
    private(set) var ownsLFSStorage = false
    /// Whether `core.sharedRepository` lets other people use the repository.
    private(set) var isShared = false
    /// The files the settings came from.
    private(set) var origins: Set<String> = []
    /// The files the repository's own settings include, and the file that includes each.
    private(set) var includes: [(path: String, from: String)] = []

    /// Parses `git config --list -z --show-scope --show-origin`: a scope, an origin, then `key LF value`
    /// (or a bare key). `usedLFS` is whether the repository has files from Git LFS. Throws for a
    /// command that isn't valid text, which couldn't be shown.
    init(listing: Data, usedLFS: Bool) throws {
        struct Setting { var key: ConfigurationKey, fullKey: Data, value: Data }
        var own: [Setting] = []
        var personal: Set<Data> = []
        var personalCookieURLs: Set<Data> = []
        var namesCookieFile = false
        let tokens = listing.split(separator: 0, omittingEmptySubsequences: false)
        guard tokens.count % 3 == 1 else { throw GitError.commandFailed("The repository’s settings can’t be read.") }
        for index in stride(from: 0, to: tokens.count - 1, by: 3) {
            let scope = String(decoding: tokens[index], as: UTF8.self)
            guard scope != "command" else { continue }
            let origin = String(decoding: tokens[index + 1], as: UTF8.self)
            let file = origin.hasPrefix("file:") ? String(origin.dropFirst("file:".count)) : ""
            if !file.isEmpty { origins.insert(file) }
            let entry = Data(tokens[index + 2])
            let end = entry.firstIndex(of: 0x0A) ?? entry.endIndex
            let fullKey = Data(entry[..<end]), value = Data(entry[end...].dropFirst())
            let key = ConfigurationKey(fullKey)
            if key.section == "filter" {
                let name = Data(fullKey.dropFirst("filter.".count).dropLast(key.name.utf8.count + 1))
                filters.insert(name)
                if String(decoding: value, as: UTF8.self).lowercased().contains("lfs") { lfsFilters.insert(name) }
            }
            // Any of these makes git download objects it finds missing.
            if (key.section == "remote" && ["promisor", "partialclonefilter"].contains(key.name))
                || (key.section == "extensions" && key.name == "partialclone") { canDownload = true }
            let savesCookiesFor = key.section == "http" && key.name == "savecookies" && !key.subsection.isEmpty
                ? Data(fullKey.dropFirst("http.".count).dropLast(key.name.utf8.count + 1)) : nil
            let isPersonal = scope == "system" || scope == "global"
            if ConfigurationKey.isPlain(fullKey, "core.sharedrepository") {
                isShared = SharedIndex.isShared(setting: end < entry.endIndex ? value : nil)
            }
            // One without a value changes nothing for Git LFS.
            if ConfigurationKey.isPlain(fullKey, "lfs.storage") && end < entry.endIndex {
                lfsStorage = String(decoding: value, as: UTF8.self)
                ownsLFSStorage = !isPersonal
            }
            if isPersonal {
                personal.insert(entry)
                if let savesCookiesFor { personalCookieURLs.insert(savesCookiesFor) }
            } else {
                own.append(Setting(key: key, fullKey: fullKey, value: value))
                if key.section == "hook" { hooks.insert(Data(fullKey.dropFirst("hook.".count).dropLast(key.name.utf8.count + 1))) }
                if let savesCookiesFor { cookieURLs.insert(savesCookiesFor) }
                if key.section == "http" && key.name == "cookiefile" { namesCookieFile = true }
                if ConfigurationKey.isPlain(fullKey, "core.worktree") { workTree = String(decoding: value, as: UTF8.self) }
                if (key.section == "include" || key.section == "includeif") && key.name == "path" {
                    includes.append((String(decoding: value, as: UTF8.self), file))
                }
            }
        }
        if namesCookieFile { cookieURLs.formUnion(personalCookieURLs) }

        // An alias can stand in for a helper that isn't installed, and lead to another alias.
        let aliasesHelper = own.contains {
            $0.key.section == "alias" && $0.key.aliasName.lowercased().hasPrefix("credential-")
        }
        let hasLFS = !lfsFilters.isEmpty
        // Git LFS before 3.8 reads settings a line at a time, up to the first equals sign, so one setting
        // can pass for another there.
        if own.contains(where: {
            $0.value.contains(0x0A) || ($0.fullKey.contains(UInt8(ascii: "=")) && !["branch", "submodule"].contains($0.key.section))
        }) { filtersToKeepOff = lfsFilters }
        var seen: Set<RepositoryProgram> = []
        for setting in own where !setting.value.isEmpty && !personal.contains(setting.fullKey + [0x0A] + setting.value) {
            let value = String(decoding: setting.value, as: UTF8.self)
            if setting.key.section == "filter" {
                guard ["clean", "smudge", "process"].contains(setting.key.name) else { continue }
            } else {
                let connects = Self.namesConnectionProgram(setting.key, value: value)
                    || (aliasesHelper && setting.key.section == "alias")
                guard connects || (hasLFS && Self.namesLFSProgram(setting.key)) else { continue }
                if !(connects && canDownload) {
                    guard hasLFS else { continue }
                    guard usedLFS else {
                        filtersToKeepOff = lfsFilters
                        continue
                    }
                }
            }
            guard let command = String(validating: setting.value, as: UTF8.self),
                  let key = String(validating: setting.fullKey, as: UTF8.self) else {
                throw GitError.commandFailed("The repository’s settings name a program in text that can’t be shown, so it can’t be allowed to run.")
            }
            let program = RepositoryProgram(setting: key, command: command)
            if seen.insert(program).inserted { programs.append(program) }
        }
    }

    private static func namesLFSProgram(_ key: ConfigurationKey) -> Bool {
        let kind = key.subsection.lowercased()
        return key.section == "lfs"
            && ((kind.hasPrefix("extension.") && ["clean", "smudge"].contains(key.name))
                || (kind.hasPrefix("customtransfer.") && ["path", "args"].contains(key.name)))
    }

    /// Settings that name a program git or Git LFS runs to download something, or git runs to tidy up
    /// afterwards. Programs named by a remote's URL never run (`RepositoryTrust.allowedProtocols`).
    private static func namesConnectionProgram(_ key: ConfigurationKey, value: String) -> Bool {
        switch key.section {
        case "core": return ["sshcommand", "gitproxy", "askpass", "alternaterefscommand"].contains(key.name)
        case "remote": return key.name == "uploadpack" && value != "git-upload-pack"
        case "gc": return key.name == "recentobjectshook"
        case "http": return key.name == "sslengine"
        case "credential": return key.name == "helper" && !isInstalledHelper(value)
        default: return false
        }
    }

    /// A bare name is a helper installed with git (or an alias, which is asked about); anything else can
    /// be a shell command or have it write somewhere. `store` keeps passwords in a plain file.
    private static func isInstalledHelper(_ value: String) -> Bool {
        value.lowercased() != "store" && value.wholeMatch(of: /[A-Za-z0-9-]+|cache --timeout[= ][0-9]+/) != nil
    }
}

/// Which repositories may run the programs their own configuration names. Every git run asks
/// (`GitRepository.runData`), so until the person trusts a repository its filters are off (files compare
/// as git stores them) and git downloads nothing for it. Trust covers the exact commands in that folder:
/// a changed or added one turns them all off again. It doesn't cover what a script named by a command
/// contains. What can't be checked doesn't run: the git command fails instead.
final class RepositoryTrust: @unchecked Sendable {
    /// Task-local so that a test can use its own.
    @TaskLocal static var shared = RepositoryTrust(fileURL: defaultFileURL)

    /// Where git runs in a repository, and with which variables, when the app or another git starts it there.
    private struct Start {
        var folder: String
        var variables: [String: String]
    }

    private struct Inspection {
        /// The repository's own set first, then its submodules' when there's something to look for.
        var sets: [(set: RepositoryProgramSet, writes: RepositoryWrites, start: Start)] = []
        var filters: Set<Data> = []
        var filtersToKeepOff: Set<Data> = []
        var hooks: Set<Data> = []
        var cookieURLs: Set<Data> = []
        /// The git directory, if several people share it.
        var sharedDirectory: String?
        /// Something couldn't be looked into, so everything stays off whatever is trusted.
        var isIncomplete = false
        /// Why git may only run commands that don't look for changes, such as a submodule that can't be checked.
        var uncheckedChanges: String?
        /// The state of every file the answer was read from; nil when they can't all be told.
        var evidence: [String: FileState]? = [:]
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private let keepsEveryAnswer: Bool
    private let temporaryFolder: URL
    let listings: FolderListings
    private var trusted: [RepositoryProgramSet.Place: Set<RepositoryProgram>] = [:]
    private var declined: Set<RepositoryProgramSet.Place> = []
    private var inspections: [Data: Inspection] = [:]
    /// The folders for Git LFS found to hold since the last inspection, and how many inspections there were.
    private var checkedStorages: Set<[Data]> = []
    private var inspectionCount = 0
    private var stopped: Set<Data> = []
    private var observer: (@Sendable (URL, [RepositoryProgramSet]) -> Void)?

    /// With no file, trust is forgotten when the app quits. `keepsEveryAnswer` is for tests of noticing a
    /// change: otherwise an answer isn't kept when a file it came from has only just changed.
    init(fileURL: URL?, keepsEveryAnswer: Bool = false, temporaryFolder: URL = FileManager.default.temporaryDirectory) {
        self.temporaryFolder = temporaryFolder
        self.fileURL = fileURL
        self.keepsEveryAnswer = keepsEveryAnswer
        listings = FolderListings(keepsEveryAnswer: keepsEveryAnswer)
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let sets = try? JSONDecoder().decode([LenientDecodable<RepositoryProgramSet>].self, from: data) else {
            let backup = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            return
        }
        for set in sets.compactMap(\.value) { trusted[set.place, default: []].formUnion(set.programs) }
    }

    private static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Differentialis/trusted-repositories.json")
    }

    /// Calls `observer`, off the main actor, whenever a git run had to keep programs off that the person
    /// hasn't been asked about. That covers every way into a repository, and a command that changes later.
    func observeBlocked(_ observer: @escaping @Sendable (URL, [RepositoryProgramSet]) -> Void) {
        lock.withLock { self.observer = observer }
    }

    /// Those of `sets` that are off and that the person hasn't answered for.
    func unanswered(_ sets: [RepositoryProgramSet]) -> [RepositoryProgramSet] {
        lock.withLock { sets.filter { !isTrusted($0) && !declined.contains($0.place) } }
    }

    /// Lets these repositories run exactly these programs.
    func trust(_ sets: [RepositoryProgramSet]) {
        lock.withLock {
            for set in sets { trusted[set.place, default: []].formUnion(set.programs) }
            save()
        }
    }

    /// Keeps everything these repositories name off, without asking again until the app is next started.
    func keepOff(_ sets: [RepositoryProgramSet]) {
        lock.withLock { declined.formUnion(sets.map(\.place)) }
    }

    /// Keeps every download and filter off in `repository` until the app is next started, whatever is trusted:
    /// one of them kept starting more programs.
    func stopPrograms(in repository: GitRepository) throws {
        guard let place = try inspect(repository).sets.first?.set.place else { return }
        _ = lock.withLock { stopped.insert(place.gitDirectory) }
    }

    func hasStoppedPrograms(in repository: GitRepository) -> Bool {
        guard let sets = try? inspect(repository).sets else { return false }
        return hasStoppedPrograms(sets.map(\.set))
    }

    /// Also when it was a submodule, opened on its own.
    private func hasStoppedPrograms(_ sets: [RepositoryProgramSet]) -> Bool {
        lock.withLock { sets.contains { stopped.contains($0.place.gitDirectory) } }
    }

    /// The environment to run git with. Until the person trusts a repository that names programs, it
    /// keeps them from running. Throws when that can't be done for `arguments`.
    func environment(for repository: GitRepository, running arguments: [String] = []) throws -> [String: String] {
        try prepare(repository, running: arguments).environment
    }

    /// `environment`, and the git directory when several people share it and git may replace the index there running
    /// `arguments`: only `git diff` does, to save the file times it looked up. The environment names files that
    /// go away with `storageSettings`, so keep it until git is done.
    func prepare(_ repository: GitRepository, running arguments: [String]) throws
        -> (environment: [String: String], sharedDirectory: String?, storageSettings: LFSStorageSettings?) {
        var inspection = try inspect(repository)
        // Looked for every time: what a download adds to these folders would otherwise mean a new inspection.
        var storages: [LFSStorageSettings.Storage] = []
        var expected: [(start: Start, folder: String?)] = []
        let sets = inspection.sets.compactMap { found -> RepositoryProgramSet? in
            let writes = found.writes
            var set = found.set
            do {
                let outside = try writes.outsidePlaces(listings: listings)
                set.programs += outside.places
                if let folder = outside.lfsStorage { storages.append(.init(gitDirectory: writes.gitDirectory, folder: folder)) }
                if writes.usesLFS { expected.append((found.start, outside.lfsStorage ?? writes.lfsStorage)) }
            } catch { inspection.isIncomplete = true }
            return set.programs.isEmpty ? nil : set
        }
        let storageSettings = storages.isEmpty ? nil : LFSStorageSettings(storages, in: temporaryFolder)
        if !storages.isEmpty, !holds(storageSettings, expected) { inspection.isIncomplete = true }
        let blocked = lock.withLock { sets.filter { !isTrusted($0) } }
        let unasked = unanswered(blocked)
        if !unasked.isEmpty { lock.withLock { observer }?(repository.url, unasked) }
        if let reason = inspection.uncheckedChanges, !Self.staysOutOfSubmodules(arguments) {
            throw GitError.commandFailed(reason)
        }
        let isBlocked = hasStoppedPrograms(inspection.sets.map(\.set)) || !blocked.isEmpty || inspection.isIncomplete || inspection.uncheckedChanges != nil
        var environment = isBlocked ? Self.noDownloads : ["GIT_ALLOW_PROTOCOL": Self.allowedProtocols]
        var count = 0
        // Through the environment, since `-c` would split a name at an equals sign.
        func set(_ section: String, _ name: Data, _ values: [(key: String, value: String)]) throws {
            // Foundation may not hand other characters to git as the same bytes.
            guard name.allSatisfy({ $0 < 0x80 }) else {
                throw GitError.commandFailed("The \(section) “\(String(decoding: name, as: UTF8.self))” can’t be turned off because of its name, and it isn’t trusted.")
            }
            for (key, value) in values {
                environment["GIT_CONFIG_KEY_\(count)"] = "\(section).\(String(decoding: name, as: UTF8.self)).\(key)"
                environment["GIT_CONFIG_VALUE_\(count)"] = value
                count += 1
            }
        }
        for name in inspection.hooks.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try set("hook", name, [("enabled", "false")])
        }
        if let storageSettings {
            environment["GIT_CONFIG_KEY_\(count)"] = "include.path"
            environment["GIT_CONFIG_VALUE_\(count)"] = storageSettings.file
            count += 1
        }
        for url in inspection.cookieURLs.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try set("http", url, [("savecookies", "false")])
        }
        // All filters go, as Git LFS from the person's own configuration runs programs the repository's
        // names. `required` would turn a filter that is off into an error.
        for name in (isBlocked ? inspection.filters : inspection.filtersToKeepOff).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try set("filter", name, [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")])
        }
        if count > 0 { environment["GIT_CONFIG_COUNT"] = "\(count)" }
        return (environment, Self.command(in: arguments) == "diff" ? inspection.sharedDirectory : nil, storageSettings)
    }

    /// Whether, with `settings`, git gives Git LFS the expected folder in every repository, and none where none is expected.
    private func holds(_ settings: LFSStorageSettings?, _ expected: [(start: Start, folder: String?)]) -> Bool {
        guard let settings else { return false }
        let key = expected.flatMap { [Data($0.start.folder.utf8), $0.folder.map { Data($0.utf8) + [0] } ?? Data()] }
        let (isKnown, count) = lock.withLock { (checkedStorages.contains(key), inspectionCount) }
        if isKnown { return true }
        let variables = ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "include.path", "GIT_CONFIG_VALUE_0": settings.file]
        for (start, folder) in expected {
            // The same way as for a filter there. With no such setting git says nothing, and the default is for that.
            let answer = try? GitRepository(url: URL(fileURLWithPath: start.folder, isDirectory: true))
                .launch(["config", "--includes", "-z", "--default", "", "--get", "lfs.storage"],
                        environment: Self.noDownloads.merging(variables) { $1 }.merging(start.variables) { $1 })
            guard answer == Data((folder ?? "").utf8) + [0] else { return false }
        }
        lock.withLock { if inspectionCount == count { checkedStorages.insert(key) } }
        return true
    }

    /// Whether anything of the repository's is off right now.
    func isRestricted(_ repository: GitRepository) -> Bool {
        (try? environment(for: repository))?["GIT_ALLOW_PROTOCOL"] != Self.allowedProtocols
    }

    /// Whether git runs `arguments` without looking for changes in submodules, which runs git there.
    private static func staysOutOfSubmodules(_ arguments: [String]) -> Bool {
        guard let command = command(in: arguments) else { return true }
        return ["cat-file", "check-ignore", "config", "diff-tree", "for-each-ref", "hash-object", "log", "ls-files",
                "ls-tree", "merge-base", "rev-parse", "symbolic-ref"].contains(command)
    }

    private static func command(in arguments: [String]) -> String? {
        var rest = arguments[...]
        while let first = rest.first, first.hasPrefix("-") { rest = rest.dropFirst(first == "-c" ? 2 : 1) }
        return rest.first
    }

    /// The transports built into git. Every other one is a program a URL names (`ext::sh …`, or `x://` for
    /// `git-remote-x`), which rewriting rules and old-style remote files could keep out of the dialog, so
    /// none runs, trusted or not.
    private static let allowedProtocols = "http:https:ssh:git:file"

    /// Keeps git from downloading missing objects. The second is for git before 2.45, which doesn't
    /// know the first.
    private static let noDownloads = ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""]

    private func isTrusted(_ set: RepositoryProgramSet) -> Bool {
        trusted[set.place]?.isSuperset(of: set.programs) == true
    }

    private func save() {
        guard let fileURL else { return }
        func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
        let sets = trusted.map { place, programs in
            RepositoryProgramSet(folder: text(place.folder), gitDirectory: text(place.gitDirectory),
                                 programs: programs.sorted { ($0.setting, $0.command) < ($1.setting, $1.command) })
        }.sorted { ($0.folder, $0.gitDirectory) < ($1.folder, $1.gitDirectory) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sets) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Reading the configuration

    private func inspect(_ repository: GitRepository) throws -> Inspection {
        let key = Data(repository.url.path.utf8)
        if let known = lock.withLock({ inspections[key] }), let evidence = known.evidence,
           evidence.allSatisfy({ FileState(of: $0.key) == $0.value }) { return known }
        let started = Date().timeIntervalSince1970
        var inspection = Inspection()
        var visited: Set<RepositoryProgramSet.Place> = []
        try inspect(repository.url, isSubmodule: false, into: &inspection, visited: &visited)
        // The files were looked at after they were read, which only older ones make up for.
        if !keepsEveryAnswer, inspection.evidence?.values.allSatisfy({ $0.isSettled(at: started) }) == false {
            inspection.evidence = nil
        }
        lock.withLock {
            inspections[key] = inspection.evidence == nil ? nil : inspection
            checkedStorages = []
            inspectionCount += 1
        }
        return inspection
    }

    /// Looking for changes, git also runs in each checked-out submodule, with that one's filters. It does
    /// so with `GIT_DIR` set to `.git`, which skips its check of who owns the submodule and can move the
    /// working tree, so submodules are inspected that way too.
    private func inspect(_ url: URL, isSubmodule: Bool, into inspection: inout Inspection,
                         visited: inout Set<RepositoryProgramSet.Place>) throws {
        func git(_ args: [String], in folder: String, _ variables: [String: String]) throws -> Data {
            try GitRepository(url: URL(fileURLWithPath: folder, isDirectory: true))
                .launch(args, environment: Self.noDownloads.merging(variables) { $1 })
        }
        func path(_ data: Data) throws -> String {
            guard let path = String(validating: data.last == 0x0A ? data.dropLast() : data, as: UTF8.self) else {
                throw GitError.commandFailed("“\(url.lastPathComponent)” has a folder whose name isn’t valid text, so its settings can’t be checked.")
            }
            return path
        }
        func joined(_ folder: String, _ name: String) -> String { (folder as NSString).appendingPathComponent(name) }
        func note(_ file: String) { inspection.evidence?[file] = FileState(of: file) }

        let start = isSubmodule ? ["GIT_DIR": ".git"] : [:]
        note(joined(url.path, ".git"))
        // One run answers all three, unless there is no working tree or a path has a line break, which
        // makes more than three lines.
        let answers = (try? git(["rev-parse", "--absolute-git-dir", "--path-format=absolute", "--git-common-dir",
                                 "--show-toplevel"], in: url.path, start))?.split(separator: 0x0A, omittingEmptySubsequences: false) ?? []
        let known = answers.count == 4 && answers[3].isEmpty ? try answers.prefix(3).map { try path(Data($0)) } : nil
        let gitDirectory: String
        do {
            gitDirectory = try known?[0] ?? path(git(["rev-parse", "--absolute-git-dir"], in: url.path, start))
        } catch GitError.commandFailed(let message) where isSubmodule
            ? message.hasPrefix("fatal: not a git repository") : GitRepository.repositoryStatus(failureMessage: message) == .notARepository {
            // Git doesn't enter such a submodule. Elsewhere `git init` may be about to change the answer.
            inspection.evidence = nil
            if !isSubmodule { inspection.isIncomplete = true }
            return
        }
        let common = try known?[1] ?? path(git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: url.path, start))
        let root: String?
        do {
            root = try known?[2] ?? path(git(["rev-parse", "--show-toplevel"], in: url.path, start))
        } catch GitError.commandFailed(let message) where message.contains("must be run in a work tree") {
            root = nil
        }
        let folder = root ?? gitDirectory
        guard visited.insert(RepositoryProgramSet(folder: folder, gitDirectory: gitDirectory, programs: []).place).inserted else { return }
        guard visited.count <= 2_000 else { throw GitError.commandFailed("“\(url.lastPathComponent)” has too many submodules to check.") }

        let usedLFS = [common, gitDirectory].contains {
            RepositoryWrites.isLink(joined($0, "lfs")) || FileManager.default.fileExists(atPath: joined($0, "lfs"))
        }
        let configuration = try RepositoryConfiguration(
            listing: git(["config", "--list", "-z", "--show-scope", "--show-origin"], in: url.path, start), usedLFS: usedLFS)
        inspection.filters.formUnion(configuration.filters)
        inspection.filtersToKeepOff.formUnion(configuration.filtersToKeepOff)
        inspection.hooks.formUnion(configuration.hooks)
        inspection.cookieURLs.formUnion(configuration.cookieURLs)
        if !isSubmodule, configuration.isShared { inspection.sharedDirectory = gitDirectory }
        let usesLFS = !configuration.lfsFilters.isEmpty
        if !usedLFS, RepositoryWrites.leavesFolder(joined(common, "config"), common) {
            inspection.filtersToKeepOff.formUnion(configuration.lfsFilters)
        }
        if !isSubmodule || !configuration.programs.isEmpty || configuration.canDownload || usesLFS {
            inspection.sets.append((
                RepositoryProgramSet(folder: folder, gitDirectory: common, programs: configuration.programs),
                RepositoryWrites(gitDirectory: gitDirectory, commonDirectory: common, downloadsObjects: configuration.canDownload,
                                 usesLFS: usesLFS, hasUsedLFS: usedLFS,
                                 lfsStorage: configuration.lfsStorage, ownsLFSStorage: configuration.ownsLFSStorage),
                Start(folder: url.path, variables: start)))
        }
        // `git diff` saves the file times it looked up in the index, through a link too.
        if !isSubmodule, RepositoryWrites.leavesFolder(joined(gitDirectory, "index"), gitDirectory) {
            inspection.uncheckedChanges = "The index of “\(url.lastPathComponent)” is a link to a file outside its git directory, so its changes can’t be read."
        }
        note(joined(common, "config"))
        note(joined(common, "lfs"))
        for name in ["config.worktree", "commondir", "index", "lfs"] { note(joined(gitDirectory, name)) }
        // A split index is only a list of changes to another file.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: gitDirectory)) ?? [] where name.hasPrefix("sharedindex.") {
            note(joined(gitDirectory, name))
        }
        // Each of these can lead through a link, which could be pointed elsewhere.
        func noteDestination(_ path: String?, from folder: String) {
            guard let path else { return }
            note(path.isAbsolutePath ? path : joined(folder, path))
        }
        func contents(_ file: String) -> String? {
            (try? Data(contentsOf: URL(fileURLWithPath: file))).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
        }
        noteDestination(contents(joined(url.path, ".git")).map { String($0.dropFirst("gitdir: ".count)) }, from: url.path)
        noteDestination(contents(joined(gitDirectory, "commondir")), from: gitDirectory)
        noteDestination(configuration.workTree, from: gitDirectory)
        let home = NSHomeDirectory()
        for personal in [".gitconfig", ".config/git/config"] { note(joined(home, personal)) }
        // Git gives the repository's own files relative to where it runs: here, or the working tree's root.
        let origins = Set(configuration.origins.flatMap { $0.isAbsolutePath ? [$0] : [joined(url.path, $0), joined(folder, $0)] })
        origins.forEach(note)
        // An included file that isn't there yet, or whose condition isn't met yet, can't be watched for.
        for include in configuration.includes {
            let file = include.path.hasPrefix("~/") ? joined(home, String(include.path.dropFirst(2)))
                : include.path.isAbsolutePath ? include.path
                : joined(include.from.pathParts.folder, include.path)
            if !origins.contains(file.isAbsolutePath ? file : joined(folder, file)) { inspection.evidence = nil }
        }

        guard let root else { return }
        let index: Data
        do {
            index = try git(["ls-files", "--stage", "--sparse", "-z"], in: root, ["GIT_DIR": gitDirectory, "GIT_WORK_TREE": root])
        } catch where !isSubmodule {
            inspection.evidence = nil
            inspection.isIncomplete = true   // A damaged index still leaves the history to read.
            return
        }
        for submodule in Self.submodules(in: index) {
            do {
                let path = try Self.checkedPath(submodule)
                let folder = joined(root, path)
                note(joined(folder, ".git"))
                guard FileManager.default.fileExists(atPath: joined(folder, ".git")) else { continue }
                try inspect(URL(fileURLWithPath: folder, isDirectory: true), isSubmodule: true, into: &inspection, visited: &visited)
            } catch GitError.commandFailed(let message) {
                inspection.evidence = nil
                inspection.uncheckedChanges = "The submodule “\(String(decoding: submodule, as: UTF8.self))” can’t be checked for programs it would run. \(message)"
            }
        }
    }

    /// The paths of submodules in `git ls-files --stage -z` output.
    private static func submodules(in listing: Data) -> [Data] {
        let mode = Data("160000 ".utf8)
        return listing.split(separator: 0).filter { $0.starts(with: mode) }.compactMap { record in
            record.firstIndex(of: 0x09).map { Data(record[($0 + 1)...]) }
        }
    }

    /// Git doesn't check the paths in an index it reads, and follows one that leads out of the repository.
    private static func checkedPath(_ bytes: Data) throws -> String {
        guard let path = String(validating: bytes, as: UTF8.self) else {
            throw GitError.commandFailed("Its path isn’t valid text.")
        }
        guard !path.isEmpty, !path.utf8.starts(with: "/".utf8), !path.split(separator: "/").contains("..") else {
            throw GitError.commandFailed("Its path leads out of the repository.")
        }
        return path
    }
}

/// Enough about a path to notice that what reading it gives has changed: the file itself and, through any
/// links, the one it leads to. The status-change time can't be set back, as the modification date can, except on some
/// file servers, by someone who could as well make the change just after it was looked for.
struct FileState: Equatable {
    struct Status: Equatable {
        var isFolder: Bool
        var device: UInt64, number: UInt64, size: Int64, modified: TimeInterval, changed: TimeInterval
    }

    private(set) var link: Status?
    private var target: Status?
    private var changeTimes: ChangeTimes

    /// What a volume's status-change times are worth, best first.
    private enum ChangeTimes: Int { case exact, fromServer, unreliable }

    /// Whether the last change was long enough before `time` that another one can't have the same time: two
    /// seconds on a volume that keeps whole seconds, or on a server, whose clock can differ. Never on a disk that
    /// may not keep that time, such as FAT or exFAT, so what's read there is read again every time.
    func isSettled(at time: TimeInterval) -> Bool {
        changeTimes != .unreliable && [link, target].allSatisfy { status in
            guard let changed = status?.changed else { return true }
            return changed < time - (changeTimes == .exact && changed != changed.rounded(.down) ? 0.05 : 2)
        }
    }

    init(of path: String) {
        link = Self.status(path)
        target = Self.status { stat(path, &$0) }
        let times = [path, path.pathParts.folder].map(Self.changeTimes)
        changeTimes = times.max { $0.rawValue < $1.rawValue } ?? .unreliable
    }

    private static func changeTimes(at path: String) -> ChangeTimes {
        #if canImport(Darwin)
        var info = statfs()
        // For what isn't there, the folder it would be in tells.
        guard statfs(path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .exact : .unreliable }
        guard info.f_flags & UInt32(MNT_LOCAL) != 0 else { return .fromServer }
        let format = withUnsafeBytes(of: info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ["apfs", "hfs"].contains(format) ? .exact : .unreliable
        #else
        return .exact
        #endif
    }

    /// The path itself, not what a link there leads to.
    static func status(_ path: String) -> Status? { status { lstat(path, &$0) } }

    private static func status(_ read: (inout stat) -> Int32) -> Status? {
        var info = stat()
        guard read(&info) == 0 else { return nil }
        #if canImport(Darwin)
        let modified = info.st_mtimespec, changed = info.st_ctimespec
        #else
        let modified = info.st_mtim, changed = info.st_ctim
        #endif
        func seconds(_ time: timespec) -> TimeInterval { TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9 }
        return Status(isFolder: info.st_mode & S_IFMT == S_IFDIR, device: UInt64(truncatingIfNeeded: info.st_dev), number: UInt64(info.st_ino), size: Int64(info.st_size),
                      modified: seconds(modified), changed: seconds(changed))
    }
}

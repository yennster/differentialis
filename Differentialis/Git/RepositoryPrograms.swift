import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A program a repository's own configuration names, which git (or Git LFS) would run while the app
/// reads the repository.
struct RepositoryProgram: Codable, Hashable, Sendable {
    /// The configuration key, such as `filter.assets.clean`.
    var setting: String
    /// Its value: a shell command.
    var command: String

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
        case ("hook", _): return named("Hook")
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

    /// One row per command, submodules' included.
    var rows: [Row] {
        var seen: Set<Row> = []
        return sets.flatMap(\.programs)
            .map { Row(title: RepositoryProgram.visible($0.title), command: RepositoryProgram.visible($0.command)) }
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

    /// `alias.x`, or `alias.x.command` in newer versions of git.
    var aliasName: String { subsection.isEmpty ? name : subsection }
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
        var canDownload = false
        var lfsFilters: Set<Data> = []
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
            if scope == "system" || scope == "global" {
                personal.insert(entry)
            } else {
                own.append(Setting(key: key, fullKey: fullKey, value: value))
                if (key.section == "include" || key.section == "includeif") && key.name == "path" {
                    includes.append((String(decoding: value, as: UTF8.self), file))
                }
            }
        }

        // An alias can stand in for a helper that isn't installed, and lead to another alias.
        let aliasesHelper = own.contains {
            $0.key.section == "alias" && $0.key.aliasName.lowercased().hasPrefix("credential-")
        }
        let hasLFS = !lfsFilters.isEmpty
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
        case "hook": return key.name == "command"
        case "http": return key.name == "sslengine"
        case "credential": return key.name == "helper" && !isInstalledHelper(value)
        default: return false
        }
    }

    /// A bare name is a helper installed with git (or an alias, which is asked about); anything else can
    /// be a shell command or have it write somewhere.
    private static func isInstalledHelper(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9-]+|cache --timeout[= ][0-9]+/) != nil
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

    private struct Inspection {
        /// The repository's own set first, then its submodules'; ones that name nothing are left out.
        var sets: [RepositoryProgramSet] = []
        var filters: Set<Data> = []
        var filtersToKeepOff: Set<Data> = []
        /// Something couldn't be looked into, so everything stays off whatever is trusted.
        var isIncomplete = false
        /// The state of every file the answer was read from; nil when they can't all be told.
        var evidence: [String: FileState]? = [:]
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private let settlingTime: TimeInterval
    private var trusted: [RepositoryProgramSet.Place: Set<RepositoryProgram>] = [:]
    private var declined: Set<RepositoryProgramSet.Place> = []
    private var inspections: [Data: Inspection] = [:]
    private var observer: (@Sendable (URL, [RepositoryProgramSet]) -> Void)?

    /// With no file, trust is forgotten when the app quits. An answer read from files that changed less
    /// than `settlingTime` ago isn't kept: a later change could leave them looking the same.
    init(fileURL: URL?, settlingTime: TimeInterval = 2) {
        self.fileURL = fileURL
        self.settlingTime = settlingTime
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

    /// The environment to run git with. Until the person trusts a repository that names programs, it
    /// keeps them from running. Throws when that can't be done.
    func environment(for repository: GitRepository) throws -> [String: String] {
        let inspection = try inspect(repository)
        let blocked = lock.withLock { inspection.sets.filter { !isTrusted($0) } }
        let unasked = unanswered(blocked)
        if !unasked.isEmpty { lock.withLock { observer }?(repository.url, unasked) }
        let isBlocked = !blocked.isEmpty || inspection.isIncomplete
        var environment = isBlocked ? Self.noDownloads : ["GIT_ALLOW_PROTOCOL": Self.allowedProtocols]
        var count = 0
        // Through the environment, since `-c` would split a filter's name at an equals sign. All filters
        // go, as Git LFS from the person's own configuration runs programs the repository's names.
        // `required` would turn a filter that is off into an error.
        for name in (isBlocked ? inspection.filters : inspection.filtersToKeepOff).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            // Foundation may not hand other characters to git as the same bytes.
            guard name.allSatisfy({ $0 < 0x80 }) else {
                throw GitError.commandFailed("The filter “\(String(decoding: name, as: UTF8.self))” can’t be turned off because of its name, and it isn’t trusted.")
            }
            let filter = String(decoding: name, as: UTF8.self)
            for (key, value) in [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")] {
                environment["GIT_CONFIG_KEY_\(count)"] = "filter.\(filter).\(key)"
                environment["GIT_CONFIG_VALUE_\(count)"] = value
                count += 1
            }
        }
        if count > 0 { environment["GIT_CONFIG_COUNT"] = "\(count)" }
        return environment
    }

    /// Whether anything of the repository's is off right now.
    func isRestricted(_ repository: GitRepository) -> Bool {
        (try? environment(for: repository))?["GIT_ALLOW_PROTOCOL"] != Self.allowedProtocols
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
        if inspection.evidence?.values.allSatisfy({ $0.changed < started - settlingTime }) == false {
            inspection.evidence = nil
        }
        lock.withLock { inspections[key] = inspection.evidence == nil ? nil : inspection }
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
        let gitDirectory: String
        do {
            gitDirectory = try path(git(["rev-parse", "--absolute-git-dir"], in: url.path, start))
        } catch GitError.commandFailed(let message) where isSubmodule
            ? message.hasPrefix("fatal: not a git repository") : GitRepository.repositoryStatus(failureMessage: message) == .notARepository {
            // Git doesn't enter such a submodule. Elsewhere `git init` may be about to change the answer.
            inspection.evidence = nil
            if !isSubmodule { inspection.isIncomplete = true }
            return
        }
        let common = try path(git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: url.path, start))
        let root: String?
        do {
            root = try path(git(["rev-parse", "--show-toplevel"], in: url.path, start))
        } catch GitError.commandFailed(let message) where message.contains("must be run in a work tree") {
            root = nil
        }
        let folder = root ?? gitDirectory
        guard visited.insert(RepositoryProgramSet(folder: folder, gitDirectory: gitDirectory, programs: []).place).inserted else { return }
        guard visited.count <= 2_000 else { throw GitError.commandFailed("“\(url.lastPathComponent)” has too many submodules to check.") }

        // With absolute paths, the files settings came from are given as absolute ones too.
        var located = ["GIT_DIR": gitDirectory]
        located["GIT_WORK_TREE"] = root
        let usedLFS = FileManager.default.fileExists(atPath: joined(common, "lfs"))
        let configuration = try RepositoryConfiguration(
            listing: git(["config", "--list", "-z", "--show-scope", "--show-origin"], in: folder, located), usedLFS: usedLFS)
        inspection.filters.formUnion(configuration.filters)
        inspection.filtersToKeepOff.formUnion(configuration.filtersToKeepOff)
        if !configuration.programs.isEmpty {
            inspection.sets.append(RepositoryProgramSet(folder: folder, gitDirectory: common, programs: configuration.programs))
        }
        note(joined(common, "config"))
        note(joined(common, "lfs"))
        for name in ["config.worktree", "commondir", "index"] { note(joined(gitDirectory, name)) }
        let home = NSHomeDirectory()
        for personal in [".gitconfig", ".config/git/config"] { note(joined(home, personal)) }
        configuration.origins.forEach(note)
        // An included file that isn't there yet, or whose condition isn't met yet, can't be watched for.
        for include in configuration.includes {
            let file = include.path.hasPrefix("~/") ? joined(home, String(include.path.dropFirst(2)))
                : include.path.hasPrefix("/") ? include.path
                : joined((include.from as NSString).deletingLastPathComponent, include.path)
            if !configuration.origins.contains(file) { inspection.evidence = nil }
        }

        guard let root else { return }
        let index: Data
        do {
            index = try git(["ls-files", "--stage", "--sparse", "-z"], in: root, located)
        } catch where !isSubmodule {
            inspection.evidence = nil
            inspection.isIncomplete = true   // A damaged index still leaves the history to read.
            return
        }
        for submodule in try Self.submodules(in: index) {
            let folder = joined(root, submodule)
            note(joined(folder, ".git"))
            guard FileManager.default.fileExists(atPath: joined(folder, ".git")) else { continue }
            do {
                try inspect(URL(fileURLWithPath: folder, isDirectory: true), isSubmodule: true, into: &inspection, visited: &visited)
            } catch GitError.commandFailed(let message) {
                throw GitError.commandFailed("The submodule “\(submodule)” can’t be checked for programs it would run. \(message)")
            }
        }
    }

    /// The paths of submodules in `git ls-files --stage -z` output.
    private static func submodules(in listing: Data) throws -> [String] {
        let mode = Data("160000 ".utf8)
        return try listing.split(separator: 0).filter { $0.starts(with: mode) }.compactMap { record in
            guard let tab = record.firstIndex(of: 0x09) else { return nil }
            guard let path = String(validating: record[record.index(after: tab)...], as: UTF8.self) else {
                throw GitError.commandFailed("A submodule’s path isn’t valid text, so its settings can’t be checked.")
            }
            return path
        }
    }
}

/// Enough about a path to notice that what reading it gives has changed: the file itself and, through any
/// links, the one it leads to. The status-change time can't be set back, as the modification date can.
private struct FileState: Equatable {
    private struct Status: Equatable {
        var device: UInt64, number: UInt64, size: Int64, modified: TimeInterval, changed: TimeInterval
    }

    private var link: Status?
    private var target: Status?

    /// When the newer of the two last changed.
    var changed: TimeInterval { max(link?.changed ?? 0, target?.changed ?? 0) }

    init(of path: String) {
        link = Self.status { lstat(path, &$0) }
        target = Self.status { stat(path, &$0) }
    }

    private static func status(_ read: (inout stat) -> Int32) -> Status? {
        var info = stat()
        guard read(&info) == 0 else { return nil }
        #if canImport(Darwin)
        let modified = info.st_mtimespec, changed = info.st_ctimespec
        #else
        let modified = info.st_mtim, changed = info.st_ctim
        #endif
        func seconds(_ time: timespec) -> TimeInterval { TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9 }
        return Status(device: UInt64(truncatingIfNeeded: info.st_dev), number: UInt64(info.st_ino), size: Int64(info.st_size),
                      modified: seconds(modified), changed: seconds(changed))
    }
}

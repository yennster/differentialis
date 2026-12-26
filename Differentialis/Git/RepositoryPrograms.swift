import Foundation

/// A program a repository's own configuration names, which git (or Git LFS) would run while the app
/// reads the repository.
struct RepositoryProgram: Codable, Hashable, Sendable {
    /// The configuration key, such as `filter.assets.clean`.
    var setting: String
    /// Its value: a shell command, except for `protocol.*` settings, which let a remote's URL be one.
    var command: String

    /// What the program is for, as the trust dialog names it.
    var title: String {
        let key = ConfigurationKey(setting)
        func named(_ kind: String) -> String { key.subsection.isEmpty ? kind : "\(kind) “\(key.subsection)”" }
        switch (key.section, key.name) {
        case ("filter", _): return named("Filter")
        case ("lfs", _): return named("Git LFS")
        case ("remote", _): return named("Download")
        case ("url", _): return "Download"
        case ("credential", _): return named("Sign-in")
        case ("core", "sshcommand"): return "SSH"
        case ("core", "askpass"): return "Password prompt"
        case ("core", "gitproxy"): return "Proxy"
        case ("hook", _): return named("Hook")
        default: return setting
        }
    }

    /// What would run, as the trust dialog shows it. An `insteadOf` rule has its command in the key.
    var shownCommand: String {
        let key = ConfigurationKey(setting)
        return key.section == "url" ? key.subsection : command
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

/// Every program one repository names. `path` is its git directory (shared by linked worktrees), which
/// trust is remembered by.
struct RepositoryProgramSet: Codable, Hashable, Sendable {
    var path: String
    var programs: [RepositoryProgram]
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
            .map { Row(title: RepositoryProgram.visible($0.title), command: RepositoryProgram.visible($0.shownCommand)) }
            .filter { seen.insert($0).inserted }
    }
}

/// `section.subsection.name`, where the subsection can hold dots.
private struct ConfigurationKey {
    var section: String
    var subsection = ""
    var name: String

    init(_ key: String) {
        let first = key.firstIndex(of: ".") ?? key.endIndex
        let last = key.lastIndex(of: ".") ?? key.endIndex
        section = key[..<first].lowercased()
        name = last < key.endIndex ? key[key.index(after: last)...].lowercased() : ""
        if first < last { subsection = String(key[key.index(after: first)..<last]) }
    }
}

/// One repository's configuration, as far as running programs goes.
struct RepositoryConfiguration {
    /// Programs the repository itself names; the same ones in the person's own (global or system)
    /// configuration don't count.
    private(set) var programs: [RepositoryProgram] = []
    /// Every filter's name, whoever defined it.
    private(set) var filters: Set<String> = []
    /// The repository's configuration reads other files, which a checkout could change.
    private(set) var hasIncludes = false

    /// Parses `git config --list -z --show-scope`: a scope, then `key LF value` (or a bare key). Throws
    /// for a filter or command that isn't valid text, which could be neither turned off nor shown.
    init(listing: Data) throws {
        var own: [(key: String, value: String)] = []
        var personal: [String: Set<String>] = [:]
        var unreadable: Set<String> = []
        var canDownload = false, usesLFS = false
        let tokens = listing.split(separator: 0, omittingEmptySubsequences: false)
        for index in stride(from: 0, to: tokens.count - 1, by: 2) {
            let scope = String(decoding: tokens[index], as: UTF8.self)
            let entry = String(decoding: tokens[index + 1], as: UTF8.self)
            if String(validating: tokens[index + 1], as: UTF8.self) == nil { unreadable.insert(entry) }
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]), value = parts.count > 1 ? String(parts[1]) : ""
            let parsed = ConfigurationKey(key)
            if parsed.section == "filter" {
                if unreadable.contains(entry) { throw Self.unreadableProgram }
                filters.insert(parsed.subsection)
                if value.contains("git-lfs") || value.contains("git lfs") { usesLFS = true }
            }
            // Any of these makes git download objects it finds missing.
            if (parsed.section == "remote" && ["promisor", "partialclonefilter"].contains(parsed.name))
                || key.lowercased() == "extensions.partialclone" { canDownload = true }
            if scope == "system" || scope == "global" {
                personal[key, default: []].insert(value)
            } else if scope != "command" {
                own.append((key, value))
                if parsed.section == "include" || parsed.section == "includeif" { hasIncludes = true }
            }
        }
        var seen: Set<RepositoryProgram> = []
        for (key, value) in own where !value.isEmpty && personal[key]?.contains(value) != true {
            let parsed = ConfigurationKey(key)
            let runs: Bool = switch parsed.section {
            case "filter": ["clean", "smudge", "process"].contains(parsed.name)
            case "lfs": usesLFS && Self.namesLFSProgram(parsed)
            default: (canDownload || usesLFS) && Self.namesConnectionProgram(parsed, value: value)
            }
            let program = RepositoryProgram(setting: key, command: value)
            guard runs else { continue }
            if unreadable.contains("\(key)\n\(value)") { throw Self.unreadableProgram }
            if seen.insert(program).inserted { programs.append(program) }
        }
    }

    private static let unreadableProgram = GitError.commandFailed(
        "The repository’s settings name a program in text that can’t be read, so it can’t be kept from running.")

    private static func namesLFSProgram(_ key: ConfigurationKey) -> Bool {
        let kind = key.subsection.lowercased()
        return (kind.hasPrefix("extension.") && ["clean", "smudge"].contains(key.name))
            || (kind.hasPrefix("customtransfer.") && ["path", "args"].contains(key.name))
    }

    /// Settings that name a program git or Git LFS runs to download something.
    private static func namesConnectionProgram(_ key: ConfigurationKey, value: String) -> Bool {
        switch key.section {
        case "core": return ["sshcommand", "gitproxy", "askpass", "alternaterefscommand"].contains(key.name)
        case "remote":
            if key.name == "uploadpack" { return value != "git-upload-pack" }
            return key.name == "vcs" || (["url", "pushurl"].contains(key.name) && value.lowercased().hasPrefix("ext::"))
        case "url": return key.subsection.lowercased().hasPrefix("ext::")
        // After a download git tidies up, which can run these.
        case "gc": return key.name == "recentobjectshook"
        case "hook": return key.name == "command"
        case "credential":
            // A bare name is one of the helpers installed with git; anything else is a shell command.
            return key.name == "helper"
                && !value.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "-") }
        case "protocol": return ["", "ext"].contains(key.subsection.lowercased()) && value.lowercased() != "never"
        default: return false
        }
    }
}

/// Which repositories may run the programs their own configuration names. Every git run asks
/// (`GitRepository.runData`), so until the person trusts a repository its filters are off (files compare
/// as git stores them) and git downloads nothing for it. Trust covers the exact commands: a changed or
/// added one turns them all off again. It doesn't cover what a script named by a command contains.
final class RepositoryTrust: @unchecked Sendable {
    /// Task-local so that a test can use its own.
    @TaskLocal static var shared = RepositoryTrust(fileURL: defaultFileURL)

    private struct Inspection {
        /// The repository's own set first, then its submodules'; ones that name nothing are left out.
        var sets: [RepositoryProgramSet] = []
        var filters: Set<String> = []
        /// Something couldn't be looked into, so everything stays off whatever is trusted.
        var isIncomplete = false
        /// What the answer was read from; nil when it can't be told whether it still holds.
        var evidence: [URL: FileFingerprint]? = [:]
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private var trusted: [String: Set<RepositoryProgram>] = [:]
    private var declined: Set<RepositoryProgramSet> = []
    private var inspections: [String: Inspection] = [:]
    private var observer: (@Sendable (URL, [RepositoryProgramSet]) -> Void)?

    /// With no file, trust is forgotten when the app quits.
    init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let sets = try? JSONDecoder().decode([LenientDecodable<RepositoryProgramSet>].self, from: data) else {
            let backup = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            return
        }
        for set in sets.compactMap(\.value) { trusted[set.path] = Set(set.programs) }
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
        lock.withLock { sets.filter { !isTrusted($0) && !declined.contains($0) } }
    }

    /// Lets these repositories run exactly these programs.
    func trust(_ sets: [RepositoryProgramSet]) {
        lock.withLock {
            for set in sets { trusted[set.path, default: []].formUnion(set.programs) }
            save()
        }
    }

    /// Keeps the programs off without asking again until the app is next started.
    func keepOff(_ sets: [RepositoryProgramSet]) {
        lock.withLock { declined.formUnion(sets) }
    }

    /// The environment that keeps an untrusted repository's programs from running; empty for one that
    /// names none or is trusted. Throws when that can't be told, so nothing runs by accident.
    func restrictions(for repository: GitRepository) throws -> [String: String] {
        let inspection = try inspect(repository)
        let blocked = lock.withLock { inspection.sets.filter { !isTrusted($0) } }
        let unasked = unanswered(blocked)
        if !unasked.isEmpty { lock.withLock { observer }?(repository.url, unasked) }
        guard !blocked.isEmpty || inspection.isIncomplete else { return [:] }
        var environment = Self.noDownloads
        var count = 0
        // Through the environment, since `-c` would split a filter's name at an equals sign. All filters
        // go, as Git LFS from the person's own configuration runs programs the repository's names.
        // `required` would turn a filter that is off into an error.
        for filter in inspection.filters.sorted() {
            for (name, value) in [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")] {
                environment["GIT_CONFIG_KEY_\(count)"] = "filter.\(filter).\(name)"
                environment["GIT_CONFIG_VALUE_\(count)"] = value
                count += 1
            }
        }
        environment["GIT_CONFIG_COUNT"] = "\(count)"
        return environment
    }

    /// Keeps git from downloading missing objects. The second is for git before 2.45, which doesn't
    /// know the first.
    private static let noDownloads = ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""]

    private func isTrusted(_ set: RepositoryProgramSet) -> Bool {
        trusted[set.path]?.isSuperset(of: set.programs) == true
    }

    private func save() {
        guard let fileURL else { return }
        let sets = trusted.sorted { $0.key < $1.key }
            .map { RepositoryProgramSet(path: $0.key, programs: $0.value.sorted { $0.setting < $1.setting }) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sets) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Reading the configuration

    private func inspect(_ repository: GitRepository) throws -> Inspection {
        let key = repository.url.path
        if let known = lock.withLock({ inspections[key] }), let evidence = known.evidence,
           evidence.allSatisfy({ FileFingerprint(of: $0.key) == $0.value }) { return known }
        var inspection = Inspection()
        var visited: Set<String> = []
        try inspect(repository.url, into: &inspection, visited: &visited)
        lock.withLock { inspections[key] = inspection.evidence == nil ? nil : inspection }
        return inspection
    }

    private func inspect(_ url: URL, into inspection: inout Inspection, visited: inout Set<String>) throws {
        let repository = GitRepository(url: url)
        func git(_ args: [String]) throws -> Data {
            try repository.launch(args, environment: Self.noDownloads)
        }
        func path(_ data: Data) -> String {
            String(decoding: data.last == 0x0A ? data.dropLast() : data, as: UTF8.self)
        }
        // Taken before anything is read, so a change meanwhile is noticed next time.
        func note(_ file: String) {
            inspection.evidence?[URL(fileURLWithPath: file)] = FileFingerprint(of: URL(fileURLWithPath: file))
        }
        note((url.path as NSString).appendingPathComponent(".git"))
        let gitDirectory: String
        do {
            gitDirectory = path(try git(["rev-parse", "--absolute-git-dir"]))
        } catch GitError.commandFailed(let message)
            where GitRepository.repositoryStatus(failureMessage: message) == .notARepository {
            inspection.evidence = nil   // Nothing to run, unless `git init` is about to change that.
            inspection.isIncomplete = true
            return
        }
        guard visited.insert(gitDirectory).inserted else { return }
        let common = path(try git(["rev-parse", "--path-format=absolute", "--git-common-dir"]))
        note((common as NSString).appendingPathComponent("config"))
        note((gitDirectory as NSString).appendingPathComponent("config.worktree"))
        note((gitDirectory as NSString).appendingPathComponent("index"))
        for personal in [".gitconfig", ".config/git/config"] {
            note((NSHomeDirectory() as NSString).appendingPathComponent(personal))
        }

        let configuration = try RepositoryConfiguration(listing: git(["config", "--list", "-z", "--show-scope"]))
        if configuration.hasIncludes { inspection.evidence = nil }
        inspection.filters.formUnion(configuration.filters)
        if !configuration.programs.isEmpty {
            inspection.sets.append(RepositoryProgramSet(path: common, programs: configuration.programs))
        }

        // Looking for changes, git also runs in each checked-out submodule, with that one's filters.
        guard path(try git(["rev-parse", "--is-inside-work-tree"])) == "true" else { return }
        let root = path(try git(["rev-parse", "--show-toplevel"]))
        guard let index = try? git(["ls-files", "--stage", "--sparse", "-z", "--full-name", "--", ":/"]) else {
            inspection.evidence = nil
            inspection.isIncomplete = true   // A damaged index still leaves the history to read.
            return
        }
        for submodule in try Self.submodules(in: index) {
            let folder = (root as NSString).appendingPathComponent(submodule)
            let dotGit = (folder as NSString).appendingPathComponent(".git")
            note(dotGit)
            guard FileManager.default.fileExists(atPath: dotGit) else { continue }
            do {
                try inspect(URL(fileURLWithPath: folder, isDirectory: true), into: &inspection, visited: &visited)
            } catch GitError.commandFailed(let message) where message.hasPrefix("fatal: ") {
                inspection.evidence = nil   // Not a usable repository, so git won't run in it.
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

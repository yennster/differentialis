import Foundation

/// A syntax-aware merge by Mergiraf (https://mergiraf.org), an optional separate program: when it is
/// installed, a merge with conflicts offers its result as a proposal. It is GPL-licensed, so it is
/// only ever run as its own process, on temporary copies, and never bundled or linked.
///
/// Everything here blocks on a process; call it off the main actor.
struct SyntaxMerger: Hashable, Sendable {
    let executable: URL

    enum Failure: LocalizedError, Equatable {
        case timedOut
        case failed
        case notStarted(String)
        /// It gave up on the syntax (a file doesn't parse) and merged line by line.
        case mergedByLine
        case noFewerConflicts
        /// The merge was reloaded or changed while it ran.
        case outdated

        var errorDescription: String? {
            switch self {
            case .timedOut: "Mergiraf took too long, so it was stopped."
            case .failed: "Mergiraf couldn’t merge these files."
            case .notStarted(let reason): "Mergiraf couldn’t be started: \(reason)"
            case .mergedByLine: "Mergiraf couldn’t merge these files by their syntax. One of them may have a syntax error or conflict markers in it."
            case .noFewerConflicts: "Mergiraf’s merge has no fewer conflicts than are open now."
            case .outdated: "The merge changed in the meantime. Try again."
            }
        }
    }

    /// Where package managers put it, for an app started from Finder, whose PATH has none of these.
    static func searchPaths(home: String = NSHomeDirectory()) -> [String] {
        GitRepository.filterSearchPaths + ["\(home)/.cargo/bin", "\(home)/.nix-profile/bin", "/run/current-system/sw/bin"]
    }

    /// The installed program: the first on `path`, then in `extra`. Relative PATH entries are
    /// skipped, so nothing in the current folder can stand in for it.
    static func installed(path: String? = ProcessInfo.processInfo.environment["PATH"],
                          extra: [String] = searchPaths()) -> SyntaxMerger? {
        let folders = (path ?? "").split(separator: ":").map(String.init) + extra
        for folder in folders where folder.hasPrefix("/") {
            let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("mergiraf")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue,
               FileManager.default.isExecutableFile(atPath: file.path) {
                return SyntaxMerger(executable: file)
            }
        }
        return nil
    }

    /// Whether the installed version knows the language of a file with this name.
    func supports(fileName: String) -> Bool {
        // To Mergiraf these are MATLAB; on a Mac they are far more likely Objective-C.
        guard !fileName.lowercased().hasSuffix(".m") else { return false }
        guard let run = try? run(["languages", "--gitattributes"], timeout: 10), run.status == 0 else { return false }
        return Self.patterns(run.output).contains { Self.matches(fileName, pattern: $0) }
    }

    /// The file patterns in `mergiraf languages --gitattributes`, one `*.ext merge=mergiraf` a line.
    static func patterns(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: " ").first.map(String.init) }
    }

    /// As Mergiraf matches names: extensions in any case, whole names exactly.
    static func matches(_ fileName: String, pattern: String) -> Bool {
        guard pattern.hasPrefix("*.") else { return fileName == pattern }
        let ending = pattern.dropFirst().lowercased()
        return fileName.lowercased().hasSuffix(ending) && fileName.count > ending.count
    }

    /// The three texts merged, with conflict markers around whatever couldn't be. `fileName` picks
    /// the language.
    func merge(base: String, left: String, right: String, fileName: String,
               labels: (left: String, right: String), timeout: TimeInterval = 30) throws -> String {
        // Verbose, to learn which way of merging it picked.
        let result = try run(["merge", "--verbose", "--path-name=\(fileName)", "--left-name=\(labels.left)",
                              "--right-name=\(labels.right)", "--base-name=Base", "base", "left", "right"],
                             files: ["base": base, "left": left, "right": right], timeout: timeout)
        // 0: merged. 1: conflicts remain, marked in the output, or the files couldn't be merged at
        // all, with nothing marked. Anything else is an error.
        guard result.status == 0 || (result.status == 1 && containsConflictMarkers(result.output)) else {
            throw Failure.failed
        }
        // "falling back to Git": markers in a source, or its own time limit. Without these lines (they
        // are only log messages) the result is taken as it is.
        // Only warnings count for the second, since other lines name the file.
        let mergedByLine = result.errors.split(whereSeparator: \.isNewline).contains {
            $0.contains("Selected best merge: line_based") || $0.hasPrefix("WARN") && $0.contains("falling back to Git")
        }
        guard !mergedByLine else { throw Failure.mergedByLine }
        return result.output
    }

    /// How many conflicts `text` has markers for.
    static func conflictCount(in text: String) -> Int {
        LineDiff.split(text).filter { $0 == "<<<<<<<" || $0.hasPrefix("<<<<<<< ") }.count
    }

    // MARK: - Process

    private struct Run {
        var status: Int32
        var output: String
        var errors: String
    }

    /// The app's environment, changed for a run in `folder`.
    static func environment(_ inherited: [String: String], folder: URL) -> [String: String] {
        var environment = GitRepository.withoutRepositoryVariables(inherited)
        environment["PATH"] = GitRepository.appendingSearchPaths(GitRepository.filterSearchPaths, to: environment["PATH"])
        // Mergiraf keeps copies of the files it merged for `mergiraf review`; they go too.
        environment["XDG_DATA_HOME"] = folder.path
        // `mergiraf=0` turns it off for git; this run was asked for.
        environment["mergiraf"] = nil
        return environment
    }

    /// Runs Mergiraf in a new temporary folder holding `files`. Its output goes to files there, so
    /// no full pipe can block it, and everything is removed afterwards.
    private func run(_ arguments: [String], files: [String: String] = [:], timeout: TimeInterval) throws -> Run {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory
            .appendingPathComponent("differentialis-mergiraf-\(UUID().uuidString)", isDirectory: true)
        // The files may be private, and the temporary folder can be shared.
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        for (name, text) in files {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        func sink(_ name: String) throws -> (url: URL, handle: FileHandle) {
            let url = folder.appendingPathComponent(name)
            try Data().write(to: url)
            return (url, try FileHandle(forWritingTo: url))
        }
        let output = try sink("output"), errors = try sink("errors")
        defer {
            try? output.handle.close()
            try? errors.handle.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // Not the repository: its attributes and Mergiraf's debris stay out of this.
        process.currentDirectoryURL = folder
        process.environment = Self.environment(ProcessInfo.processInfo.environment, folder: folder)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.handle
        process.standardError = errors.handle

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            throw Failure.notStarted(error.localizedDescription)
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw Failure.timedOut
        }
        guard process.terminationReason == .exit else { throw Failure.failed }
        return Run(status: process.terminationStatus,
                   output: String(decoding: try Data(contentsOf: output.url), as: UTF8.self),
                   errors: String(decoding: try Data(contentsOf: errors.url), as: UTF8.self))
    }
}

/// What a syntax-aware merge came back with, for the person to accept or turn down.
struct SyntaxMergeProposal: Identifiable {
    let id = UUID()
    /// The whole merged file, in the merge's line ending.
    let text: String
    /// Conflicts still marked in `text`.
    let remainingConflicts: Int
    /// The Result as it was, against `text`.
    let changes: DiffDocument
    /// Choices made in Review, which it doesn't include, are in the Result now.
    let replacesChoices: Bool
    /// The Review state it was made from (`MergeSession.stateID`): a reload or a choice outdates it.
    let stateID: Int
}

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
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .timedOut: "Mergiraf took too long, so it was stopped."
            case .failed(let message): message.isEmpty ? "Mergiraf couldn’t merge these files." : message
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
        let result = try run(["merge", "--path-name=\(fileName)", "--left-name=\(labels.left)",
                              "--right-name=\(labels.right)", "--base-name=Base", "base", "left", "right"],
                             files: ["base": base, "left": left, "right": right], timeout: timeout)
        // 0: merged. 1: conflicts remain, marked in the output, or the files couldn't be merged at
        // all, with nothing marked. Anything else is an error.
        guard result.status == 0 || (result.status == 1 && containsConflictMarkers(result.output)) else {
            throw Failure.failed(result.errors.trimmingCharacters(in: .whitespacesAndNewlines))
        }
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
        var environment = GitRepository.withoutRepositoryVariables(ProcessInfo.processInfo.environment)
        environment["PATH"] = GitRepository.appendingSearchPaths(GitRepository.filterSearchPaths, to: environment["PATH"])
        // Mergiraf keeps copies of the files it merged for `mergiraf review`; they go too.
        environment["XDG_DATA_HOME"] = folder.path
        // `mergiraf=0` turns it off for git; this run was asked for.
        environment["mergiraf"] = nil
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.handle
        process.standardError = errors.handle

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            throw Failure.failed("Mergiraf couldn’t be started: \(error.localizedDescription)")
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw Failure.timedOut
        }
        guard process.terminationReason == .exit else { throw Failure.failed("Mergiraf stopped unexpectedly.") }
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
    /// The merge it was made from (`MergeSession.install`), so a reload outdates it.
    let generation: Int
}

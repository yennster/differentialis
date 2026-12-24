import SwiftUI
import CryptoKit

enum BinarySideState: Equatable, Sendable {
    case present(size: Int64, sha: String)
    case absent
    case unreadable
}

enum BinaryComparisonVerdict: Equatable, Sendable {
    case identical, different, added, removed, absent, unavailable
}

struct BinaryComparisonResult: Equatable, Sendable {
    var a: BinarySideState
    var b: BinarySideState

    var verdict: BinaryComparisonVerdict {
        switch (a, b) {
        case (.unreadable, _), (_, .unreadable):
            return .unavailable
        case (.absent, .present):
            return .added
        case (.present, .absent):
            return .removed
        case (.absent, .absent):
            return .absent
        case let (.present(_, lhs), .present(_, rhs)):
            return lhs == rhs ? .identical : .different
        }
    }
}

/// Shown when at least one side isn't text or an image. Rather than line-diffing binary bytes into
/// garbage, it reports each side's size and SHA-256 and a simple equal/different verdict.
struct BinaryComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource

    private struct LoadKey: Hashable {
        var a: ComparisonSource
        var b: ComparisonSource
        var revision: Int
    }

    @State private var result: BinaryComparisonResult?
    @State private var loadRequest: UUID?
    /// The sources `result` describes: reloading the same ones (a refresh, a change on disk) keeps
    /// it on screen until the new one is ready.
    @State private var loadedSources: [ComparisonSource]?
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(\.fileModeStatus) private var fileModeStatus

    private var loadKey: LoadKey {
        LoadKey(a: a, b: b, revision: changesetRevision)
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: a, b: b) {
                HStack(spacing: 8) {
                    if let result {
                        let style = verdictStyle(result.verdict)
                        StatChip(text: style.chip, color: style.color, systemImage: style.icon)
                    }
                    FilePropertiesButton(a: a, b: b)
                }
            }
            Divider().opacity(0.4)
            content
        }
        .task(id: loadKey) { await load() }
        .onSourceFilesChange([a, b]) {
            if let changesetRefresh, changesetRefresh.coversDiskChanges {
                changesetRefresh()
            } else {
                fileModeStatus?.refresh()
                await load()
            }
        }
        .focusedSceneValue(\.diffCommands, DiffCommandActions(refresh: {
            // Inside an open changeset, its refresh also reloads this file (see loadKey).
            if let changesetRefresh { changesetRefresh() } else { fileModeStatus?.refresh(); Task { await load() } }
        }))
    }

    private func verdictStyle(_ verdict: BinaryComparisonVerdict)
        -> (chip: String, color: Color, icon: String, message: String)
    {
        switch verdict {
        case .identical:
            return ("Identical", Theme.added, "checkmark.seal.fill", "These binary files are identical.")
        case .different:
            return ("Different", Theme.modified, "not.equal", "These binary files differ.")
        case .added:
            return ("Added", Theme.added, "plus.circle.fill", "This binary file was added.")
        case .removed:
            return ("Removed", Theme.removed, "minus.circle.fill", "This binary file was removed.")
        case .absent:
            return ("Absent", .secondary, "doc", "Neither side has a file.")
        case .unavailable:
            return ("Unavailable", Theme.conflict, "exclamationmark.triangle.fill",
                    "One or both binary files couldn’t be read.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let result {
            let style = verdictStyle(result.verdict)
            VStack(spacing: 18) {
                Image(systemName: result.verdict == .different ? "doc.on.doc" : style.icon)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(style.color)
                Text(style.message)
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 0) {
                    sideCard("A", result.a, accent: Theme.removed)
                    sideCard("B", result.b, accent: Theme.modified)
                }
                .frame(maxWidth: 620)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(40)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sideCard(_ label: String, _ info: BinarySideState, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.badgeForeground)
                .frame(width: 22, height: 22)
                .background(accent, in: RoundedRectangle(cornerRadius: 5))
            switch info {
            case let .present(size, sha):
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.system(size: 13, weight: .semibold))
                Text(sha)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            case .absent:
                Text("Not present").font(.system(size: 12)).foregroundStyle(.secondary)
            case .unreadable:
                Text("Couldn’t read").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 14)
        .padding(8)
    }

    private func load() async {
        let request = UUID()
        loadRequest = request
        if loadedSources != [a, b] { result = nil }
        let a = a, b = b
        let key = loadKey
        let loaded = await offMain { () -> BinaryComparisonResult? in
            func info(_ source: ComparisonSource) -> BinarySideState? {
                if source.isAbsent { return .absent }
                do {
                    if let url = localURL(for: source) {
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        var hasher = SHA256()
                        var size: Int64 = 0
                        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                            if Task.isCancelled { return nil }
                            hasher.update(data: chunk)
                            size += Int64(chunk.count)
                        }
                        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                        return .present(size: size, sha: digest)
                    }

                    if Task.isCancelled { return nil }
                    let data = try source.loadData()
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    return .present(size: Int64(data.count), sha: digest)
                } catch {
                    return .unreadable
                }
            }

            func localURL(for source: ComparisonSource) -> URL? {
                switch source {
                case .file(let url): return url
                // A link or submodule reads as text describing it (see `loadData`), not as bytes.
                case .workingCopy(let repo, let path) where !source.isLinkOrSubmoduleOnDisk:
                    return repo.appendingPathComponent(path)
                default: return nil
                }
            }
            guard let ai = info(a), let bi = info(b) else { return nil }
            return BinaryComparisonResult(a: ai, b: bi)
        }
        guard !Task.isCancelled, request == loadRequest, key == loadKey, let loaded else { return }
        result = loaded
        loadedSources = [a, b]
    }
}

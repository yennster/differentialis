import CryptoKit
import Foundation

/// Identifies the files of a folder comparison for reviewed marks, by the SHA-256 of what each row
/// compares.
struct FolderReviewReader: ReviewContentReader {
    let reviewScope: String

    init(aRoot: URL, bRoot: URL) {
        reviewScope = "\(aRoot.standardizedFileURL.path)\u{1f}\(bRoot.standardizedFileURL.path)"
    }

    func reviewEntries(atPaths paths: [String]) -> [String: GitEntry] {
        var result: [String: GitEntry] = [:]
        for path in paths {
            guard let digest = try? Self.digest(atPath: path) else { continue }
            result[path] = GitEntry(mode: "", object: digest)
        }
        return result
    }

    /// A link reads as its destination path. Files are read in 1 MB chunks.
    private static func digest(atPath path: String) throws -> String {
        var hash = SHA256()
        if ComparisonSource.itemType(atPath: path) == .typeSymbolicLink {
            hash.update(data: try ComparisonSource.entryData(atPath: path))
            return "link " + hash.finalize().description
        }
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().description
    }
}

extension FolderEntry {
    /// The row's sides for a reviewed mark. Nil for a file that matches, or that couldn't be compared.
    /// Asks the file system about links, so not for view bodies.
    var reviewItem: ReviewItem? {
        guard status.isChange, status != .unknown, error == nil else { return nil }
        let sources = reviewSources
        func side(_ source: ComparisonSource?) -> ReviewSide {
            switch source {
            // A link whose file is compared changes when that file does.
            case .file(let url): return .disk(path: url.resolvingSymlinksInPath().path)
            case .symlink(let url): return .disk(path: url.path)
            default: return .absent
            }
        }
        return ReviewItem(path: relativePath, before: side(sources.a), after: side(sources.b))
    }
}

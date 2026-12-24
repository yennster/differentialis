import Foundation

/// What a save checks to notice that a file changed underneath it: existence, file number (an
/// atomic rewrite replaces it), size, and modification date.
struct FileFingerprint: Equatable, Codable {
    var exists: Bool
    var fileNumber: UInt64?
    var size: UInt64?
    var modified: Date?

    init(of url: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        exists = attributes != nil
        fileNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        size = (attributes?[.size] as? NSNumber)?.uint64Value
        modified = attributes?[.modificationDate] as? Date
    }
}

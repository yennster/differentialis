import Foundation
let client = CommandLine.arguments[1], server = CommandLine.arguments[2]
let writes = RepositoryWrites(gitDirectory: client + "/.git", commonDirectory: client + "/.git", usesLFS: true)
func ms(_ n: Int, _ body: () throws -> Void) rethrows -> String {
    let t = Date(); for _ in 0..<n { try body() }
    return String(format: "%.2f ms", Date().timeIntervalSince(t) / Double(n) * 1000)
}
#if OLD
_ = try writes.outsidePlaces()
print("old, every time:", try ms(8) { _ = try writes.outsidePlaces() })
#else
_ = try writes.outsidePlaces(listings: FolderListings())
print("new, first time:", try ms(8) { _ = try writes.outsidePlaces(listings: FolderListings()) })
let kept = FolderListings()
Thread.sleep(forTimeInterval: 2.5)
_ = try writes.outsidePlaces(listings: kept)
let before = kept.listedCount
print("new, again:", try ms(8) { _ = try writes.outsidePlaces(listings: kept) }, "listed", before, "then", kept.listedCount - before)
for (who, root) in [("this computer", client), ("another computer", server)] {
    for (kind, isKept) in [("kept", true), ("listed every time", false)] {
        let listings = FolderListings()
        _ = try writes.outsidePlaces(listings: listings)
        let link = root + "/.git/lfs/objects/7f/zz"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/x")
        let t = Date()
        var tries = 0, found = false
        while Date().timeIntervalSince(t) < 75 {
            tries += 1
            if try !writes.outsidePlaces(listings: isKept ? listings : FolderListings()).places.isEmpty { found = true; break }
            usleep(100_000)
        }
        print("planted by \(who), \(kind): found \(found) after \(String(format: "%.2f", Date().timeIntervalSince(t))) s, look \(tries)")
        try FileManager.default.removeItem(atPath: link)
        Thread.sleep(forTimeInterval: 3)
    }
}
#endif

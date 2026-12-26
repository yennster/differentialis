import Foundation
import Testing
@testable import Differentialis

@Suite("Temporary timing")
struct TemporaryTimingTests {
    @Test func timing() throws {
        let trust = RepositoryTrust(fileURL: nil)
        try RepositoryTrust.$shared.withValue(trust) {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "f")
            try fixture.commitAll("base")
            func time(_ name: String, _ count: Int = 20, before: () throws -> Void = {}, _ body: () throws -> Void) throws {
                var all: [Double] = []
                for _ in 0..<count {
                    try before()
                    let start = Date(); try body(); all.append(Date().timeIntervalSince(start) * 1000)
                }
                all.sort()
                print("TIMING \(name): median \(Int(all[count / 2])) ms, max \(Int(all[count - 1])) ms")
                Issue.record("TIMING \(name): median \(all[count / 2]) ms, max \(all[count - 1]) ms")
            }
            try time("plain git") { _ = try fixture.repository.launch(["rev-parse", "HEAD"]) }
            Thread.sleep(forTimeInterval: 0.5)
            _ = try trust.environment(for: fixture.repository)
            try time("check, unchanged") { _ = try trust.environment(for: fixture.repository) }
            try time("check, just changed", before: { try fixture.git(["config", "a.b", UUID().uuidString]) }) { _ = try trust.environment(for: fixture.repository) }
            Thread.sleep(forTimeInterval: 0.5)
            try time("status, unchanged") { _ = try fixture.repository.workingChanges(scope: .all) }
        }
    }
}

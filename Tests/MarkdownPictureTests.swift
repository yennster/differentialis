import Foundation
import Testing
@testable import Differentialis

@Suite("Pictures in the Markdown preview")
struct MarkdownPictureTests {
    @Test("Pictures beside the document are found", arguments: [
        ("a.png", "docs/a.png"), ("./img/a.PNG", "docs/img/a.PNG"), ("../a.jpg", "a.jpg"), ("a%20b.png", "docs/a b.png"),
        ("a.png?raw=true#x", "docs/a.png"), ("img//a.gif", "docs/img/a.gif"), ("x/../a.webp", "docs/a.webp"),
    ])
    func paths(_ address: String, _ path: String) {
        #expect(MarkdownPicture.path(address, from: "docs/index.md")?.text == path)
    }

    @Test("Anything else is refused", arguments: [
        "https://a.example/a.png", "//a.example/a.png", "/etc/a.png", "file:///a.png", "data:image/png;base64,AA.png",
        "../../a.png", "..%2F..%2Fa.png", "%2Fa.png", "%2e%2e/%2e%2e/a.png", "a%00.png", "a\\..\\b.png", "~user:a.png",
        ".git/a.png", "../.GIT/a.png", "../.g\u{200D}it/a.png", "a.svg", "a.pdf", "a", "", "png", "%zz.png", "a.png/..",
        "..%2F..%2F%CC%81a.png",
    ])
    func refused(_ address: String) {
        #expect(MarkdownPicture.path(address, from: "docs/index.md") == nil)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DifferentialisPictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("root/img"), withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: url.appendingPathComponent("secret.png"))
        try Data("picture".utf8).write(to: url.appendingPathComponent("root/img/a.png"))
        return url
    }

    @Test("Names are split where the system splits them, whatever is beside the slash")
    func bytes() throws {
        #expect(MarkdownPicture.path("L%D8%80/a.png", from: "x.md")?.parts.count == 2)
        #expect(MarkdownPicture.path("a/%CC%81b.png", from: "x.md")?.parts.count == 2)
        #expect(MarkdownPicture.path("..%2F%CC%81b.png", from: "x.md") == nil)
        #expect(MarkdownPicture.path("e%CC%81.png", from: "x.md") != MarkdownPicture.path("%C3%A9.png", from: "x.md"))
        let url = try folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let root = url.appendingPathComponent("root").path
        try FileManager.default.createSymbolicLink(atPath: root + "/L\u{600}", withDestinationPath: "..")
        let path = try #require(MarkdownPicture.path("L%D8%80/secret.png", from: "x.md"))
        #expect(ContainedFile.read(path, in: root, keeping: 100, limit: 100, inRepository: false) == .outside)
        let whole = PicturePath(parts: [Data("L\u{600}/secret.png".utf8)])
        #expect(ContainedFile.read(whole, in: root, keeping: 100, limit: 100, inRepository: false) == .outside)
    }

    @Test("Links and special files are never followed or opened")
    func contained() throws {
        let url = try folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let root = url.appendingPathComponent("root").path
        try FileManager.default.createSymbolicLink(atPath: root + "/link.png", withDestinationPath: "../secret.png")
        try FileManager.default.createSymbolicLink(atPath: root + "/out", withDestinationPath: "..")
        #expect(mkfifo(root + "/pipe.png", 0o600) == 0)
        func read(_ path: String, keeping kept: Int = 100, limit: Int = 100, inRepository: Bool = true) -> ContainedFile.Result {
            ContainedFile.read(PicturePath(parts: path.split(separator: "/").map { Data($0.utf8) }), in: root, keeping: kept,
                               limit: limit, inRepository: inRepository)
        }
        var hash = PictureHash()
        hash.update(Data("picture".utf8))
        #expect(read("img/a.png") == .file(Data("picture".utf8), hash, size: 7))
        #expect(read("img/a.png", keeping: 6) == .file(nil, hash, size: 7))
        guard case .notRead = read("img/a.png", limit: 6) else { Issue.record("read past the limit"); return }
        #expect(read("link.png") == .link(Data("../secret.png".utf8)))
        #expect(read("out/secret.png") == .outside)
        #expect(read("../secret.png") == .outside)
        #expect(read("pipe.png") == .notAFile)
        #expect(read("img") == .notAFile)
        #expect(read("none/a.png") == .missing)
        try FileManager.default.createDirectory(atPath: root + "/img/.git", withIntermediateDirectories: false)
        #expect(read("img/a.png") == .outside)
        #expect(read("img/a.png", inRepository: false) != .outside)
    }

    private func pictures(_ addresses: [String], _ source: ComparisonSource, _ side: String = "a") throws -> [String: MarkdownPicture] {
        let read = try #require(MarkdownPicture.read(addresses, in: source, side: side)).pictures
        return Dictionary(uniqueKeysWithValues: read.map { ($0.key.text, $0.value) })
    }

    @Test("Each side shows the picture its own version has", arguments: ["sha1", "sha256"])
    func versions(_ format: String) throws {
        let repo = try TemporaryGitRepository(objectFormat: format)
        try repo.write("", to: "docs/index.md")
        try repo.write("old", to: "docs/img/a.png")
        try repo.write("same", to: "docs/img/b c.png")
        try FileManager.default.createSymbolicLink(atPath: repo.directory.path + "/docs/l.png", withDestinationPath: "../../x.png")
        try repo.git(["add", "."])
        try repo.git(["commit", "--quiet", "-m", "one"])
        try repo.write("x", to: "docs/folder.png/x")
        try repo.git(["add", "."])
        try repo.git(["commit", "--quiet", "--amend", "-m", "one"])
        try repo.write("staged", to: "docs/img/a.png")
        try repo.git(["add", "."])
        try repo.write("new", to: "docs/img/a.png")
        let addresses = ["img/a.png", "img/b%20c.png", "img/c.png", "l.png", "folder.png", "https://a.example/a.png"]
        let head = try pictures(addresses, .gitBlob(repo: repo.directory, ref: "HEAD", path: "docs/index.md", label: "HEAD"))
        let index = try pictures(addresses, .gitIndex(repo: repo.directory, path: "docs/index.md"))
        let source = ComparisonSource.workingCopy(repo: repo.directory, path: "docs/index.md")
        let working = try pictures(addresses, source, "b")
        #expect([head, index, working].map { $0["img/a.png"]?.data.map { String(decoding: $0, as: UTF8.self) } } == ["old", "staged", "new"])
        #expect(working["img/b%20c.png"]?.data != nil)
        for address in addresses.dropFirst().dropLast() {
            #expect(head[address]?.id == index[address]?.id && head[address]?.id == working[address]?.id, "\(address)")
        }
        #expect(working["l.png"]?.data == nil && working["img/c.png"]?.data == nil)
        #expect(working["https://a.example/a.png"] == nil)
        #expect(MarkdownPicture.read(addresses, in: .text(content: "", name: "a.md"), side: "a") == nil)
        #expect(MarkdownPicture.read(addresses, in: source, side: "a")?.files.count == 5)
    }

    @Test("Limits leave pictures out, never as unchanged")
    func limits() throws {
        let repo = try TemporaryGitRepository()
        try repo.write("small", to: "a.png")
        try repo.write("much larger", to: "b.png")
        try repo.git(["add", "."])
        var read: [Int: Data] = [:]
        #expect(try repo.repository.storedBlobs(at: ":0", paths: ["a.png", "b.png", "none.png"], limit: 5, totalLimit: 100) { read[$0] = $1 }
            == [.read, .notRead, .missing])
        #expect(read == [0: Data("small".utf8)])
        #expect(try repo.repository.storedBlobs(at: ":0", paths: ["a.png", "b.png"], limit: 100, totalLimit: 15) { _, _ in }
            == [.read, .notRead])

        let addresses = (0...MarkdownPicture.maximumCount + 1).map { "folder%20with%20a%20rather%20long%20name/\($0).png" }
        try repo.write("x", to: "folder with a rather long name/0.png")
        try repo.write("y", to: "folder with a rather long name/499.png")
        try repo.git(["add", "."])
        let working = try pictures(addresses, .workingCopy(repo: repo.directory, path: "a.md"), "a")
        let index = try pictures(addresses, .gitIndex(repo: repo.directory, path: "a.md"), "b")
        #expect(working.count == addresses.count && index.count == addresses.count)
        #expect(addresses.filter { working[$0]?.id != index[$0]?.id } == Array(addresses.suffix(2)))
        #expect(index[addresses[499]]?.data == Data("y".utf8))
    }

    @Test("An object that was never downloaded isn't taken for a missing file, and hides no other")
    func partialClone() throws {
        let repo = try TemporaryGitRepository()
        try repo.write("small", to: "a.png")
        try repo.write(String(repeating: "large", count: 1_000), to: "b.png")
        try repo.git(["add", "."])
        try repo.git(["commit", "--quiet", "-m", "one"])
        try repo.git(["config", "uploadpack.allowFilter", "true"])
        let clone = FileManager.default.temporaryDirectory.appendingPathComponent("DifferentialisClone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: clone) }
        try repo.git(["clone", "--quiet", "--no-checkout", "--filter=blob:limit=1k", "file://" + repo.directory.path, clone.path])
        let result = try pictures(["a.png", "b.png", "c.png"], .gitBlob(repo: clone, ref: "HEAD", path: "x.md", label: "HEAD"))
        #expect(result["a.png"]?.data == Data("small".utf8))
        #expect(result["b.png"]?.id.hasPrefix("unread") == true)
        #expect(result["c.png"]?.id == "missing")
    }

    @Test("A replaced picture is a change even when the text is the same")
    func replaced() throws {
        let text = MarkdownText([MarkdownSpan(text: "See "), MarkdownSpan(text: "chart", image: "a.png")])
        let block = MarkdownBlock(content: .paragraph(text))
        #expect(block.images == ["a.png"])
        let old = block.showing([ExactText("a.png"): MarkdownPicture(id: "1")])
        let new = block.showing([ExactText("a.png"): MarkdownPicture(id: "2")])
        #expect(MarkdownDiff([old], [old]).stats.isIdentical)
        let diff = MarkdownDiff([old], [new])
        #expect(diff.rows.map(\.kind) == [.modified])
        #expect(diff.rows[0].leftMarks.text == [4..<9])
        #expect(diff.rows[0].rightMarks.text == [4..<9])
        let woven = try #require(diff.rows[0].woven)
        #expect(woven.block.images.count == 2)
    }

    @Test("A Git LFS pointer counts as the file it names")
    func pointer() {
        let oid = String(repeating: "ab", count: 32)
        let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:\(oid)\nsize 12345\n"
        #expect(MarkdownPicture(Data(pointer.utf8)) == MarkdownPicture(id: "sha256 \(oid)"))
        #if canImport(CryptoKit)
        #expect(MarkdownPicture(Data("abc".utf8)).id == "sha256 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #endif
    }
}

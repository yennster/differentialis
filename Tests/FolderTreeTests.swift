import Foundation
import Testing
@testable import Differentialis

private func entry(_ path: String, _ status: FolderStatus = .modified, error: String? = nil,
                   size: Int64? = nil) -> FolderEntry {
    FolderEntry(relativePath: path, status: status, isImage: false, error: error, size: size)
}

/// One line per row: indented two spaces per level, `>` collapsed and `v` open folders, their counts.
private func outline(_ rows: [FolderTree.Row]) -> [String] {
    rows.map { row in
        let indent = String(repeating: "  ", count: row.depth)
        switch row.content {
        case .file(let entry):
            return indent + entry.name
        case .folder(let folder, let isCollapsed):
            let counts = [("+", folder.counts.added), ("-", folder.counts.removed),
                          ("~", folder.counts.modified), ("!", folder.counts.problems)]
                .filter { $0.1 > 0 }.map { " \($0.0)\($0.1)" }.joined()
            return indent + (isCollapsed ? "> " : "v ") + folder.name + counts
        }
    }
}

private func outline(_ entries: [FolderEntry], by key: FolderSortKey = .path, ascending: Bool = true) -> [String] {
    let sorted = FolderEntry.sorted(entries, by: key, ascending: ascending)
    return outline(FolderTree(sorted, sortedBy: key, ascending: ascending).rows(collapsed: []))
}

@Suite("Folder tree")
struct FolderTreeTests {
    @Test("folders come before files, and count every change below them")
    func hierarchy() {
        #expect(outline([
            entry("CHANGELOG.md", .added),
            entry("src/a.swift"), entry("src/deep/b.swift", .added), entry("src/deep/c.swift", .removed),
            entry("src/deep/same.swift", .identical), entry("src/zoo/d.swift", .added),
            entry("docs/same.md", .identical),
        ]) == [
            "v docs", "  same.md",
            "v src +2 -1 ~1",
            "  v deep +1 -1", "    b.swift", "    c.swift", "    same.swift",
            "  v zoo +1", "    d.swift",
            "  a.swift",
            "CHANGELOG.md",
        ])
    }

    @Test("files that couldn't be compared count apart from the changes")
    func problems() {
        #expect(outline([entry("x/a", .modified, error: "Couldn’t compare"), entry("x/b", .unknown), entry("x/c")])
                == ["v x ~1 !2", "  a", "  b", "  c"])
    }

    @Test("a folder holding only a folder shares its row")
    func joined() {
        #expect(outline([entry("a/b/c/one"), entry("a/b/c/two"), entry("d/e/f"), entry("d/g")])
                == ["v a/b/c ~2", "  one", "  two", "v d ~2", "  v e ~1", "    f", "  g"])
    }

    @Test("a file and a folder with one path keep separate rows")
    func fileFacingFolder() {
        let rows = FolderTree([entry("x", .removed), entry("x/y", .added)], sortedBy: .path, ascending: true)
            .rows(collapsed: [])
        #expect(outline(rows) == ["v x +1", "  y", "x"])
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test("a name starting with a combining mark still splits at its slash")
    func combiningMark() {
        let path = "a/\u{301}b/c"
        #expect(outline([entry(path), entry("a/d")]) == ["v a ~2", "  v \u{301}b ~1", "    c", "  d"])
        #expect(FolderTree([entry(path)], sortedBy: .path, ascending: true).folders.map(\.names) == [["a", "\u{301}b"]])
        #expect(FolderTree.folderIDs(above: path).map { Array($0.utf8) } == ["a/", "a/\u{301}b/"].map { Array($0.utf8) })
    }

    @Test("Path and Name order folders by their own name")
    func folderNames() {
        let entries = [entry("part10/a"), entry("part2/z"), entry("part2-old/b"), entry("Part3/c")]
        #expect(outline(entries).filter { $0.hasPrefix("v") }
                == ["v Part3 ~1", "v part10 ~1", "v part2 ~1", "v part2-old ~1"])
        #expect(outline(entries, ascending: false).filter { $0.hasPrefix("v") }
                == ["v part2-old ~1", "v part2 ~1", "v part10 ~1", "v Part3 ~1"])
        let names = outline(entries, by: .name).filter { $0.hasPrefix("v") }
        #expect(names.firstIndex(of: "v part2 ~1")! < names.firstIndex(of: "v part10 ~1")!)
        #expect(outline(entries, by: .name, ascending: false).filter { $0.hasPrefix("v") } == names.reversed())
    }

    @Test("other sorts put a folder where its first file goes")
    func otherSorts() {
        let entries = [entry("a/small", size: 1), entry("a/tiny", size: 0), entry("b/big", size: 9),
                       entry("b/tests/t", size: 2), entry("root", size: 99)]
        #expect(outline(entries, by: .size, ascending: false)
                == ["v b ~2", "  v tests ~1", "    t", "  big", "v a ~2", "  small", "  tiny", "root"])
        #expect(outline(entries, by: .tests).first == "v b ~2")
    }

    @Test("a collapsed folder hides everything below it and nothing else")
    func collapse() {
        let tree = FolderTree([entry("a/b/x"), entry("a/y"), entry("c/z")], sortedBy: .path, ascending: true)
        #expect(outline(tree.rows(collapsed: ["a/"])) == ["> a ~2", "v c ~1", "  z"])
        #expect(outline(tree.rows(collapsed: ["a/b/"])) == ["v a ~2", "  > b ~1", "  y", "v c ~1", "  z"])
        #expect(tree.files.map(\.id) == ["a/b/x", "a/y", "c/z"])
    }

    @Test("every file is listed once, in its sorted order within the folder", arguments: FolderSortKey.allCases)
    func randomized(key: FolderSortKey) {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<40 {
            var paths = Set<String>()
            for _ in 0..<Int.random(in: 0...40, using: &random) {
                paths.insert((0..<Int.random(in: 1...5, using: &random))
                    .map { _ in ["a", "b", "test", "a-b", "é"].randomElement(using: &random)! }
                    .joined(separator: "/"))
            }
            let entries = paths.map { entry($0, FolderStatus.allCases.randomElement(using: &random)!,
                                            size: Int64.random(in: 0...5, using: &random)) }
            for ascending in [true, false] {
                let sorted = FolderEntry.sorted(entries, by: key, ascending: ascending)
                let tree = FolderTree(sorted, sortedBy: key, ascending: ascending)
                #expect(tree.files.count == entries.count && Set(tree.files) == Set(entries))
                let byFolder = Dictionary(grouping: sorted, by: \.directory)
                #expect(Dictionary(grouping: tree.files, by: \.directory) == byFolder)
                for folder in tree.folders {
                    var expected = FolderTree.Counts()
                    for entry in entries where entry.id.hasPrefix(folder.id) { expected.add(entry) }
                    #expect(folder.counts == expected)
                }
                let rows = tree.rows(collapsed: [])
                #expect(rows.count == tree.files.count + tree.folders.count)
                #expect(Set(rows.map(\.id)).count == rows.count)
            }
        }
    }
}

@Suite("Folder list as a tree")
struct FolderListTreeTests {
    private func list(_ entries: [FolderEntry]) -> FolderList {
        var list = FolderList()
        list.layout = .tree
        list.replace(entries: entries, issueCount: 0)
        return list
    }

    private func folder(_ id: String, in list: FolderList) -> FolderTree.Folder {
        for case .folder(let folder, _) in list.rows.map(\.content) where folder.id == id { return folder }
        Issue.record("No folder \(id)")
        return FolderTree.Folder(joinedIDs: [id], names: [id], relativePath: id)
    }

    @Test("Flat is the default; switching changes only the order")
    func layouts() {
        var list = FolderList()
        list.replace(entries: [entry("a.txt"), entry("b/c.txt"), entry("d.txt", .identical)], issueCount: 0)
        #expect(list.layout == .flat && outline(list.rows) == ["a.txt", "c.txt"])
        #expect(list.visible.map(\.id) == ["a.txt", "b/c.txt"])
        list.layout = .tree
        #expect(list.visible.map(\.id) == ["b/c.txt", "a.txt"])
        #expect(outline(list.rows) == ["v b ~1", "  c.txt", "a.txt"])
        #expect(list.modeEntryCount == 2 && list.placeholder == nil)
        list.layout = .flat
        #expect(list.rows.map(\.id) == ["a.txt", "b/c.txt"] && list.visible.map(\.id) == ["a.txt", "b/c.txt"])
    }

    @Test("folders stay collapsed across refreshes, and their files stay in the list")
    func refresh() {
        var list = list([entry("a/x"), entry("b/y")])
        list.setCollapsed(true, folder("a/", in: list))
        list.replace(entries: [entry("a/new", .added), entry("a/x"), entry("b/y")], issueCount: 0)
        #expect(outline(list.rows) == ["> a +1 ~1", "v b ~1", "  y"])
        #expect(list.visible.map(\.id) == ["a/new", "a/x", "b/y"])
    }

    @Test("Expand All and Collapse All")
    func all() {
        var list = list([entry("a/b/x"), entry("a/y"), entry("c")])
        #expect(!list.canExpand && list.canCollapse)
        list.collapseAll()
        #expect(outline(list.rows) == ["> a ~2", "c"])
        #expect(list.canExpand && !list.canCollapse)
        list.expandAll()
        #expect(outline(list.rows) == ["v a ~2", "  v b ~1", "    x", "  y", "c"])
    }

    @Test("a search opens every folder, then leaves them as they were")
    func search() {
        var list = list([entry("a/x"), entry("a/y"), entry("b/x")])
        list.collapseAll()
        list.filter.query = "x"
        #expect(outline(list.rows) == ["v a ~1", "  x", "v b ~1", "  x"])
        list.setCollapsed(true, folder("a/", in: list))
        #expect(outline(list.rows) == ["> a ~1", "v b ~1", "  x"])
        list.filter.query = "/x"
        #expect(outline(list.rows) == ["v a ~1", "  x", "v b ~1", "  x"])
        list.filter.clear()
        #expect(outline(list.rows) == ["> a ~2", "> b ~1"])
    }

    @Test("a joined row stays collapsed when its folders separate, and opens with one click")
    func joinedCollapse() {
        var list = list([entry("a/b/x"), entry("a/same", .identical)])
        #expect(outline(list.rows) == ["v a/b ~1", "  x"])
        list.setCollapsed(true, folder("a/", in: list))
        list.filter.changesOnly = false
        #expect(outline(list.rows) == ["> a ~1"])
        list.setCollapsed(false, folder("a/", in: list))
        list.setCollapsed(true, folder("a/b/", in: list))
        list.filter.changesOnly = true
        #expect(outline(list.rows) == ["> a/b ~1"])
        list.setCollapsed(false, folder("a/", in: list))
        #expect(outline(list.rows) == ["v a/b ~1", "  x"])
    }

    @Test("arrow keys close and open folders, and step out of and into them")
    func arrowKeys() {
        var list = list([entry("a/b/x"), entry("a/y"), entry("c")])
        #expect(list.stepOut(from: "a/b/x") == "a/b/")
        #expect(list.stepOut(from: "a/b/") == "a/b/")
        #expect(outline(list.rows) == ["v a ~2", "  > b ~1", "  y", "c"])
        #expect(list.stepOut(from: "a/b/") == "a/")
        #expect(list.stepIn(from: "a/b/") == "a/b/")
        #expect(outline(list.rows) == ["v a ~2", "  v b ~1", "    x", "  y", "c"])
        #expect(list.stepIn(from: "a/b/") == "a/b/x")
        #expect(list.stepIn(from: "a/b/x") == nil)
        #expect(list.stepOut(from: "c") == nil && list.stepOut(from: "gone") == nil)
    }

    @Test("from a file that a collapsed folder hides, arrow keys act on the closest listed folder")
    func arrowKeysFromHiddenFile() {
        var list = list([entry("a/b/c/x"), entry("a/y"), entry("d/e/z"), entry("root")])
        list.collapseAll()
        #expect(list.stepOut(from: "a/b/c/x") == "a/")
        #expect(outline(list.rows) == ["> a ~2", "> d/e ~1", "root"])
        #expect(list.stepIn(from: "a/b/c/x") == "a/")
        #expect(outline(list.rows) == ["v a ~2", "  > b/c ~1", "  y", "> d/e ~1", "root"])
        #expect(list.stepOut(from: "a/b/c/x") == "a/b/")
        #expect(list.stepIn(from: "d/e/z") == "d/")
        #expect(list.stepIn(from: "a/gone") == nil && list.stepOut(from: "a/gone") == nil)
    }

    @Test("the open file stays open while a folder is highlighted, collapsed, or deselected")
    func selection() {
        var list = list([entry("a/x"), entry("b/y")])
        var selection = FolderSelection(file: "b/y")
        selection.pick("b/")
        #expect(selection == FolderSelection(file: "b/y", folder: "b/") && selection.row == "b/")
        selection.pick(nil)
        #expect(selection == FolderSelection(file: "b/y"))
        list.collapseAll()
        selection.pick(nil)
        selection.update(for: list)
        #expect(selection == FolderSelection(file: "b/y"))
        list.expandAll()
        selection.pick("a/")
        selection.pick("a/x")
        #expect(selection == FolderSelection(file: "a/x"))
        selection.pick(nil)
        #expect(selection == FolderSelection(file: "a/x"))
    }

    @Test("a filter or a rescan moves the selection off what it hides")
    func selectionUpdate() {
        var list = list([entry("a/b/x"), entry("a/y"), entry("c/z")])
        var selection = FolderSelection(file: "a/y", folder: "a/b/")
        selection.update(for: list)
        #expect(selection == FolderSelection(file: "a/y", folder: "a/b/"))
        list.filter.query = "z"
        selection.update(for: list)
        #expect(selection == FolderSelection(file: "c/z"))
        list.replace(entries: [], issueCount: 0)
        selection.update(for: list)
        #expect(selection == FolderSelection())
    }

    @Test("collapsing a highlighted folder's parent moves the highlight to it")
    func selectionInCollapsedFolder() {
        var list = list([entry("a/b/x"), entry("a/y"), entry("d/z")])
        var selection = FolderSelection(file: "d/z", folder: "a/b/")
        list.collapseAll()
        selection.update(for: list)
        #expect(selection == FolderSelection(file: "d/z", folder: "a/"))
    }

    @Test("revealing a file opens only the folders above it")
    func reveal() {
        var list = list([entry("a/b/x"), entry("a/y"), entry("c/z")])
        list.collapseAll()
        list.reveal("a/b/x")
        #expect(outline(list.rows) == ["v a ~2", "  v b ~1", "    x", "  y", "> c ~1"])
    }
}

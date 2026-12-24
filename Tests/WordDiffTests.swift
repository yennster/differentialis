import Foundation
import Testing
@testable import Differentialis

@Suite("Whole-word highlights inside changed lines")
struct WordDiffTests {
    /// Both lines with their highlighted parts in ⟦⟧.
    private func marked(_ a: String, _ b: String, options: LineMatchOptions = .exact) -> [String] {
        let row = LineDiff.rows(a, b, options: options)[0]
        guard row.kind == .modified else { return ["\(row.kind)"] }
        return [mark(a, row.leftHighlights), mark(b, row.rightHighlights)]
    }

    private func mark(_ line: String, _ ranges: [Range<Int>]) -> String {
        var result = ""
        for (index, character) in line.enumerated() {
            if ranges.contains(where: { $0.lowerBound == index }) { result += "⟦" }
            result.append(character)
            if ranges.contains(where: { $0.upperBound == index + 1 }) { result += "⟧" }
        }
        return result
    }

    @Test("a renamed identifier is highlighted whole")
    func renamedIdentifier() {
        #expect(marked("let result = load(status)", "let output = load(status)")
            == ["let ⟦result⟧ = load(status)", "let ⟦output⟧ = load(status)"])
    }

    @Test("a word that is mostly the same is highlighted only where it changed")
    func partsOfWords() {
        #expect(marked("the color is set", "the colour is set") == ["the color is set", "the colo⟦u⟧r is set"])
        #expect(marked("func recieve(x)", "func receive(x)") == ["func rec⟦ie⟧ve(x)", "func rec⟦ei⟧ve(x)"])
        // More than a letter or two takes in the whole part of the name.
        #expect(marked("let fileListManager = x", "let fileListController = x")
            == ["let fileList⟦Manager⟧ = x", "let fileList⟦Controller⟧ = x"])
        #expect(marked("parseJSONData(x)", "parseJSONFile(x)") == ["parseJSON⟦Data⟧(x)", "parseJSON⟦File⟧(x)"])
        #expect(marked("let first_long_name = x", "let first_long_value = x")
            == ["let first_long_⟦name⟧ = x", "let first_long_⟦value⟧ = x"])
    }

    @Test("a changed number is highlighted whole")
    func numbers() {
        #expect(marked("timeout = 3000", "timeout = 3001") == ["timeout = ⟦3000⟧", "timeout = ⟦3001⟧"])
        #expect(marked("scale(1.25)", "scale(1.50)") == ["scale(1.⟦25⟧)", "scale(1.⟦50⟧)"])
        // Also inside a word.
        #expect(marked("margin: 300px", "margin: 301px") == ["margin: ⟦300⟧px", "margin: ⟦301⟧px"])
        #expect(marked("let userName1 = x", "let userName12 = x") == ["let userName⟦1⟧ = x", "let userName⟦12⟧ = x"])
    }

    @Test("punctuation-only edits highlight just the punctuation")
    func punctuation() {
        #expect(marked("f(a, b)", "f(a; b)") == ["f(a⟦,⟧ b)", "f(a⟦;⟧ b)"])
        #expect(marked("if a == b", "if a != b") == ["if a ⟦=⟧= b", "if a ⟦!⟧= b"])
        #expect(marked("return x", "return x;") == ["return x", "return x⟦;⟧"])
    }

    @Test("changed words with one space or symbol between them are one highlight")
    func neighbors() {
        #expect(marked("say good morning to all", "say fine evening to all")
            == ["say ⟦good morning⟧ to all", "say ⟦fine evening⟧ to all"])
        #expect(marked("total = a + b;", "total = c + d;") == ["total = ⟦a⟧ + ⟦b⟧;", "total = ⟦c⟧ + ⟦d⟧;"])
    }

    @Test("only added or removed whitespace is highlighted")
    func whitespace() {
        #expect(marked("  value", "    value") == ["  value", "  ⟦  ⟧value"])
        #expect(marked("a  = 1", "a = 1") == ["a ⟦ ⟧= 1", "a = 1"])
    }

    @Test("emoji count as one symbol, whatever they are made of")
    func emoji() {
        #expect(marked("status 👩‍👩‍👧 done", "status 👨‍👩‍👧 done") == ["status ⟦👩‍👩‍👧⟧ done", "status ⟦👨‍👩‍👧⟧ done"])
        #expect(marked("ok 👋 hi", "ok 👋 yo") == ["ok 👋 ⟦hi⟧", "ok 👋 ⟦yo⟧"])
    }

    @Test("scripts written without spaces are compared letter by letter")
    func scriptsWithoutSpaces() {
        #expect(marked("今日は天気がいいです", "今日は天気が悪いです") == ["今日は天気が⟦い⟧いです", "今日は天気が⟦悪⟧いです"])
        #expect(marked("保存文件失败", "保存文档失败") == ["保存文⟦件⟧失败", "保存文⟦档⟧失败"])
        // Korean and Cyrillic have spaces.
        #expect(marked("파일을 새로 저장", "문서를 새로 저장") == ["⟦파일을⟧ 새로 저장", "⟦문서를⟧ 새로 저장"])
        #expect(marked("сохранить новый файл", "сохранить старый файл")
            == ["сохранить ⟦новый⟧ файл", "сохранить ⟦старый⟧ файл"])
    }

    @Test("filtered text is never highlighted and doesn't spread to the rest of its word")
    func textFilters() {
        let options = LineMatchOptions(filters: TextFilterSet([
            TextFilter(id: "digits", name: "Digits", pattern: #"\d+"#, isEnabled: true)
        ]))
        #expect(marked("x12 = alpha", "x345 = gamma", options: options) == ["x12 = ⟦alpha⟧", "x345 = ⟦gamma⟧"])
        #expect(marked("keep old 12 here", "keep new 345 here", options: options)
            == ["keep ⟦old⟧ 12 here", "keep ⟦new⟧ 345 here"])
    }

    @Test("with case ignored, a case change isn't highlighted")
    func ignoreCase() {
        let options = LineMatchOptions(ignoreCase: true)
        #expect(marked("SELECT name FROM users", "select email from users", options: options)
            == ["SELECT ⟦name⟧ FROM users", "select ⟦email⟧ from users"])
    }

    @Test("highlighting doesn't change which lines pair up")
    func pairing() {
        #expect(charDiff("abcdefgh", "abcdxxxx").similarity == 0.5)
        #expect(similarity("abcdefgh", "abcdxxxx") == 0.5)
        #expect(marked("abcdefgh", "abcdxxxx") == ["⟦abcdefgh⟧", "⟦abcdxxxx⟧"])
    }

    @Test("ranges are in order, apart, inside the line, and mark every change")
    func invariants() {
        var rng = SeededGenerator(seed: 167)
        let pieces = ["foo", "fooBar", "Bar", "_", "12", "7", " ", "  ", "\t", ".", "(", ")", "é", "e\u{301}", "字", "👋"]
        for _ in 0..<4_000 {
            let a = (0..<Int.random(in: 0...10, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }
            var b = a
            for _ in 0..<Int.random(in: 0...4, using: &rng) {
                let index = Int.random(in: 0...b.count, using: &rng)
                if index < b.count, Bool.random(using: &rng) { b.remove(at: index) }
                b.insert(pieces.randomElement(using: &rng)!, at: min(index, b.count))
            }
            let left = a.joined(), right = b.joined()
            let result = charDiff(left, right)
            #expect(left.hasSameBytes(as: right) == (result.left.isEmpty && result.right.isEmpty))
            for (line, ranges) in [(left, result.left), (right, result.right)] {
                #expect(ranges.allSatisfy { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= line.count })
                #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound < $1.lowerBound })
            }
        }
    }
}

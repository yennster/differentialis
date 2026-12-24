import Foundation

/// Which parts of two versions of a line to highlight: whole changed words rather than every
/// letter that differs, since letters that match by chance would break a rewritten word into
/// fragments. Only a word that stays mostly the same (`color` / `colour`) is highlighted in part.
/// Ranges are `Character` offsets.
enum WordDiff {
    private enum Kind { case word, number, space, symbol }

    /// A run of one kind of character, or a single symbol or ideograph.
    private struct Token {
        var kind: Kind
        var range: Range<Int>
    }

    /// How many added words after the last pair a removed word is compared with, looking for its
    /// edited version.
    private static let pairingWindow = 8

    /// The changed ranges on each side. Characters in `excluded` (text filter matches) are never
    /// highlighted, and neither is the rest of a word because of them.
    static func highlights(_ a: [ExactCharacter], _ b: [ExactCharacter],
                           excluded: (left: [Range<Int>], right: [Range<Int>]) = ([], []))
        -> (left: [Range<Int>], right: [Range<Int>]) {
        let left = tokens(a, splitAt: excluded.left), right = tokens(b, splitAt: excluded.right)
        var changedLeft: [Range<Int>] = [], changedRight: [Range<Int>] = []
        var removed: [Token] = [], added: [Token] = []

        func flush() {
            var next = 0
            for token in removed {
                let window = next..<min(added.count, next + pairingWindow)
                var parts: (left: Range<Int>, right: Range<Int>)?
                for candidate in window {
                    parts = changedParts(token, added[candidate], a, b)
                    guard let parts else { continue }
                    changedRight += added[next..<candidate].map(\.range)
                    changedRight.append(parts.right)
                    next = candidate + 1
                    break
                }
                changedLeft.append(parts?.left ?? token.range)
            }
            changedRight += added[next...].map(\.range)
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
        }
        // Each distinct token as a number, which compares much faster than its characters.
        var ids: [ArraySlice<ExactCharacter>: Int] = [:]
        func id(_ token: ArraySlice<ExactCharacter>) -> Int {
            if let id = ids[token] { return id }
            ids[token] = ids.count
            return ids.count - 1
        }
        for edit in myersDiff(left.map { id(a[$0.range]) }, right.map { id(b[$0.range]) }) {
            switch edit {
            case .equal: flush()
            case .delete(let i): removed.append(left[i])
            case .insert(let j): added.append(right[j])
            }
        }
        flush()
        return (joined(changedLeft, a, excluded: excluded.left),
                joined(changedRight, b, excluded: excluded.right))
    }

    // MARK: - Tokens

    private static func tokens(_ line: [ExactCharacter], splitAt excluded: [Range<Int>]) -> [Token] {
        let cuts = Set(excluded.flatMap { [$0.lowerBound, $0.upperBound] })
        var tokens: [Token] = []
        for (index, character) in line.enumerated() {
            let (kind, standsAlone) = kind(of: character.character)
            if !standsAlone, !cuts.contains(index), let last = tokens.last, last.range.upperBound == index,
               let merged = merged(last.kind, kind), !Self.kind(of: line[index - 1].character).standsAlone {
                tokens[tokens.count - 1] = Token(kind: merged, range: last.range.lowerBound..<index + 1)
            } else {
                tokens.append(Token(kind: kind, range: index..<index + 1))
            }
        }
        return tokens
    }

    /// The kind of a token of one kind that goes on with another, nil when it doesn't go on.
    private static func merged(_ token: Kind, _ next: Kind) -> Kind? {
        switch (token, next) {
        case (.space, .space): return .space
        case (.number, .number): return .number
        case (.word, .word), (.word, .number), (.number, .word): return .word
        default: return nil
        }
    }

    private static func kind(of character: Character) -> (kind: Kind, standsAlone: Bool) {
        if character.isNumber { return (.number, false) }
        if character.isLetter { return (.word, isWrittenWithoutSpaces(character)) }
        if character == "_" { return (.word, false) }
        return character.isWhitespace ? (.space, false) : (.symbol, true)
    }

    /// Letters of scripts that put no spaces between words (Chinese, Japanese, Thai, Lao, Burmese,
    /// Khmer). A run of them can be a whole sentence, so each counts as a word of its own.
    private static func isWrittenWithoutSpaces(_ character: Character) -> Bool {
        switch character.unicodeScalars.first!.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x312F, 0x31A0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    // MARK: - Inside a word

    /// What changed between two versions of one word, nil when they aren't the same word: when half
    /// of the longer one or less is shared at its two ends. A changed number is a new number, but
    /// for spaces only the ones added or removed count.
    private static func changedParts(_ left: Token, _ right: Token, _ a: [ExactCharacter],
                                     _ b: [ExactCharacter]) -> (left: Range<Int>, right: Range<Int>)? {
        guard left.kind == right.kind, left.kind == .word || left.kind == .space else { return nil }
        let shorter = min(left.range.count, right.range.count), longer = max(left.range.count, right.range.count)
        guard left.kind == .space || shorter * 2 > longer else { return nil }
        var prefix = 0
        while prefix < shorter, a[left.range.lowerBound + prefix] == b[right.range.lowerBound + prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              a[left.range.upperBound - 1 - suffix] == b[right.range.upperBound - 1 - suffix] { suffix += 1 }
        guard left.kind == .space || (prefix + suffix) * 2 > longer else { return nil }

        // Past a letter or two, take in the rest of the part of the name that changed, so that
        // `fileManager` / `fileController` doesn't leave out the "r" they both end with.
        if left.kind == .word, longer - prefix - suffix > 2 {
            func isPartStart(_ offset: Int, fromEnd: Bool) -> Bool {
                startsPart(a, fromEnd ? left.range.upperBound - offset : left.range.lowerBound + offset, in: left.range)
                    || startsPart(b, fromEnd ? right.range.upperBound - offset : right.range.lowerBound + offset, in: right.range)
            }
            while prefix > 0, !isPartStart(prefix, fromEnd: false) { prefix -= 1 }
            while suffix > 0, !isPartStart(suffix, fromEnd: true) { suffix -= 1 }
        }
        // A number inside a word is one thing too: `16px` / `18px` marks 16 and 18, not 6 and 8.
        func isDigit(_ line: [ExactCharacter], _ index: Int, in word: Range<Int>) -> Bool {
            word.contains(index) && line[index].character.isNumber
        }
        while prefix > 0, isDigit(a, left.range.lowerBound + prefix - 1, in: left.range),
              isDigit(a, left.range.lowerBound + prefix, in: left.range)
                || isDigit(b, right.range.lowerBound + prefix, in: right.range) { prefix -= 1 }
        while suffix > 0, isDigit(a, left.range.upperBound - suffix, in: left.range),
              isDigit(a, left.range.upperBound - suffix - 1, in: left.range)
                || isDigit(b, right.range.upperBound - suffix - 1, in: right.range) { suffix -= 1 }
        return (left.range.lowerBound + prefix..<left.range.upperBound - suffix,
                right.range.lowerBound + prefix..<right.range.upperBound - suffix)
    }

    /// Whether a part of a name starts at `index`: `userName`, `user_name`, `user2`, `JSONData`.
    private static func startsPart(_ line: [ExactCharacter], _ index: Int, in word: Range<Int>) -> Bool {
        guard index > word.lowerBound, index < word.upperBound else { return true }
        let before = line[index - 1].character, after = line[index].character
        return before == "_" || after == "_" || after.isUppercase && !before.isUppercase
            || after.isNumber != before.isNumber
            || after.isUppercase && index + 1 < word.upperBound && line[index + 1].character.isLowercase
    }

    // MARK: - Ranges

    /// `ranges` without empty ones, joined where they touch or only one space or symbol is between
    /// them, so changed neighbors read as one change.
    private static func joined(_ ranges: [Range<Int>], _ line: [ExactCharacter],
                               excluded: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in TextFilterSet.subtracting(excluded, from: ranges) where !range.isEmpty {
            if let last = result.last,
               last.upperBound == range.lowerBound
                || last.upperBound + 1 == range.lowerBound && isSeparator(line[last.upperBound].character) {
                result[result.count - 1] = last.lowerBound..<range.upperBound
            } else {
                result.append(range)
            }
        }
        return excluded.isEmpty ? result : TextFilterSet.subtracting(excluded, from: result)
    }

    private static func isSeparator(_ character: Character) -> Bool {
        let kind = kind(of: character).kind
        return kind == .space || kind == .symbol
    }
}

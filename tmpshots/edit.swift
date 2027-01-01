import AppKit
final class D: NSObject, NSTextStorageDelegate {
    func textStorage(_ s: NSTextStorage, didProcessEditing m: NSTextStorageEditActions, range r: NSRange, changeInLength d: Int) {
        print("edited mask \(m.rawValue) range \(r) delta \(d) length \(s.length)")
    }
}
MainActor.assumeIsolated {
    let d = D()
    for rich in [false, true] {
        for (at, what) in [(11, "x"), (8, "x"), (0, "/*")] {
            let v = NSTextView(usingTextLayoutManager: false)
            v.isRichText = rich
            v.frame = NSRect(x: 0, y: 0, width: 600, height: 120)
            v.string = "let a\nlet b\nlet c\nlet d"
            v.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
            v.textStorage!.delegate = d
            print("rich \(rich) insert \(what) at \(at)")
            v.insertText(what, replacementRange: NSRange(location: at, length: 0))
            let lm = v.layoutManager!
            for r in [NSRange(location: 6, length: 6), NSRange(location: 6, length: 7)] {
                let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                var n = 0
                lm.enumerateLineFragments(forGlyphRange: g) { _, _, _, _, _ in n += 1 }
                print("  chars \(r) glyphs \(g) lines \(n)")
            }
        }
    }
}

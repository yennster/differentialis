import Foundation
func dump(_ name: String, _ md: String) {
  print("=== \(name)")
  do {
    let s = try AttributedString(markdown: md, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible, appliesSourcePositionAttributes: true))
    for r in s.runs {
      let p = r.presentationIntent?.components.map { "\($0.kind)#\($0.identity)" }.joined(separator: " < ") ?? "nil"
      print("\(String(reflecting: String(s[r.range].characters))) | \(p) | inline=\(r.inlinePresentationIntent.map{String($0.rawValue)} ?? "-") link=\(r.link?.absoluteString ?? "-") img=\(r.imageURL?.absoluteString ?? "-") alt=\(r.alternateDescription ?? "-") pos=\(r.markdownSourcePosition.map{"\($0.startLine):\($0.startColumn)-\($0.endLine):\($0.endColumn)"} ?? "-")")
    }
  } catch { print("ERR", error) }
}
dump("basic", "# Hi **b** `c` ~~s~~ *i*\n\nLine one\nsoft  \nhard\\\nbreak <kbd>x</kbd> <br> &amp; &lt;\n\n---\n\nSetext\n---\n")
dump("lists", "- [ ] todo\n- [x] done **b**\n- plain\n\n  second para\n  1. nested\n  2. two\n\n     ```swift\n     let x = 1\n     ```\n\n3. three\n4. four\n\n> quote\n> - in quote\n>\n> > deep\n\n-\n- a\n")
dump("table", "| A | B | C |\n|:--|:-:|--:|\n| 1 | **2** `x\\|y` | |\n| [l](http://e.com) | | ![alt](p.png) |\n\nafter\n")
dump("html", "<p align=\"center\">\n<img src=\"x.png\">\n</p>\n\n<!-- hidden -->\n\ntext <!-- inline --> more\n\n<details>\n<summary>S</summary>\n\nbody\n\n</details>\n")
dump("links", "[rel](docs/a.md) [js](javascript:alert(1)) https://auto.example.com <https://e.com> ![](nop.png) ![a b](https://x/y.png \"title\") [ref][1] [bad](http://a b) [![badge](https://b/s.svg)](https://l) [spaces](<a b.md>) [uni](https://e.com/é)\n\n[1]: https://r.example\n")
dump("code", "```js {1}\nlet a\n\nb\n```\n\n    indented\n\n```\n```\n\n```unclosed\nx")
dump("attr", "^[ext](inflect: true) foot[^1]\n\n[^1]: note\n")
dump("blank", ""); dump("ws", "\n\n"); dump("crlf", "a\r\nb\r\n\r\n- c\r\n"); dump("uni", "e\u{301} 👩‍👩‍👧 \u{0}nul\n")
dump("softcode", "a `b\nc` d\n\n1) paren\n2) x\n\n* star\n+ plus\n")
for (n, md) in [("quotes", String(repeating: ">", count: 20000) + " x"), ("lists", (0..<3000).map { String(repeating: " ", count: $0 * 2) + "- a" }.joined(separator: "\n")), ("brackets", String(repeating: "[", count: 50000)), ("emph", String(repeating: "*a **b ", count: 20000)), ("big", String(repeating: "# T\n\nSome *para* text with `code`.\n\n- a\n- b\n\n", count: 20000)), ("quotes300", String(repeating: ">", count: 300) + " x")] {
  let t = Date()
  let g = DispatchGroup(); g.enter()
  Task.detached { let s = try? AttributedString(markdown: md, options: .init(interpretedSyntax: .full)); var d = 0; if let s { for r in s.runs { d = max(d, r.presentationIntent?.components.count ?? 0) } }; print("stress \(n) bytes=\(md.utf8.count) ok=\(s != nil) depth=\(d) \(Date().timeIntervalSince(t))s"); fflush(stdout); g.leave() }
  if g.wait(timeout: .now() + 60) == .timedOut { print("stress \(n) TIMEOUT"); fflush(stdout) }
}

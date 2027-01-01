import CoreGraphics
import Foundation
// clicks double|control x y | clicks drag x y x2 y2
let a = CommandLine.arguments, n = a.dropFirst(2).compactMap { Double($0) }, p = CGPoint(x: n[0], y: n[1])
func post(_ t: CGEventType, _ p: CGPoint, _ count: Int64 = 1) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
    e.setIntegerValueField(.mouseEventClickState, value: count)
    if a[1] == "control" { e.flags = .maskControl }
    e.post(tap: .cghidEventTap); usleep(60_000)
}
post(.mouseMoved, p); post(.leftMouseDown, p)
if a[1] == "drag" { let q = CGPoint(x: n[2], y: n[3])
    for i in 1...20 { let f = Double(i) / 20; post(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f)) }
    post(.leftMouseUp, q) } else { post(.leftMouseUp, p) }
if a[1] == "double" { post(.leftMouseDown, p, 2); post(.leftMouseUp, p, 2) }

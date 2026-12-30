import CoreGraphics
import Foundation
// mouse x y [x2 y2]: click, or drag
let moveOnly = CommandLine.arguments.last == "move"
let a = CommandLine.arguments.dropFirst().compactMap { Double($0) }
func post(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60_000) }
let p = CGPoint(x: a[0], y: a[1])
post(.mouseMoved, p); if moveOnly { exit(0) }
post(.leftMouseDown, p)
if a.count == 4 { for i in 1...20 { post(.leftMouseDragged, CGPoint(x: a[0] + (a[2] - a[0]) * Double(i) / 20, y: a[1])) }; post(.leftMouseUp, CGPoint(x: a[2], y: a[3])) } else { post(.leftMouseUp, p) }

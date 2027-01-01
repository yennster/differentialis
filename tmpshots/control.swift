import CoreGraphics
import Foundation
// control flag|held x y: a control-click, with only the event's flag or with the key held down
let a = CommandLine.arguments, p = CGPoint(x: Double(a[2])!, y: Double(a[3])!), s = CGEventSource(stateID: .hidSystemState)
func key(_ down: Bool) { let e = CGEvent(keyboardEventSource: s, virtualKey: 59, keyDown: down)!; e.type = .flagsChanged; e.flags = down ? .maskControl : []; e.post(tap: .cghidEventTap); usleep(200_000) }
if a[1] == "held" { key(true) }
for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    let e = CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
    e.flags = .maskControl; e.setIntegerValueField(.mouseEventClickState, value: 1); e.post(tap: .cghidEventTap); usleep(80_000) }
if a[1] == "held" { key(false) }

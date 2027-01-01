import CoreGraphics
import Foundation
// keys type <text> | keys clear
let s = CGEventSource(stateID: .hidSystemState)
func press(_ code: CGKeyCode, _ text: String? = nil, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: s, virtualKey: code, keyDown: down)!
        if let text { let u = Array(text.utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
        e.flags = flags; e.post(tap: .cghidEventTap); usleep(20_000)
    }
}
if CommandLine.arguments[1] == "clear" { press(0, nil, .maskCommand); usleep(300_000); press(51) }
else { for c in CommandLine.arguments[2] { press(0, String(c)); usleep(130_000) } }

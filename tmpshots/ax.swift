import AppKit
import ApplicationServices
// ax <pid> dump | press <text> [n] | menu <Menu> <Item> | click <text> [n]
let args = CommandLine.arguments
let app = AXUIElementCreateApplication(pid_t(args[1])!)
AXUIElementSetMessagingTimeout(app, 5)
func attr(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v }
func text(_ e: AXUIElement) -> String {
    ["AXTitle", "AXDescription", "AXHelp", "AXValue"].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }.map { String($0.prefix(90)) }.joined(separator: " | ")
}
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func walk(_ e: AXUIElement, _ depth: Int, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
    if visit(e, depth) { return true }
    guard depth < 45 else { return false }
    for c in attr(e, "AXChildren") as? [AXUIElement] ?? [] where walk(c, depth + 1, visit) { return true }
    return false
}
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
let windows = attr(app, "AXWindows") as? [AXUIElement] ?? []
print("trusted", AXIsProcessTrusted(), "windows", windows.count)
switch args[2] {
case "dump":
    for w in windows { _ = walk(w, 0) { e, d in
        let t = text(e); if !t.isEmpty { print(String(repeating: " ", count: d) + role(e), t.replacingOccurrences(of: "\n", with: "⏎"), frame(e)) }; return false } }
case "menu":
    guard let bar = attr(app, "AXMenuBar") else { print("no menu bar"); exit(1) }
    var hit = false
    for m in attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement] ?? [] where attr(m, "AXTitle") as? String == args[3] {
        hit = walk(m, 0) { e, d in
            guard d > 0, attr(e, "AXTitle") as? String == args[4] else { return false }
            print("enabled", attr(e, "AXEnabled") ?? "nil" as NSString, AXUIElementPerformAction(e, "AXPress" as CFString).rawValue); return true }
    }
    print(hit ? "ok" : "MISSING \(args[4])")
case "scroll":
    let f = frame(windows[0])
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: f.midX, y: f.midY), mouseButton: .left)?.post(tap: .cghidEventTap)
    for _ in 0..<Int(args[3])! { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -100, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); usleep(20_000) }
default:
    var n = args.count > 4 ? Int(args[4])! : 1, found: AXUIElement?
    for w in windows where found == nil { _ = walk(w, 0) { e, _ in
        guard text(e).contains(args[3]), args[2] == "click" || !["AXStaticText", "AXGroup", "AXWindow"].contains(role(e)) else { return false }
        n -= 1; if n == 0 { found = e; return true }; return false } }
    guard let e = found else { print("MISSING \(args[3])"); exit(1) }
    let f = frame(e); print(role(e), text(e), f)
    if args[2] == "showmenu" { print("showmenu", AXUIElementPerformAction(e, "AXShowMenu" as CFString).rawValue) }
    else if args[2] == "press" { print("press", AXUIElementPerformAction(e, "AXPress" as CFString).rawValue) }
    else { let p = CGPoint(x: f.midX, y: f.midY)
        for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(80_000) } }
}

import AppKit
import ApplicationServices
// edges <pid> <text>: right-clicks across and down the list row holding <text>, and says where a menu opens
let pid = pid_t(CommandLine.arguments[1])!, wanted = CommandLine.arguments[2]
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 5)
func attr(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v }
func kids(_ e: AXUIElement) -> [AXUIElement] { attr(e, "AXChildren") as? [AXUIElement] ?? [] }
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func has(_ e: AXUIElement) -> Bool {
    for n in ["AXTitle", "AXDescription", "AXValue"] { if let t = attr(e, n) as? String, t.contains(wanted) { return true } }
    return kids(e).contains(where: has)
}
var table: AXUIElement?
func find(_ e: AXUIElement) -> AXUIElement? {
    if role(e) == "AXRow" { return has(e) ? e : nil }
    for c in kids(e) { if let r = find(c) { if table == nil, ["AXOutline", "AXTable", "AXList"].contains(role(e)) { table = e }; return r } }
    return nil
}
guard let row = (attr(app, "AXWindows") as? [AXUIElement] ?? []).lazy.compactMap(find).first else { print("MISSING row \(wanted)"); exit(1) }
let f = frame(row)
print("row", f, "list", table.map { frame($0) } ?? .zero)
for c in kids(row) { print("  child", role(c), frame(c)); for d in kids(c) { print("    child", role(d), frame(d)) } }
func menuOpen() -> Bool {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).contains {
        ($0["kCGWindowOwnerPID"] as? Int).map(pid_t.init) == pid && $0["kCGWindowLayer"] as? Int == 101 }
}
func key(_ code: CGKeyCode) { for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: d)?.post(tap: .cghidEventTap); usleep(30_000) } }
func probe(_ x: CGFloat, _ y: CGFloat) -> Bool {
    let p = CGPoint(x: x, y: y)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(80_000)
    for t in [CGEventType.rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .right)?.post(tap: .cghidEventTap); usleep(80_000) }
    var open = false
    for _ in 0..<12 { usleep(80_000); if menuOpen() { open = true; break } }
    if open { key(53); for _ in 0..<20 { usleep(80_000); if !menuOpen() { break } } }
    return open
}
_ = probe(f.midX, f.midY); sleep(1)
let xs: [CGFloat] = [1, 4, 7, 9, 11, 14, 18, 24, f.width / 2, f.width - 24, f.width - 18, f.width - 14, f.width - 11, f.width - 9, f.width - 7, f.width - 4, f.width - 1]
let ys: [CGFloat] = [1, 2, 3, 4, 5, 6, 8, f.height / 2, f.height - 8, f.height - 6, f.height - 5, f.height - 4, f.height - 3, f.height - 2, f.height - 1]
print("across, middle:", xs.map { "\(Int($0)):\(probe(f.minX + $0, f.midY) ? "menu" : "NONE")" }.joined(separator: " "))
print("down, middle:  ", ys.map { "\(Int($0)):\(probe(f.midX, f.minY + $0) ? "menu" : "NONE")" }.joined(separator: " "))

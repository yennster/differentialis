import CoreGraphics
import Foundation
// winid <pid>: the pid's normal windows, front first: "id x y w h title"
let pid = Int(CommandLine.arguments[1])!
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
where w["kCGWindowOwnerPID"] as? Int == pid && w["kCGWindowLayer"] as? Int == 0 {
    let b = w["kCGWindowBounds"] as! [String: Double]
    print(w["kCGWindowNumber"]!, Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!), w["kCGWindowName"] ?? "")
}

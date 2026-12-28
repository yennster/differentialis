import CoreGraphics
import Foundation
func p(_ x: Double, _ y: Double) { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(22_000) }
let stops = [(560.0,420.0),(700,470),(760,520),(700,560),(560,800),(480,840),(520,600),(1180,430),(1250,500),(1130,600)]
for (a,b) in zip(stops, stops.dropFirst()) { for i in 0..<40 { let t = Double(i)/40, e = t*t*(3-2*t); p(a.0+(b.0-a.0)*e, a.1+(b.1-a.1)*e) } }

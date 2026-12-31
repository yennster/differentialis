import CoreGraphics
import Foundation
var left = Int(CommandLine.arguments[1])!
while left != 0 { let step = max(-40, min(40, left)); left -= step
    CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(step), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); usleep(20_000) }

import AppKit
import ImageIO
// probe info|thumb|draw|drawns <file> [halvings]
let mode = CommandLine.arguments[1], file = CommandLine.arguments[2]
let n = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 1
let data = try! Data(contentsOf: URL(fileURLWithPath: file))
func peak() -> String { var i = rusage_info_current(); let r = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) } }
    return r == 0 ? "peak \(i.ri_lifetime_max_phys_footprint >> 20) MB now \(i.ri_phys_footprint >> 20) MB" : "?" }
func sample(_ cg: CGImage) -> String {
    var out: [String] = []
    for (fx, fy) in [(0.01, 0.01), (0.43, 0.43), (0.99, 0.99)] {
        let r = CGRect(x: Double(cg.width) * fx, y: Double(cg.height) * fy, width: 1, height: 1).integral
        guard let c = cg.cropping(to: r) else { out.append("nocrop"); continue }
        var p = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: 1, height: 1)); out.append("\(p)")
    }
    return out.joined(separator: " ")
}
let t = Date()
let src = CGImageSourceCreateWithData(data as CFData, nil)
switch mode {
case "info":
    let img = NSImage(data: data)
    print(file, "nsimage", img != nil, "size", img?.size ?? .zero, "reps", img?.representations.map { "\(type(of: $0)) \($0.pixelsWide)x\($0.pixelsHigh) bpp \(($0 as? NSBitmapImageRep)?.bitsPerPixel ?? -1) cg \(($0 as? NSBitmapImageRep)?.cgImage != nil)" } ?? [])
    if let s = src { print("  count", CGImageSourceGetCount(s), "status", CGImageSourceGetStatus(s).rawValue, "at0", CGImageSourceGetStatusAtIndex(s, 0).rawValue, "cg", CGImageSourceCreateImageAtIndex(s, 0, nil).map { "\($0.width)x\($0.height)" } ?? "nil", "thumb", CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 100] as CFDictionary).map { "\($0.width)x\($0.height) \(sample($0))" } ?? "nil") }
case "thumb":
    let p = CGImageSourceCopyPropertiesAtIndex(src!, 0, nil) as! [CFString: Any]
    let w = p[kCGImagePropertyPixelWidth] as! Int, h = p[kCGImagePropertyPixelHeight] as! Int
    let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: (max(w, h) + (1 << n) - 1) >> n]
    let cg = CGImageSourceCreateThumbnailAtIndex(src!, 0, o as CFDictionary)
    print(file, "thumb", cg.map { "\($0.width)x\($0.height) bpc \($0.bitsPerComponent) bpp \($0.bitsPerPixel) \($0.colorSpace?.name as String? ?? "?")" } ?? "nil", String(format: "%.1fs", -t.timeIntervalSinceNow), peak(), cg.map(sample) ?? "")
default:
    let full = NSImage(data: data)!.representations.compactMap { ($0 as? NSBitmapImageRep)?.cgImage }.first!
    let w = (full.width + (1 << n) - 1) >> n, h = (full.height + (1 << n) - 1) >> n
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = mode == "draw" ? .high : .low
    ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
    let cg = ctx.makeImage()!
    print(file, mode, "\(w)x\(h)", String(format: "%.1fs", -t.timeIntervalSinceNow), peak(), sample(cg))
}

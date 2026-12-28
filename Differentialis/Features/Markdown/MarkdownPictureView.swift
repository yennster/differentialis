import ImageIO
import SwiftUI

/// A picture's bytes once they turned out to be a picture, and how large it is.
struct MarkdownPictureFile: Sendable {
    let data: Data
    /// As the document's readers see it, turned upright.
    let size: CGSize

    /// Formats and sizes the preview decodes. The bytes decide, not the file's name.
    private static let types: Set = ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.heic"]
    private static let maximumPixels = 50_000_000.0
    private static let maximumSide = 30_000.0
    /// The largest it is drawn, in points, and in pixels on a Retina display.
    static let maximumHeight = 420.0
    private static let maximumShownHeight = maximumHeight * 2
    private static let maximumShownWidth = 2_400.0

    /// Reads only the header.
    init?(_ data: Data) {
        guard let source = Self.source(data),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1, max(width, height) <= Self.maximumSide, width * height <= Self.maximumPixels else { return nil }
        let isSideways = (5...8).contains((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        self.data = data
        size = isSideways ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private static func source(_ data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, types.contains(type) else { return nil }
        return source
    }

    /// The picture, no larger than the preview needs.
    func decoded() -> NSImage? {
        let scale = min(1, Self.maximumShownHeight / size.height, Self.maximumShownWidth / size.width)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, (max(size.width, size.height) * scale).rounded(.up)),
        ]
        return Self.source(data).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            .map { NSImage(cgImage: $0, size: size) }
    }
}

/// A picture in the Markdown preview, at its own size or as large as fits.
struct MarkdownPictureView: View {
    let id: String
    let file: MarkdownPictureFile
    let label: String
    /// Set for a picture that changed.
    var border: Color?
    @State private var image: NSImage?
    @State private var isBroken = false

    /// Decoded pictures, by `id`, so that one shown many times is in memory once.
    private static let cache: Unchecked<NSCache<NSString, NSImage>> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 << 20
        return Unchecked(cache)
    }()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.primary.opacity(0.05)
                if isBroken { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) }
            }
        }
        .aspectRatio(file.size, contentMode: .fit)
        .clipShape(shape)
        .overlay {
            if let border { shape.inset(by: -3).strokeBorder(border, lineWidth: 2) }
        }
        .frame(maxWidth: file.size.width, maxHeight: min(file.size.height, MarkdownPictureFile.maximumHeight), alignment: .leading)
        .padding(border == nil ? 0 : 3)
        .help(label)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .task(id: id) { await load() }
        // A lazy stack keeps the state of rows that scrolled away.
        .onDisappear { image = nil }
    }

    private func load() async {
        let file = file, key = id, cache = Self.cache
        let stop = RenderCancellation()
        let result = await withTaskCancellationHandler {
            await LargeWork.decoding.run { () -> Unchecked<NSImage?> in
                if let known = cache.value.object(forKey: key as NSString) { return Unchecked(known) }
                guard !stop.isCancelled, let image = file.decoded() else { return Unchecked(nil) }
                let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
                cache.value.setObject(image, forKey: key as NSString, cost: pixels * 4)
                return Unchecked(image)
            }
        } onCancel: {
            stop.cancel()
        }.value
        guard !Task.isCancelled else { return }
        image = result
        isBroken = result == nil
    }
}

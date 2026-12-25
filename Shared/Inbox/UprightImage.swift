import CoreGraphics
import Foundation
import ImageIO

/// Decodes a photo the way text is read from it: turned upright and no larger than it needs to be.
enum UprightImage {
    /// The picture upright, no larger than `maximumPixels` on its longest side. Nil when it can't be decoded.
    static func make(_ data: Data, maximumPixels: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { make($0, maximumPixels: maximumPixels) }
    }

    /// The picture upright, small enough for an extension, which gets far less memory than the app.
    /// Nil when it can't be decoded.
    static func makeForExtension(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        // one that doesn't say its size is still read, at the size a large picture gets
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
              let height = properties?[kCGImagePropertyPixelHeight] as? Int
        else { return make(source, maximumPixels: 2_016) }
        return make(source, maximumPixels: extensionSide(width: width, height: height))
    }

    /// The longest side an extension reads a picture at. Every iPhone screenshot has fewer than four million
    /// pixels and is read at full size. Anything larger, such as a camera photo, is read at the size of half a
    /// 12-megapixel photo: a JPEG is opened straight at half size, but any larger and all of it is opened first.
    static func extensionSide(width: Int, height: Int) -> Int {
        let longest = max(width, height), count = Double(width) * Double(height)
        guard count > 4_000_000 else { return min(longest, 4_000) }
        return min(Int(Double(longest) * (2_016 * 1_512 / count).squareRoot()), 4_000)
    }

    private static func make(_ source: CGImageSource, maximumPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

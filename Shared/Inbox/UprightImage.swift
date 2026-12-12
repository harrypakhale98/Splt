import CoreGraphics
import Foundation
import ImageIO

/// Decodes a photo the way text is read from it: turned upright and no larger than it needs to be.
enum UprightImage {
    /// The picture upright, no larger than `maximumPixels` on its longest side. Nil when it can't be decoded.
    static func make(_ data: Data, maximumPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Splt

/// A photo opened too large can take all the memory the share extension gets.
@Suite("Photos in the share extension")
struct SharedPhotoSizeTests {
    @Test(arguments: [
        // iPhone screenshots, read as they are
        (1_320, 2_868, 2_868),
        (1_206, 2_622, 2_622),
        (640, 400, 640),
        // camera photos of 12, 24 and 48 megapixels, either way up
        (3_024, 4_032, 2_016),
        (4_032, 3_024, 2_016),
        (4_284, 5_712, 2_015),
        (6_048, 8_064, 2_016),
        // a long page joined from several screenshots keeps its width as far as it can
        (1_320, 8_000, 4_000),
        (400, 9_000, 4_000),
    ])
    func aPictureIsReadNoLargerThanAnExtensionCanHold(width: Int, height: Int, side: Int) {
        // a rounding step either way changes nothing
        #expect(abs(UprightImage.extensionSide(width: width, height: height) - side) <= 1)
    }

    @Test func aLargePhotoIsTurnedUprightAndMadeSmaller() throws {
        // stored on its side, as a camera stores a portrait photo
        let image = try #require(UprightImage.makeForExtension(jpeg(width: 3_000, height: 2_000, orientation: 6)))
        #expect(image.width < image.height)
        #expect(image.height < 3_000)
        #expect(image.height <= UprightImage.extensionSide(width: 3_000, height: 2_000))
        #expect(UprightImage.makeForExtension(Data([1, 2, 3])) == nil)
    }

    private func jpeg(width: Int, height: Int, orientation: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        _ = CGImageDestinationFinalize(destination)
        return data as Data
    }
}

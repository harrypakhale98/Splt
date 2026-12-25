import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

enum QRCodeImage {
    /// A crisp QR code for `text`, scaled up so it stays sharp. Text over 2,331 bytes gets less error
    /// correction, which makes room for 2,953. Nil when the text is longer than any QR code holds.
    static func make(from text: String, scale: CGFloat = 8) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        let codes = ["M", "L"].lazy.compactMap { level in
            filter.correctionLevel = level
            return filter.outputImage
        }
        guard let output = codes.first else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

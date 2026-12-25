import AVFAudio
import CoreGraphics
import Foundation
import SpltCore
import Synchronization
import Testing
import UIKit
@testable import Splt

/// Reads one line from each page, naming the page by its width, and can say a receipt was cut out of it.
private final class WidthRecognizer: ReceiptTextRecognizing {
    let cutsOut: Bool
    private let whole = Mutex<[Int]>([])
    var wholeReads: [Int] { whole.withLock { $0 } }

    init(cutsOut: Bool = false) {
        self.cutsOut = cutsOut
    }

    func recognizeLines(in image: CGImage) async throws -> [ReceiptTextLine] {
        whole.withLock { $0.append(image.width) }
        return [line(image)]
    }

    func recognizeStraightenedLines(in image: CGImage) async throws -> [ReceiptTextLine]? {
        cutsOut ? [line(image)] : nil
    }

    private func line(_ image: CGImage) -> ReceiptTextLine {
        ReceiptTextLine(text: "Soup \(image.width).00", boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.03))
    }
}

@Suite("Receipt pages")
struct ReceiptPagesTests {
    private func page(width: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: 90), format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: 90))
        }
    }

    @Test func everyPageIsReadInOrderAndOneThatIsNoImageIsSkipped() async {
        let recognizer = WidthRecognizer()
        let scanner = VisionReceiptScanner(recognizer: recognizer, repairer: nil)
        let receipt = await scanner.scan(pages: [page(width: 40), Data([1, 2, 3]), page(width: 60)])
        #expect(recognizer.wholeReads == [40, 60])
        #expect(receipt.items.map(\.total) == [usdAmount(4000), usdAmount(6000)])
    }

    /// A cut out page that does not add up is read whole too, from its own photo.
    @Test func theSecondReadingOpensTheRightPages() async {
        let recognizer = WidthRecognizer(cutsOut: true)
        let scanner = VisionReceiptScanner(recognizer: recognizer, repairer: nil)
        _ = await scanner.scan(pages: [Data([1, 2, 3]), page(width: 40), page(width: 60)])
        #expect(recognizer.wholeReads == [40, 60])
    }

    // MARK: The microphone

    @Test func aCallEndsDictationAndItsEndDoesNot() {
        func notification(_ type: AVAudioSession.InterruptionType) -> Notification {
            Notification(
                name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue]
            )
        }
        #expect(SpeechDictationService.beginsInterruption(notification(.began)))
        #expect(!SpeechDictationService.beginsInterruption(notification(.ended)))
        #expect(!SpeechDictationService.beginsInterruption(Notification(name: AVAudioSession.interruptionNotification)))
    }

    /// A tap at another rate than the microphone's ends the app, as when headphones went in just before it.
    @Test func aMicrophoneThatChangedIsNeverTappedInTheOldFormat() throws {
        func format(_ rate: Double) throws -> AVAudioFormat {
            try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
        }
        #expect(SpeechDictationService.canTap(try format(48_000), on: try format(48_000)))
        #expect(!SpeechDictationService.canTap(try format(48_000), on: try format(24_000)))
        #expect(!SpeechDictationService.canTap(try format(48_000), on: AVAudioFormat()))
    }
}

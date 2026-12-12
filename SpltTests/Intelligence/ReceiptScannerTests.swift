import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SpltCore
import Testing
@testable import Splt

private struct StubRecognizer: ReceiptTextRecognizing {
    var lines: [ReceiptTextLine]
    var fails = false

    func recognizeLines(in image: CGImage) async throws -> [ReceiptTextLine] {
        if fails { throw OnDeviceModel.TimedOut() }
        return lines
    }
}

/// Reads one set of lines from the receipt cut out of the photo and another from the whole photo.
private struct TwoWayRecognizer: ReceiptTextRecognizing {
    var straightened: [ReceiptTextLine]?
    var whole: [ReceiptTextLine]

    func recognizeLines(in image: CGImage) async throws -> [ReceiptTextLine] { whole }
    func recognizeStraightenedLines(in image: CGImage) async throws -> [ReceiptTextLine]? { straightened }
}

private struct StubRepairer: ReceiptNameRepairing {
    func repairNames(in receipt: ParsedReceipt) async -> ParsedReceipt {
        var changed = receipt
        changed.merchant = "Repaired"
        return changed
    }
}

private func blankImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    return context.makeImage()!
}

private func fixtureLines(dropping dropped: String? = nil, total: String = "Total 4.40") -> [ReceiptTextLine] {
    let rows: [(String, CGFloat)] = [
        ("CAFE ROMA", 0.9), ("Espresso 2.50", 0.8), ("Croissant 1.90", 0.75), (total, 0.6)
    ].filter { $0.0 != dropped }
    return rows.map { ReceiptTextLine(text: $0.0, boundingBox: CGRect(x: 0.1, y: $0.1, width: 0.5, height: 0.03)) }
}

/// Draws black text on white with Core Text so recognition can run on a real bitmap.
private func renderReceipt(_ lines: [String]) -> CGImage {
    let width = 900, height = 140 + lines.count * 90
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("Menlo" as CFString, 44, nil)
    for (index, text) in lines.enumerated() {
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.textPosition = CGPoint(x: 50, y: CGFloat(height - 110 - index * 90))
        CTLineDraw(line, context)
    }
    return context.makeImage()!
}

/// A JPEG of the given stored size, with the turn a camera writes in its metadata.
private func jpeg(width: Int, height: Int, orientation: Int = 1) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    let properties = [kCGImagePropertyOrientation: orientation] as CFDictionary
    CGImageDestinationAddImage(destination, context.makeImage()!, properties)
    _ = CGImageDestinationFinalize(destination)
    return data as Data
}

@Suite("Receipt scanner")
struct ReceiptScannerTests {
    @Test func scansThroughTheRecognizerAndParser() async {
        let scanner = VisionReceiptScanner(recognizer: StubRecognizer(lines: fixtureLines()), repairer: nil)
        let receipt = await scanner.scan([blankImage()])
        #expect(receipt.merchant == "Cafe Roma")
        #expect(receipt.items.count == 2)
        #expect(receipt.total == Money(minorUnits: 440, currencyCode: "USD"))
        #expect(receipt.isConsistent)
    }

    @Test func recognitionFailureGivesAnEmptyReceiptNotAnError() async {
        let scanner = VisionReceiptScanner(recognizer: StubRecognizer(lines: [], fails: true), repairer: nil)
        let receipt = await scanner.scan([blankImage()])
        #expect(receipt.items.isEmpty)
        #expect(receipt.issues == [.noItems, .missingTotal])
        #expect(await scanner.scan([]).items.isEmpty)
        #expect(ReceiptImage.readable(Data([1, 2, 3])) == nil)
    }

    @Test func aPortraitPhotoIsTurnedUprightBeforeReading() throws {
        // stored as 400 by 200 pixels, with the metadata saying to turn it a quarter to the right
        let image = try #require(ReceiptImage.readable(jpeg(width: 400, height: 200, orientation: 6)))
        #expect(image.width == 200)
        #expect(image.height == 400)
        let shared = try #require(UprightImage.make(jpeg(width: 400, height: 200, orientation: 6), maximumPixels: 4_000))
        #expect(shared.width == 200)
        #expect(shared.height == 400)
    }

    @Test func aLargePhotoIsReadNoLargerThanTheLimit() throws {
        let image = try #require(UprightImage.make(jpeg(width: 5_000, height: 1_000), maximumPixels: 4_000))
        #expect(max(image.width, image.height) <= 4_000)
        #expect(image.width > image.height)
    }

    @Test func repairerRunsOnlyWhenThereAreItems() async {
        let scanner = VisionReceiptScanner(recognizer: StubRecognizer(lines: fixtureLines()), repairer: StubRepairer())
        #expect(await scanner.scan([blankImage()]).merchant == "Repaired")
        let empty = VisionReceiptScanner(recognizer: StubRecognizer(lines: []), repairer: StubRepairer())
        #expect(await empty.scan([blankImage()]).merchant == nil)
    }

    @Test func aStraightenedReadingThatAddsUpIsKept() async {
        let recognizer = TwoWayRecognizer(straightened: fixtureLines(), whole: fixtureLines(dropping: "Croissant 1.90", total: "Total 2.50"))
        let receipt = await VisionReceiptScanner(recognizer: recognizer, repairer: nil).scan([blankImage()])
        #expect(receipt.items.count == 2)
        #expect(receipt.total?.minorUnits == 440)
    }

    @Test func theWholePhotoIsReadWhenTheCutOutDoesNotAddUp() async {
        let recognizer = TwoWayRecognizer(straightened: fixtureLines(dropping: "Croissant 1.90"), whole: fixtureLines())
        let receipt = await VisionReceiptScanner(recognizer: recognizer, repairer: nil).scan([blankImage()])
        #expect(receipt.items.count == 2)
        #expect(receipt.isConsistent)
    }

    @Test func theCutOutStaysWhenTheWholePhotoReadsWorse() async {
        let recognizer = TwoWayRecognizer(straightened: fixtureLines(dropping: "Croissant 1.90"), whole: fixtureLines(dropping: "Total 4.40"))
        let receipt = await VisionReceiptScanner(recognizer: recognizer, repairer: nil).scan([blankImage()])
        #expect(receipt.total?.minorUnits == 440)
        #expect(receipt.items.count == 1)
    }

    @Test func aPhotoWithNoReceiptToCutOutIsReadWhole() async {
        let recognizer = TwoWayRecognizer(straightened: nil, whole: fixtureLines())
        #expect(await VisionReceiptScanner(recognizer: recognizer, repairer: nil).scan([blankImage()]).isConsistent)
    }

    /// Text recognition models are not dependable inside the simulator, so this runs on real hardware and the Mac.
    private static let canRunVision: Bool = {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }()

    @Test(.enabled(if: Self.canRunVision))
    func visionReadsARenderedReceipt() async throws {
        let image = renderReceipt(["Coffee Corner", "Latte        4.50", "Muffin       3.25", "Subtotal     7.75", "Tax          0.62", "Total        8.37"])
        let scanner = VisionReceiptScanner(repairer: nil)
        let receipt = await scanner.scan([image])
        #expect(receipt.items.count == 2)
        #expect(receipt.total == Money(minorUnits: 837, currencyCode: "USD"))
        #expect(receipt.isConsistent)
    }
}

@Suite("Receipt name repair")
struct ReceiptNameRepairTests {
    private func receipt() -> ParsedReceipt {
        let usd = { (minor: Int64) in Money(minorUnits: minor, currencyCode: "USD") }
        return ParsedReceipt(
            merchant: "CAFE R0MA",
            currencyCode: "USD",
            items: [
                ReceiptLineItem(name: "CHKN SAL", quantity: 1, unitPrice: nil, total: usd(900)),
                ReceiptLineItem(name: "Espreso", quantity: 1, unitPrice: nil, total: usd(250))
            ],
            total: usd(1150)
        )
    }

    @Test func closeSuggestionsAreApplied() {
        let result = FoundationModelsNameRepairer.apply("Cafe Roma", ["Chicken Salad", "Espresso"], to: receipt())
        #expect(result.merchant == "Cafe Roma")
        #expect(result.items.map(\.name) == ["Chicken Salad", "Espresso"])
        #expect(result.items.map(\.total.minorUnits) == [900, 250])
    }

    @Test func farFetchedSuggestionsAreIgnored() {
        let result = FoundationModelsNameRepairer.apply("Luxury Steakhouse", ["Wagyu Ribeye Tasting Menu", "Espresso"], to: receipt())
        #expect(result.merchant == "CAFE R0MA")
        #expect(result.items.map(\.name) == ["CHKN SAL", "Espresso"])
    }

    @Test func wrongItemCountChangesNothing() {
        let original = receipt()
        #expect(FoundationModelsNameRepairer.apply("Cafe Roma", ["Only one"], to: original) == original)
    }

    @Test func emptyAndOverlongNamesAreRejected() {
        #expect(!ReceiptNameCheck.accepts("", replacing: "Latte"))
        #expect(!ReceiptNameCheck.accepts("1234", replacing: "Latte"))
        #expect(!ReceiptNameCheck.accepts(String(repeating: "a", count: 80), replacing: "aaaa"))
        #expect(ReceiptNameCheck.accepts("Latte", replacing: "LATTE"))
    }
}

@Suite("Receipt bands")
struct ReceiptBandTests {
    @Test func aPageThatIsNotTallIsReadWhole() {
        let bands = ReceiptBand.bands(width: 1000, height: 1000)
        #expect(bands.count == 1)
        #expect(bands[0].rect == CGRect(x: 0, y: 0, width: 1000, height: 1000))
    }

    @Test func bandsCoverATallPageAndOverlap() {
        let bands = ReceiptBand.bands(width: 1000, height: 4300)
        #expect(bands.count > 1)
        #expect(bands.first?.rect.minY == 0)
        #expect(bands.last?.rect.maxY == 4300)
        for (upper, lower) in zip(bands, bands.dropFirst()) {
            #expect(lower.rect.minY < upper.rect.maxY)
            // each line belongs to exactly one band
            #expect(upper.kept.upperBound == lower.kept.lowerBound)
            #expect(upper.kept.upperBound > lower.rect.minY && upper.kept.upperBound < upper.rect.maxY)
        }
        #expect(bands.first?.kept.lowerBound == 0)
        #expect((bands.last?.kept.upperBound ?? 0) > 4300)
    }

    @Test func aLineIsPlacedOnTheWholePage() {
        let band = ReceiptBand(rect: CGRect(x: 0, y: 1000, width: 1000, height: 1000), kept: 1000..<2000)
        // the top half of the band, in Vision's coordinates from the bottom
        let line = ReceiptTextLine(text: "Tea 3.00", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.5))
        let placed = band.place(line, pageHeight: 4000)
        #expect(abs(placed.boundingBox.minY - 0.625) < 0.0001)
        #expect(abs(placed.boundingBox.height - 0.125) < 0.0001)
        #expect(placed.boundingBox.minX == 0.1)
        #expect(band.keeps(placed, pageHeight: 4000))
    }

    @Test func aLineReadTwiceInTheOverlapIsTheSameLine() {
        let one = ReceiptTextLine(text: "8.81", boundingBox: CGRect(x: 0.7, y: 0.40, width: 0.1, height: 0.01))
        let again = ReceiptTextLine(text: "8.8l", boundingBox: CGRect(x: 0.7, y: 0.401, width: 0.1, height: 0.01))
        let next = ReceiptTextLine(text: "5.40", boundingBox: CGRect(x: 0.7, y: 0.385, width: 0.1, height: 0.01))
        #expect(ReceiptBand.isSameLine(one, again))
        #expect(!ReceiptBand.isSameLine(one, next))
        #expect(ReceiptBand.isWhole(ReceiptTextLine(text: "a", boundingBox: CGRect(x: 0, y: 0.5, width: 0.1, height: 0.1))))
        #expect(!ReceiptBand.isWhole(ReceiptTextLine(text: "a", boundingBox: CGRect(x: 0, y: 0.95, width: 0.1, height: 0.05))))
    }

    @Test func theCutOutShareOfThePhoto() {
        let corners = [CGPoint(x: 0.25, y: 0.75), CGPoint(x: 0.75, y: 0.75), CGPoint(x: 0.75, y: 0.25), CGPoint(x: 0.25, y: 0.25)]
        #expect(abs(ReceiptImage.area(of: corners) - 0.25) < 0.0001)
    }
}

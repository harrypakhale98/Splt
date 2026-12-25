import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// Reads the text of one image, line by line, with positions.
protocol ReceiptTextRecognizing: Sendable {
    func recognizeLines(in image: CGImage) async throws -> [ReceiptTextLine]
    /// Reads only the receipt, cut out of the photo and squared up. Nil when no receipt stands out
    /// from its background, or when it already fills the photo.
    func recognizeStraightenedLines(in image: CGImage) async throws -> [ReceiptTextLine]?
}

extension ReceiptTextRecognizing {
    func recognizeStraightenedLines(in image: CGImage) async throws -> [ReceiptTextLine]? { nil }
}

/// Turns photos of a receipt into a `ParsedReceipt`. Never throws: when nothing can be read the
/// result simply has no items, and the caller falls back to manual entry.
protocol ReceiptScanning: Sendable {
    func scan(_ images: [CGImage]) async -> ParsedReceipt
    /// Reads photos given as image data, one after another.
    func scan(pages: [Data]) async -> ParsedReceipt
}

extension ReceiptScanning {
    func scan(pages: [Data]) async -> ParsedReceipt {
        await scan(pages.compactMap { ReceiptImage.readable($0) })
    }
}

/// Recognises text with the Vision document request and falls back to the plain text request.
struct VisionTextRecognizer: ReceiptTextRecognizing {
    @concurrent
    func recognizeLines(in image: CGImage) async throws -> [ReceiptTextLine] {
        try await read(image)
    }

    @concurrent
    func recognizeStraightenedLines(in image: CGImage) async throws -> [ReceiptTextLine]? {
        guard let receipt = await ReceiptImage.straightened(image) else { return nil }
        return try await read(receipt)
    }

    /// Reads a tall page in overlapping bands. Recognition scales the whole page down, and on a long
    /// receipt that leaves the print too small to read.
    private func read(_ image: CGImage) async throws -> [ReceiptTextLine] {
        let bands = ReceiptBand.bands(width: image.width, height: image.height)
        guard bands.count > 1 else { return try await readWhole(image) }
        let pageHeight = CGFloat(image.height)
        var lines: [ReceiptTextLine] = []
        // lines the next band also covers; recognition sometimes drops a line in one band and not the other
        var spare: [ReceiptTextLine] = []
        for band in bands {
            try Task.checkCancellation()
            guard let piece = image.cropping(to: band.rect) else { continue }
            for line in try await readWhole(piece) {
                let placed = band.place(line, pageHeight: pageHeight)
                if band.keeps(placed, pageHeight: pageHeight) {
                    lines.append(placed)
                } else if ReceiptBand.isWhole(line) {
                    spare.append(placed)
                }
            }
        }
        for line in spare where !lines.contains(where: { ReceiptBand.isSameLine($0, line) }) {
            lines.append(line)
        }
        return lines
    }

    private func readWhole(_ image: CGImage) async throws -> [ReceiptTextLine] {
        let handler = ImageRequestHandler(image)
        do {
            let documents = try await handler.perform(RecognizeDocumentsRequest())
            let lines = documents.flatMap { Self.lines(in: $0.document) }
            if !lines.isEmpty { return lines }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // the plain text request below covers documents the structured request cannot read
        }

        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        let observations = try await handler.perform(request)
        return observations.compactMap(Self.line)
    }

    private static func lines(in container: DocumentObservation.Container) -> [ReceiptTextLine] {
        var observations = container.text.lines
        if observations.isEmpty {
            observations = container.paragraphs.flatMap(\.lines)
        }
        return observations.compactMap(line)
    }

    private static func line(from observation: RecognizedTextObservation) -> ReceiptTextLine? {
        let text = observation.transcript.tidied
        guard !text.isEmpty else { return nil }
        return ReceiptTextLine(
            text: text,
            boundingBox: observation.boundingBox.cgRect,
            confidence: observation.confidence
        )
    }
}

/// Scans receipts fully on the device: Vision reads the text, a plain row parser understands it,
/// and the language model optionally tidies names when it is available.
struct VisionReceiptScanner: ReceiptScanning {
    var recognizer: any ReceiptTextRecognizing = VisionTextRecognizer()
    var repairer: (any ReceiptNameRepairing)? = FoundationModelsNameRepairer()
    var defaultCurrencyCode = "USD"
    var locale = Locale.current

    /// One image per page, in reading order. A document camera result gives them in that order.
    /// Off the main actor, since parsing and the image work are heavy.
    ///
    /// A receipt photographed on a table is read cut out and squared up. When that reading does not
    /// add up, the cut may have missed part of the receipt, so the whole photo is read too and the
    /// better of the two is kept.
    @concurrent
    func scan(_ images: [CGImage]) async -> ParsedReceipt {
        await scan(count: images.count) { images[$0] }
    }

    /// Decodes each page only while it is read. A page held at reading size takes about 50 MB, so all the
    /// pages of a long receipt at once could use up the phone's memory.
    @concurrent
    func scan(pages: [Data]) async -> ParsedReceipt {
        await scan(count: pages.count) { index in autoreleasepool { ReceiptImage.readable(pages[index]) } }
    }

    private func scan(count: Int, page: @Sendable (Int) -> CGImage?) async -> ParsedReceipt {
        var pages: [[ReceiptTextLine]] = []
        /// Where each cut out page is in `pages`, and which photo it came from.
        var straightenedPages: [(page: Int, photo: Int)] = []
        var photos = 0
        for index in 0..<count {
            if Task.isCancelled { break }
            guard let image = page(index) else { continue }
            photos += 1
            if let lines = try? await recognizer.recognizeStraightenedLines(in: image), !lines.isEmpty {
                straightenedPages.append((pages.count, index))
                pages.append(lines)
            } else if let lines = try? await recognizer.recognizeLines(in: image), !lines.isEmpty {
                pages.append(lines)
            }
        }
        var parsed = parse(pages)
        if !straightenedPages.isEmpty, !parsed.isConsistent, pages.count == photos, !Task.isCancelled {
            var whole = pages
            for (index, photo) in straightenedPages {
                if Task.isCancelled { break }
                guard let image = page(photo) else { continue }
                if let lines = try? await recognizer.recognizeLines(in: image), !lines.isEmpty {
                    whole[index] = lines
                }
            }
            let other = parse(whole)
            if other.readingQuality > parsed.readingQuality { parsed = other }
        }
        guard let repairer, !parsed.items.isEmpty else { return parsed }
        return await repairer.repairNames(in: parsed)
    }

    private func parse(_ pages: [[ReceiptTextLine]]) -> ParsedReceipt {
        let options = ReceiptParsingOptions(defaultCurrencyCode: defaultCurrencyCode, locale: locale, referenceDate: Date())
        return ReceiptRowParser.parse(pages: pages, options: options)
    }
}

/// A horizontal slice of a tall page, read on its own.
struct ReceiptBand: Equatable {
    /// A page taller than this many times its width is read in bands.
    static let tallestReadWhole = 1.0

    /// In pixels from the top of the page, the way `CGImage.cropping(to:)` takes it.
    var rect: CGRect
    /// The lines this band keeps, by the middle of each line in pixels from the top. Neighbouring
    /// bands overlap so no line is cut in two, and the overlap is split between them so each line is kept once.
    var kept: Range<CGFloat>

    /// Slices a page into square bands, a quarter of each overlapping the next. One band covering the
    /// whole page when it is not tall.
    static func bands(width: Int, height: Int) -> [ReceiptBand] {
        let pageWidth = CGFloat(width), pageHeight = CGFloat(height)
        let whole = [ReceiptBand(rect: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight), kept: 0..<pageHeight + 1)]
        guard pageWidth > 0, pageHeight > pageWidth * tallestReadWhole else { return whole }
        let size = (pageWidth * 1.0).rounded()
        let overlap = (size * 0.25).rounded()
        var tops: [CGFloat] = [0]
        while let last = tops.last, last + size < pageHeight {
            tops.append(min(last + size - overlap, pageHeight - size))
        }
        return tops.indices.map { index in
            let top = tops[index]
            let start = index == 0 ? 0 : (top + tops[index - 1] + size) / 2
            let end = index == tops.count - 1 ? pageHeight + 1 : (tops[index + 1] + top + size) / 2
            return ReceiptBand(rect: CGRect(x: 0, y: top, width: pageWidth, height: size), kept: start..<end)
        }
    }

    /// A line read in this band, placed on the whole page in Vision's normalised coordinates.
    func place(_ line: ReceiptTextLine, pageHeight: CGFloat) -> ReceiptTextLine {
        let box = line.boundingBox
        let topEdge = rect.minY + (1 - box.maxY) * rect.height
        let bottomEdge = rect.minY + (1 - box.minY) * rect.height
        var placed = line
        placed.boundingBox = CGRect(
            x: box.minX, y: 1 - bottomEdge / pageHeight, width: box.width, height: (bottomEdge - topEdge) / pageHeight
        )
        return placed
    }

    /// Whether a line read in a band sits clear of the band's edges, so it was not cut in two.
    static func isWhole(_ line: ReceiptTextLine) -> Bool {
        line.boundingBox.minY > 0.02 && line.boundingBox.maxY < 0.98
    }

    /// Whether two lines placed on the page are the same text read twice, by how much they overlap.
    static func isSameLine(_ lhs: ReceiptTextLine, _ rhs: ReceiptTextLine) -> Bool {
        let shared = lhs.boundingBox.intersection(rhs.boundingBox)
        guard !shared.isNull else { return false }
        let smaller = min(lhs.boundingBox.width * lhs.boundingBox.height, rhs.boundingBox.width * rhs.boundingBox.height)
        return smaller > 0 && shared.width * shared.height >= smaller * 0.3
    }

    /// Whether a line already placed on the page belongs to this band.
    func keeps(_ line: ReceiptTextLine, pageHeight: CGFloat) -> Bool {
        kept.contains((1 - line.midY) * pageHeight)
    }
}

/// Prepares a photo of a receipt for reading.
enum ReceiptImage {
    /// The longest side a page is read at. Small print on a long receipt needs the pixels: the copy
    /// kept with the expense is far smaller, and reading that one misreads prices.
    static let readingPixels = 4_000

    /// The photo upright, no larger than `maximumPixels` on its longest side. Nil when it cannot be decoded.
    static func readable(_ data: Data, maximumPixels: Int = readingPixels) -> CGImage? {
        UprightImage.make(data, maximumPixels: maximumPixels)
    }

    /// A receipt that fills this much of the photo or more is read as it is, like a document camera page.
    static let croppedAlready = 0.85

    private static let context = CIContext()

    /// The receipt cut out of a photo and squared up, so its small print fills the page and its rows run
    /// level. Text recognition scales the photo down, and a receipt in the middle of a table, or a slightly
    /// tilted one, loses most of its lines without this. Nil when no receipt is found or it already fills the photo.
    static func straightened(_ image: CGImage) async -> CGImage? {
        guard let found = try? await ImageRequestHandler(image).perform(DetectDocumentSegmentationRequest()),
              found.confidence >= 0.5 else { return nil }
        let corners = [found.topLeft, found.topRight, found.bottomRight, found.bottomLeft].map { CGPoint(x: $0.x, y: $0.y) }
        guard area(of: corners) < croppedAlready else { return nil }

        let size = CGSize(width: image.width, height: image.height)
        let point = { (corner: CGPoint) in CIVector(x: corner.x * size.width, y: corner.y * size.height) }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(point(corners[0]), forKey: "inputTopLeft")
        filter.setValue(point(corners[1]), forKey: "inputTopRight")
        filter.setValue(point(corners[2]), forKey: "inputBottomRight")
        filter.setValue(point(corners[3]), forKey: "inputBottomLeft")
        guard let output = filter.outputImage, output.extent.width >= 100, output.extent.height >= 100 else { return nil }
        return context.createCGImage(output, from: output.extent)
    }

    /// The area of a four-sided shape in normalised corners, as a share of the photo.
    static func area(of corners: [CGPoint]) -> Double {
        let pairs = zip(corners, corners.dropFirst() + corners.prefix(1))
        return abs(pairs.reduce(0) { $0 + Double($1.0.x * $1.1.y - $1.1.x * $1.0.y) }) / 2
    }
}

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SpltCore

// Scores the app's receipt scanner against receipts whose right answers are known.
// Built from the app's own scanner sources by run.sh, and run on the Mac, which reads text with
// the same Vision engine as the phone. See Tools/ReceiptBench/README.md.

let usage = """
    receipt-bench score <folder> [--before] [--show]
        Scans every receipt in the folder that has an answer file and scores the result.
        --before  reads the photos the way the app did before 2026-12-04 (shrunk to 2,000 pixels)
        --show    prints what was read for each receipt
    receipt-bench read <image>...
        Prints what the scanner reads, to help write an answer file.
    receipt-bench lines <image>
        Prints the raw lines Vision reads, with their positions.
    receipt-bench make <folder> [count] [seed]
        Draws photo-like test receipts with their answer files.
    """

// MARK: - Answers

/// The right answer for one receipt, written by hand from the paper. Amounts are text such as "12.99",
/// so nothing is ever a floating point number.
struct Answer: Decodable {
    struct Item: Decodable {
        var name: String
        /// The line total, as printed. Negative for a discount.
        var amount: String
    }

    /// Image file names in page order. Defaults to the image with the answer file's name.
    var pages: [String]?
    var currency: String
    /// Decides how 03/04/2026 reads. Defaults to en_US.
    var locale: String?
    var merchant: String?
    /// The day of the purchase, as 2026-11-28.
    var date: String?
    var items: [Item]
    var subtotal: String?
    var tax: String?
    var tip: String?
    var total: String
    /// Anything worth knowing when it fails, such as "crumpled" or "two shots".
    var notes: String?
}

struct Sample {
    var name: String
    var answer: Answer
    var pages: [URL]
}

func minor(_ text: String?, _ currency: String) -> Int64? {
    guard let text else { return nil }
    let digits = MinorUnitParser.fractionDigits(for: currency)
    let negative = text.hasPrefix("-")
    guard let value = MinorUnitParser.minorUnits(from: negative ? String(text.dropFirst()) : text, fractionDigits: digits) else {
        fatalError("Unreadable amount \(text)")
    }
    return negative ? -value : value
}

func samples(in folder: URL) throws -> [Sample] {
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    let imageTypes: Set<String> = ["jpg", "jpeg", "png", "heic", "heif"]
    return try files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
        let answer = try JSONDecoder().decode(Answer.self, from: Data(contentsOf: url))
        let name = url.deletingPathExtension().lastPathComponent
        let pages: [URL]
        if let listed = answer.pages {
            pages = listed.map { folder.appending(path: $0) }
        } else {
            pages = files.filter {
                $0.deletingPathExtension().lastPathComponent == name && imageTypes.contains($0.pathExtension.lowercased())
            }
        }
        guard !pages.isEmpty else { fatalError("No image for \(url.lastPathComponent)") }
        return Sample(name: name, answer: answer, pages: pages)
    }
}

// MARK: - Reading

/// The page as the app hands it to the scanner.
func image(at url: URL, before: Bool) throws -> CGImage {
    let data = try Data(contentsOf: url)
    guard before else {
        guard let image = upright(data, maximumPixels: 4_000) else { fatalError("Unreadable image \(url.lastPathComponent)") }
        return image
    }
    // the old path: a 2,000 pixel JPEG at 0.8, as kept with the expense, then read
    guard let small = upright(data, maximumPixels: 2_000) else { fatalError("Unreadable image \(url.lastPathComponent)") }
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(destination)
    let source = CGImageSourceCreateWithData(output, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, nil)!
}

/// The photo upright and no larger than the limit, as the app prepares it. Kept here rather than
/// shared, so the bench also builds against older versions of the scanner.
func upright(_ data: Data, maximumPixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumPixels
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

func scan(_ pages: [CGImage], currency: String, locale: String?) async -> ParsedReceipt {
    let scanner = VisionReceiptScanner(
        repairer: nil, defaultCurrencyCode: currency, locale: Locale(identifier: locale ?? "en_US")
    )
    return await scanner.scan(pages)
}

func describe(_ receipt: ParsedReceipt) -> String {
    let format = { (money: Money?) in money.map { amountText($0.minorUnits, $0.currencyCode) } ?? "-" }
    var lines = [
        "  merchant \(receipt.merchant ?? "-")   date \(receipt.date.map { dayText($0) } ?? "-")   currency \(receipt.currencyCode)"
    ]
    for item in receipt.items {
        let quantity = item.quantity > 1 ? "\(item.quantity) x " : ""
        lines.append("  \(quantity)\(item.name)  \(format(item.total))")
    }
    lines.append("  subtotal \(format(receipt.subtotal))  tax \(format(receipt.tax))  tip \(format(receipt.tip))  other \(format(receipt.otherCharges))  total \(format(receipt.total))")
    lines.append("  adds up: \(receipt.isConsistent ? "yes" : "no \(receipt.issues)")")
    return lines.joined(separator: "\n")
}

func amountText(_ minor: Int64, _ currency: String) -> String {
    let digits = MinorUnitParser.fractionDigits(for: currency)
    guard digits > 0 else { return String(minor) }
    var scale: Int64 = 1
    for _ in 0..<digits { scale *= 10 }
    let sign = minor < 0 ? "-" : ""
    let whole = abs(minor) / scale, fraction = abs(minor) % scale
    return "\(sign)\(whole)." + String(format: "%0\(digits)lld", fraction)
}

func dayText(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
}

// MARK: - Scoring

struct Score {
    var name: String
    var totalRight: Bool
    var itemsRight: Bool
    var expectedItems: Int
    /// Items read with the right amount, matched in order.
    var matchedItems: Int
    /// Items read that are not on the receipt.
    var extraItems: Int
    var namesClose: Int
    var taxRight: Bool
    var tipRight: Bool
    var dateRight: Bool?
    var merchantRight: Bool?
    var currencyRight: Bool
    var saysItAddsUp: Bool
    var notes: [String]

    /// Everything the split needs: every item, the tax, the tip and the total.
    var perfect: Bool { totalRight && itemsRight && taxRight && tipRight && currencyRight }
}

/// Longest common subsequence of item amounts, so one missed line costs one item, not every one after it.
func matchedPairs(_ expected: [Int64], _ read: [Int64]) -> [(Int, Int)] {
    let n = expected.count, m = read.count
    var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
            table[i][j] = expected[i] == read[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
        }
    }
    var pairs: [(Int, Int)] = []
    var i = 0, j = 0
    while i < n, j < m {
        if expected[i] == read[j] {
            pairs.append((i, j)); i += 1; j += 1
        } else if table[i + 1][j] >= table[i][j + 1] {
            i += 1
        } else {
            j += 1
        }
    }
    return pairs
}

func nameIsClose(_ expected: String, _ read: String) -> Bool {
    let a = expected.folded.filter { $0.isLetter || $0.isNumber }
    let b = read.folded.filter { $0.isLetter || $0.isNumber }
    guard !a.isEmpty else { return b.isEmpty }
    return EditDistance.between(a, b) <= max(1, a.count / 5)
}

func score(_ sample: Sample, _ receipt: ParsedReceipt) -> Score {
    let answer = sample.answer
    let currency = answer.currency.uppercased()
    let expectedAmounts = answer.items.map { minor($0.amount, currency)! }
    let readAmounts = receipt.items.map(\.total.minorUnits)
    let pairs = matchedPairs(expectedAmounts, readAmounts)
    let namesClose = pairs.filter { nameIsClose(answer.items[$0.0].name, receipt.items[$0.1].name) }.count

    // the app adds charges printed after the subtotal to the tax, so that is what the split sees
    let readTax = (receipt.tax?.minorUnits ?? 0) + max(receipt.otherCharges?.minorUnits ?? 0, 0)
    let expectedTax = minor(answer.tax, currency) ?? 0
    var notes: [String] = []
    let total = minor(answer.total, currency)
    if receipt.total?.minorUnits != total {
        notes.append("total \(receipt.total.map { amountText($0.minorUnits, currency) } ?? "missing"), not \(answer.total)")
    }
    if pairs.count < expectedAmounts.count {
        let missed = Set(0..<expectedAmounts.count).subtracting(pairs.map(\.0)).sorted()
        notes.append("missed " + missed.map { "\(answer.items[$0].name) \(answer.items[$0].amount)" }.joined(separator: ", "))
    }
    if pairs.count < readAmounts.count {
        let extra = Set(0..<readAmounts.count).subtracting(pairs.map(\.1)).sorted()
        notes.append("extra " + extra.map { "\(receipt.items[$0].name) \(amountText(readAmounts[$0], currency))" }.joined(separator: ", "))
    }
    if readTax != expectedTax { notes.append("tax \(amountText(readTax, currency)), not \(answer.tax ?? "none")") }
    let tipRight = (receipt.tip?.minorUnits ?? 0) == (minor(answer.tip, currency) ?? 0)
    if !tipRight { notes.append("tip \(receipt.tip.map { amountText($0.minorUnits, currency) } ?? "none"), not \(answer.tip ?? "none")") }

    let dateRight = answer.date.map { expected in receipt.date.map { dayText($0) == expected } ?? false }
    if dateRight == false { notes.append("date \(receipt.date.map { dayText($0) } ?? "missing"), not \(answer.date!)") }
    let merchantRight = answer.merchant.map { expected in
        receipt.merchant.map { nameIsClose(expected, $0) || $0.folded.contains(expected.folded) } ?? false
    }
    if merchantRight == false { notes.append("merchant \(receipt.merchant ?? "missing"), not \(answer.merchant!)") }
    if receipt.currencyCode != currency { notes.append("currency \(receipt.currencyCode), not \(currency)") }

    return Score(
        name: sample.name,
        totalRight: receipt.total?.minorUnits == total,
        itemsRight: pairs.count == expectedAmounts.count && readAmounts.count == expectedAmounts.count,
        expectedItems: expectedAmounts.count,
        matchedItems: pairs.count,
        extraItems: readAmounts.count - pairs.count,
        namesClose: namesClose,
        taxRight: readTax == expectedTax,
        tipRight: tipRight,
        dateRight: dateRight,
        merchantRight: merchantRight,
        currencyRight: receipt.currencyCode == currency,
        saysItAddsUp: receipt.isConsistent,
        notes: notes
    )
}

func percent(_ part: Int, _ whole: Int) -> String {
    whole == 0 ? "-" : String(format: "%3.0f%%", Double(part) * 100 / Double(whole))
}

func report(_ scores: [Score]) {
    let count = scores.count
    let items = scores.reduce(0) { $0 + $1.expectedItems }
    let dated = scores.compactMap(\.dateRight), named = scores.compactMap(\.merchantRight)
    let wrongButAddsUp = scores.filter { !$0.perfect && $0.saysItAddsUp }.count
    let rightButWarns = scores.filter { $0.perfect && !$0.saysItAddsUp }.count
    print("""

        \(count) receipts, \(items) items
          Perfect (items, tax, tip, total)  \(percent(scores.filter(\.perfect).count, count))  \(scores.filter(\.perfect).count)/\(count)
          Total right                       \(percent(scores.filter(\.totalRight).count, count))
          Every item right                  \(percent(scores.filter(\.itemsRight).count, count))
          Items found with the right price  \(percent(scores.reduce(0) { $0 + $1.matchedItems }, items))  (\(scores.reduce(0) { $0 + $1.extraItems }) extra lines read as items)
          Item names close to the paper     \(percent(scores.reduce(0) { $0 + $1.namesClose }, scores.reduce(0) { $0 + $1.matchedItems }))
          Tax right                         \(percent(scores.filter(\.taxRight).count, count))
          Tip right                         \(percent(scores.filter(\.tipRight).count, count))
          Date right                        \(percent(dated.filter { $0 }.count, dated.count))
          Merchant right                    \(percent(named.filter { $0 }.count, named.count))
          Wrong, but said it adds up        \(wrongButAddsUp)   (the dangerous kind: no warning shown)
          Right, but warned anyway          \(rightButWarns)
        """)
}

// MARK: - Test receipts

/// A small seeded generator, so the same receipts come out every time.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func makeReceipts(in folder: URL, count: Int, seed: UInt64) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let shops = ["GREEN LEAF MARKET", "CORNER GROCERY", "HARBOR FOODS", "MAPLE & SONS", "SUNRISE DELI", "CITY PANTRY"]
    let products = [
        "ORG BANANAS", "WHL MILK 1GAL", "SOURDOUGH LOAF", "FREE RANGE EGGS", "GREEK YOGURT", "AVOCADO",
        "BABY SPINACH", "CHEDDAR BLOCK", "OLIVE OIL", "PASTA PENNE", "TOMATO SAUCE", "GROUND COFFEE",
        "OAT MILK", "CHKN BREAST", "SALMON FILLET", "RED APPLES", "BLUEBERRIES", "BUTTER UNSLTD",
        "RICE JASMINE", "BLACK BEANS", "TORTILLA CHIPS", "SALSA MILD", "DARK CHOC BAR", "GRANOLA",
        "PEANUT BUTTER", "STRAWBERRY JAM", "LEMONS", "GARLIC", "YELLOW ONION", "SPARKLING WATER",
        "ORANGE JUICE", "PAPER TOWELS", "DISH SOAP", "TOILET PAPER", "CASHEWS", "ALMONDS RAW",
        "HUMMUS", "PITA BREAD", "FETA CHEESE", "CUCUMBER", "BELL PEPPER", "MUSHROOMS",
        "ICE CREAM", "FROZEN PEAS", "BAGELS", "CREAM CHEESE", "HONEY", "MAPLE SYRUP"
    ]
    var random = Seeded(state: seed)

    for index in 1...count {
        // short to very long, since long receipts are where small print suffers
        let itemCount = [6, 12, 20, 30, 45, 60][(index - 1) % 6]
        var items: [(name: String, detail: String?, minor: Int64)] = []
        for _ in 0..<itemCount {
            let name = products.randomElement(using: &random)!
            let unit = Int64.random(in: 79...1899, using: &random)
            if Int.random(in: 0..<6, using: &random) == 0 {
                let quantity = Int.random(in: 2...4, using: &random)
                items.append((name, "\(quantity) @ \(amountText(unit, "USD"))", unit * Int64(quantity)))
            } else {
                items.append((name, nil, unit))
            }
        }
        let subtotal = items.reduce(0) { $0 + $1.minor }
        let tax = (subtotal * 825 + 5_000) / 100_000
        let total = subtotal + tax
        let day = Int.random(in: 1...28, using: &random)
        let date = String(format: "2026-11-%02d", day)
        let shop = shops[index % shops.count]

        var lines: [(text: String, price: String?, size: CGFloat, centered: Bool)] = [
            (shop, nil, 1.5, true),
            ("1200 MARKET ST  SPRINGFIELD", nil, 1, true),
            ("TEL 555-0142", nil, 1, true),
            (String(format: "11/%02d/2026  14:%02d", day, Int.random(in: 0...59, using: &random)), nil, 1, false),
            ("", nil, 1, false)
        ]
        for item in items {
            if let detail = item.detail {
                lines.append((item.name, nil, 1, false))
                lines.append(("  " + detail, amountText(item.minor, "USD"), 1, false))
            } else {
                lines.append((item.name, amountText(item.minor, "USD"), 1, false))
            }
        }
        lines += [
            ("", nil, 1, false),
            ("SUBTOTAL", amountText(subtotal, "USD"), 1, false),
            ("SALES TAX 8.25%", amountText(tax, "USD"), 1, false),
            ("TOTAL", amountText(total, "USD"), 1.2, false),
            ("VISA ************4821", amountText(total, "USD"), 1, false),
            ("", nil, 1, false),
            ("THANK YOU FOR SHOPPING", nil, 1, true)
        ]

        // even numbers are a phone photo of the whole receipt, odd ones a tight document scan
        let isPhoto = index % 2 == 0
        let image = drawReceipt(lines, photo: isPhoto, random: &random)
        let name = String(format: "made-%02d", index)
        try jpeg(image, quality: isPhoto ? 0.85 : 0.9).write(to: folder.appending(path: name + ".jpg"))

        let answer: [String: Any] = [
            "currency": "USD",
            "locale": "en_US",
            "merchant": shop,
            "date": date,
            "items": items.map { ["name": $0.name, "amount": amountText($0.minor, "USD")] },
            "subtotal": amountText(subtotal, "USD"),
            "tax": amountText(tax, "USD"),
            "total": amountText(total, "USD"),
            "notes": "\(itemCount) items, \(isPhoto ? "photo of the whole receipt" : "document scan")"
        ]
        try JSONSerialization.data(withJSONObject: answer, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appending(path: name + ".json"))
    }
}

func drawReceipt(
    _ lines: [(text: String, price: String?, size: CGFloat, centered: Bool)],
    photo: Bool,
    random: inout Seeded
) -> CGImage {
    // a receipt is about 42 characters wide; the scale makes the photo's text as small as a real one's
    let canvas = photo ? CGSize(width: 3024, height: 4032) : CGSize(width: 1240, height: 140 + CGFloat(lines.count) * 46)
    // a photo frames the receipt anywhere from loosely to edge to edge
    let fill = CGFloat.random(in: 0.45...1.0, using: &random)
    let lineHeight: CGFloat = photo
        ? min(fill * canvas.height / CGFloat(lines.count + 2), 0.95 * canvas.width / (0.62 * 0.6 * 42 + 0.62 * 3))
        : 46
    let fontSize = lineHeight * 0.62
    let paperWidth = fontSize * 0.6 * 42 + fontSize * 3
    let paperHeight = lineHeight * CGFloat(lines.count) + lineHeight * 2

    let context = CGContext(
        data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    // a wooden table under the photo, plain white for a scan
    context.setFillColor(photo ? CGColor(red: 0.42, green: 0.33, blue: 0.24, alpha: 1) : CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(origin: .zero, size: canvas))

    context.saveGState()
    context.translateBy(x: canvas.width / 2, y: canvas.height / 2)
    if photo { context.rotate(by: CGFloat.random(in: -0.035...0.035, using: &random)) }
    let origin = CGPoint(x: -paperWidth / 2, y: -paperHeight / 2)
    context.setFillColor(CGColor(gray: photo ? 0.95 : 1, alpha: 1))
    context.fill(CGRect(origin: origin, size: CGSize(width: paperWidth, height: paperHeight)))

    let ink = CGColor(gray: photo ? CGFloat.random(in: 0.18...0.38, using: &random) : 0.1, alpha: 1)
    let left = origin.x + fontSize * 1.5, right = origin.x + paperWidth - fontSize * 1.5
    for (index, line) in lines.enumerated() where !line.text.isEmpty {
        let font = CTFontCreateWithName("Courier" as CFString, fontSize * line.size, nil)
        let baseline = origin.y + paperHeight - lineHeight * CGFloat(index + 1) - lineHeight * 0.4
        func draw(_ text: String, x: CGFloat, alignRight: Bool = false, centered: Bool = false) {
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: ink] as CFDictionary
            let ctLine = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            var position = x
            if alignRight { position = x - width }
            if centered { position = (left + right) / 2 - width / 2 }
            context.textPosition = CGPoint(x: position, y: baseline)
            CTLineDraw(ctLine, context)
        }
        draw(line.text, x: left, centered: line.centered)
        if let price = line.price { draw(price, x: right, alignRight: true) }
    }
    context.restoreGState()

    if photo {
        // uneven light across the photo
        let shade = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            colors: [CGColor(gray: 0, alpha: 0.22), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1]
        )!
        context.drawLinearGradient(shade, start: CGPoint(x: canvas.width, y: 0), end: CGPoint(x: 0, y: canvas.height), options: [])
    }
    return context.makeImage()!
}

func jpeg(_ image: CGImage, quality: Double) -> Data {
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return output as Data
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "score" where arguments.count >= 2:
    let folder = URL(filePath: arguments[1])
    let before = arguments.contains("--before"), show = arguments.contains("--show")
    var scores: [Score] = []
    for sample in try samples(in: folder) {
        let pages = try sample.pages.map { try image(at: $0, before: before) }
        let receipt = await scan(pages, currency: sample.answer.currency.uppercased(), locale: sample.answer.locale)
        let result = score(sample, receipt)
        scores.append(result)
        let mark = result.perfect ? "ok  " : "FAIL"
        print("\(mark) \(sample.name)  items \(result.matchedItems)/\(result.expectedItems)" + (sample.answer.notes.map { "  (\($0))" } ?? ""))
        for note in result.notes { print("       \(note)") }
        if show { print(describe(receipt)) }
    }
    report(scores)
case "read" where arguments.count >= 2:
    for path in arguments.dropFirst() {
        let page = try image(at: URL(filePath: path), before: false)
        print(path)
        print(describe(await scan([page], currency: "USD", locale: nil)))
    }
case "lines" where arguments.count >= 2:
    // the raw lines Vision returns, top of the page first, with where each sits
    let page = try image(at: URL(filePath: arguments[1]), before: false)
    let lines = try await VisionTextRecognizer().recognizeLines(in: page)
    for line in lines.sorted(by: { $0.midY > $1.midY }) {
        let box = line.boundingBox
        print(String(format: "y %.4f  h %.4f  x %.3f-%.3f  ", box.midY, box.height, box.minX, box.maxX) + line.text)
    }
case "make" where arguments.count >= 2:
    let count = arguments.count > 2 ? Int(arguments[2]) ?? 12 : 12
    let seed = arguments.count > 3 ? UInt64(arguments[3]) ?? 1 : 20_261_204
    try makeReceipts(in: URL(filePath: arguments[1]), count: count, seed: seed)
default:
    print(usage)
    exit(1)
}

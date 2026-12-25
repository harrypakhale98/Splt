import Foundation
import SpltCore
import Testing
import UIKit
@testable import Splt

/// Counts scans and reads one item from every receipt.
private actor ScanCounter {
    private(set) var count = 0
    func add() { count += 1 }
}

private struct CountingScanner: ReceiptScanning {
    let counter: ScanCounter

    func scan(_ images: [CGImage]) async -> ParsedReceipt {
        await counter.add()
        var parsed = ParsedReceipt(currencyCode: "USD")
        parsed.items = [ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: Money(minorUnits: 2000, currencyCode: "USD"))]
        parsed.total = Money(minorUnits: 2000, currencyCode: "USD")
        return parsed
    }
}

@Suite("Receipt import")
@MainActor
struct ReceiptImportTests {
    private func page() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300), format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
    }

    private func model(_ harness: ExpenseFormHarness, counter: ScanCounter) -> ExpenseFormModel {
        var dependencies = harness.dependencies
        dependencies.scanner = { _ in CountingScanner(counter: counter) }
        return ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
    }

    @Test func theSpinnerShowsWhileThePhotoLoadsAndASecondPickIsIgnored() async throws {
        let harness = try ExpenseFormHarness()
        let counter = ScanCounter()
        let model = model(harness, counter: counter)
        let photo = page()
        let (gate, open) = AsyncStream<Void>.makeStream()

        let first = Task {
            await model.importReceipt {
                for await _ in gate { break }
                return photo
            }
        }
        while !model.isScanning { await Task.yield() }

        await model.importReceipt(imageData: photo)
        await model.importReceipt(pageImages: [UIImage(data: photo)!])
        #expect(model.isScanning)
        #expect(await counter.count == 0)

        open.yield()
        open.finish()
        await first.value
        #expect(!model.isScanning)
        #expect(await counter.count == 1)
        #expect(model.split.items.map(\.name) == ["Pasta"])
    }

    @Test func aPhotoThatDoesNotLoadSaysSoAndStopsTheSpinner() async throws {
        let harness = try ExpenseFormHarness()
        let counter = ScanCounter()
        let model = model(harness, counter: counter)
        await model.importReceipt { nil }
        #expect(!model.isScanning)
        #expect(model.scanNotice == "That photo couldn't be read. Try another one.")
        #expect(await counter.count == 0)
    }

    @Test func cameraPagesAreScannedAndKept() async throws {
        let harness = try ExpenseFormHarness()
        let counter = ScanCounter()
        let model = model(harness, counter: counter)
        let image = try #require(UIImage(data: page()))
        await model.importReceipt(pageImages: [image, image])
        #expect(await counter.count == 1)
        let kept = try #require(model.receipt.pendingImage.flatMap { UIImage(data: $0)?.cgImage })
        #expect(kept.height == 600)
    }

    @Test func aScanThatMovesTheDateSaysSo() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var parsed = ParsedReceipt(currencyCode: "USD")
        parsed.items = [ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: Money(minorUnits: 2000, currencyCode: "USD"))]
        parsed.total = Money(minorUnits: 2000, currencyCode: "USD")

        parsed.date = model.date
        model.apply(receipt: parsed)
        #expect(model.scanNotice?.contains("The date is now") == false)

        let earlier = try #require(Calendar.current.date(byAdding: .day, value: -3, to: model.date))
        parsed.date = earlier
        model.apply(receipt: parsed)
        #expect(model.date == earlier)
        #expect(model.scanNotice?.hasPrefix("Scanned 1 item.") == true)
        #expect(model.scanNotice?.contains("The date is now") == true)
    }

    private func receipt(_ code: String, _ minor: [Int64]) -> ParsedReceipt {
        var parsed = ParsedReceipt(currencyCode: code)
        parsed.items = minor.enumerated().map { index, units in
            ReceiptLineItem(name: "Item \(index + 1)", quantity: 1, unitPrice: nil, total: Money(minorUnits: units, currencyCode: code))
        }
        parsed.total = Money(minorUnits: minor.reduce(0, +), currencyCode: code)
        return parsed
    }

    @Test func aScanThatReplacesATypedAmountSaysSoAndCanBeUndone() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        model.title = "Dinner"
        model.apply(receipt: receipt("USD", [1800, 900]))

        #expect(model.amountText == "27.00")
        #expect(model.filledNotice == "The amount is now $27.00, from the receipt.")
        #expect(model.showsFillNotice)
        #expect(model.canUndoFill)
        #expect(model.undoesScan)

        // the form goes back to how it was before the scan
        model.undoFill()
        #expect(model.amountText == "40.00")
        #expect(model.currencyCode == "USD")
        #expect(model.title == "Dinner")
        #expect(model.split.items.isEmpty)
        #expect(model.split.method == .equal)
        #expect(model.selectedItemID == nil)
        #expect(model.scanNotice == nil)
        #expect(model.issue == nil)
        #expect(!model.showsFillNotice)
    }

    @Test func undoingAScanInAnotherCurrencyPutsBackTheTypedCurrency() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        model.title = "Dinner"
        model.apply(receipt: receipt("EUR", [2000]))
        #expect(model.currencyCode == "EUR")
        #expect(model.filledNotice == "The amount is now €20.00, from the receipt.")
        #expect(model.scanNotice?.contains("The currency is now EUR") == true)

        model.undoFill()
        #expect(model.total == Money(minorUnits: 4000, currencyCode: "USD"))
        // the euro prices go with the scan, rather than staying to be read as dollars
        #expect(model.split.items.isEmpty)
        #expect(model.split.method == .equal)
        #expect(model.scanNotice == nil)
        #expect(model.issue == nil)
    }

    @Test func undoingAScanKeepsADayChangedSince() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        var parsed = receipt("USD", [2700])
        let receiptDay = try #require(Calendar.current.date(byAdding: .day, value: -2, to: model.date))
        parsed.date = receiptDay
        model.apply(receipt: parsed)
        #expect(model.date == receiptDay)

        let picked = try #require(Calendar.current.date(byAdding: .day, value: -5, to: model.date))
        model.date = picked
        #expect(model.canUndoFill)
        model.undoFill()
        #expect(model.amountText == "40.00")
        #expect(model.date == picked)
    }

    @Test func undoingAScanPutsBackAnUntouchedDay() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let opened = model.date
        model.amountText = "40.00"
        var parsed = receipt("USD", [2700])
        let receiptDay = try #require(Calendar.current.date(byAdding: .day, value: -2, to: opened))
        parsed.date = receiptDay
        model.apply(receipt: parsed)
        #expect(model.date == receiptDay)
        model.undoFill()
        #expect(model.date == opened)
    }

    @Test func undoingAScanKeepsACategoryPickedByHandSince() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        model.apply(receipt: receipt("USD", [2700]))
        model.pickCategory(.gifts)
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.amountText == "40.00")
        #expect(model.category == .gifts)
        #expect(model.categoryPickedByHand)
    }

    @Test func aScanThatSetsTheSameOrAFirstAmountSaysNothingAboutIt() throws {
        let harness = try ExpenseFormHarness()
        let blank = harness.newExpense()
        blank.apply(receipt: receipt("USD", [2700]))
        #expect(blank.amountText == "27.00")
        #expect(blank.filledNotice == nil)
        #expect(!blank.canUndoFill)

        let same = harness.newExpense()
        same.amountText = "27"
        same.apply(receipt: receipt("USD", [2700]))
        #expect(same.filledNotice == nil)
        #expect(!same.canUndoFill)
    }
}

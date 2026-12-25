import Foundation
import SpltCore
import Testing
import UIKit
@testable import Splt

/// Text layout refuses a paragraph of more than 10,240 UTF-16 units, and on iOS 26.0 an Arabic or mixed one that
/// long ended the app. None may reach a field or a line of text.
@MainActor
@Suite("Very long text")
struct LongTextTests {
    nonisolated private static let arabic = String(repeating: "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} ", count: 2_200)
    nonisolated private static let mixed = String(repeating: "12 \u{0645}\u{0631}\u{062D}\u{0628}\u{0627} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} ok ", count: 1_200)

    @Test func aCutNeverSplitsACharacter() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(family.utf16.count == 8)
        #expect((family + family).cut(toUnits: 15) == family)
        #expect((family + family).cut(toUnits: 16) == family + family)
        #expect("abc".cut(toUnits: 0).isEmpty)
        #expect("abc".cut(toUnits: 3) == "abc")
    }

    @Test(arguments: [arabic, mixed, String(repeating: "a", count: 13_000)])
    func whatIsDrawnFitsTheLayout(text: String) {
        #expect(text.utf16.count > 10_240)
        #expect(text.drawable.utf16.count <= RecordLimits.drawn)
        #expect(text.hasPrefix(text.drawable))
        #expect(text.fittedName.count <= RecordLimits.name)
    }

    @Test func shortTextStaysAsItIs() {
        #expect("Dinner \u{1F35D}".drawable == "Dinner \u{1F35D}")
        #expect("Dinner \u{1F35D}".fittedName == "Dinner \u{1F35D}")
    }

    /// Records synced from an older version were never cut.
    @Test func longTitlesAndNamesInRecordsAreCutWhenRead() throws {
        let me = PersonID(), group = GroupID()
        let when = Date(timeIntervalSince1970: 1_750_000_000)
        let items = [SplitItem(name: Self.arabic, amount: usdAmount(3000), assignees: [me])]
        let expense = Expense(
            groupID: group, title: Self.arabic, total: usdAmount(3000), date: when, paidBy: me,
            split: .itemized(ItemizedSplit(items: items))
        )
        let read = try Expense(ExpenseRecord(expense))
        #expect(read.title == String(Self.arabic.prefix(RecordLimits.name)))
        guard case .itemized(let split) = read.split else {
            Issue.record("the split changed its kind")
            return
        }
        #expect(split.items.map(\.name.count) == [RecordLimits.name])
        #expect(split.items.map(\.amount) == [usdAmount(3000)])
        #expect(split.items.map(\.id) == items.map(\.id))

        #expect(Person(PersonRecord(Person(name: Self.arabic, createdAt: when))).name.count == RecordLimits.name)
        let named = SplitGroup(name: Self.mixed, currencyCode: "USD", memberIDs: [me], createdAt: when)
        #expect(SplitGroup(GroupRecord(named)).name.count == RecordLimits.name)
    }

    @Test func theFormCutsATitleAndANoteThatAreTooLong() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: Self.arabic))
        #expect(model.title.count == ExpenseFormModel.longestNote)
        model.title = Self.mixed
        #expect(model.title.count == ExpenseFormModel.longestNote)
        #expect(model.title.utf16.count <= RecordLimits.drawn)
        model.note = Self.mixed
        #expect(model.note.utf16.count <= RecordLimits.drawn)
    }

    @Test func aBankTextPastedIntoTheTitleIsStillRead() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let footer = String(repeating: "Call us if this was not you. ", count: 500)
        model.title = "Card ending 9921 charged $7.25 at CORNERSTORE 22. " + footer
        await model.fillFromTitleIfDescribed()
        #expect(model.total == usdAmount(725))
    }

    // MARK: Pasting

    private func pasted(_ texts: [String], into field: any UITextPasteConfigurationSupporting & UITextInput) throws -> String {
        let caret = try #require(field.textRange(from: field.endOfDocument, to: field.endOfDocument))
        return PasteGuard.shared.textPasteConfigurationSupporting(
            field, combineItemAttributedStrings: texts.map { NSAttributedString(string: $0) }, for: caret
        ).string
    }

    @Test func aPasteIsCutToWhatTheFieldHolds() throws {
        let field = UITextField()
        #expect(try pasted([Self.arabic], into: field).utf16.count <= PasteGuard.oneLine)
        #expect(try pasted(["Dinner ", "60"], into: field) == "Dinner 60")
        // what the field holds already counts too
        field.text = String(repeating: "a", count: PasteGuard.oneLine - 5)
        #expect(try pasted(["1234567890"], into: field) == "12345")

        let page = UITextView()
        #expect(try pasted([Self.mixed], into: page).utf16.count <= RecordLimits.drawn)
        #expect(try pasted(["line\nline"], into: page) == "line\nline")
    }

    @Test func everyFieldIsGuardedOnceItIsEdited() {
        PasteGuard.shared.install()
        let field = UITextField(), page = UITextView()
        NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: field)
        NotificationCenter.default.post(name: UITextView.textDidBeginEditingNotification, object: page)
        #expect(field.pasteDelegate === PasteGuard.shared)
        #expect(page.pasteDelegate === PasteGuard.shared)
    }

    @Test func aLongPasteReachesTheFieldCut() async {
        let page = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        page.pasteDelegate = PasteGuard.shared
        page.paste(itemProviders: [NSItemProvider(object: Self.arabic as NSString)])
        #expect(await eventually(timeout: .seconds(60)) { !page.text.isEmpty })
        #expect(page.text.utf16.count <= RecordLimits.drawn)
    }
}

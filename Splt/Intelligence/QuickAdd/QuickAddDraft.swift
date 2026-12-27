import Foundation
import SpltCore

/// Who paid the bill, as far as the note says.
enum QuickAddPayer: Equatable, Sendable {
    case me
    case person(String)
}

/// A named person with an amount in minor units.
struct QuickAddShare: Equatable, Sendable {
    var name: String
    var amount: Money
}

/// How the note says the cost should be divided.
enum QuickAddSplitHint: Equatable, Sendable {
    /// Everyone pays the same.
    case equal
    /// Split equally, then move these signed amounts (negative means owes less).
    case adjustments([QuickAddShare])
    /// These people owe exactly these amounts.
    case exactAmounts([QuickAddShare])
}

/// Something the note says that the parser saw but could not place. The field it is about is left as it
/// was, and the form says why, so nothing is filled in wrong without a word.
enum QuickAddDoubt: Equatable, Sendable {
    /// "owes" was written, but not who owes whom or how much.
    case debt
    /// A pay word was written, but not beside anyone who could be the payer.
    case payer
    /// "paid back" or "settled up": a payment between people, not a new expense.
    case repayment
    /// A percentage or a price per item that could not be worked out into a total.
    case amount
    /// A price whose currency or decimals can't be told, such as "₿45".
    case unclearAmount

    /// The line the form shows under the title.
    var notice: String {
        switch self {
        case .debt: String(localized: "Check the split. The note says someone owes money, but not clearly who or how much.")
        case .payer: String(localized: "Check who paid. The note says someone paid, but not clearly who.")
        case .repayment: String(localized: "This looks like money paid back. Record it with Settle Up.")
        case .amount: String(localized: "Check the amount. The note gives a price per item or a percentage.")
        case .unclearAmount: String(localized: "Check the amount. The note gives a price, but not clearly how much or in which currency.")
        }
    }
}

/// What a typed or spoken note turned into. Every field is optional because notes are short;
/// the form shows what was understood and the person fixes the rest.
struct QuickAddDraft: Equatable, Sendable {
    enum Source: Sendable {
        case rules
        case model
    }

    var title: String = ""
    /// Minor units in `currencyHint`, or in the default currency when no currency was written.
    var amount: Money?
    /// True when `amount` is a price for each person times the writer and everyone named, the payer too, as in
    /// "20 each, Sam paid". It is only right with exactly those people in. A price times a count of things, as in
    /// "4 tickets 25 each", says nothing about people.
    var amountCountsPeople = false
    /// An ISO code, only when the note mentioned a currency.
    var currencyHint: String?
    /// Other people on the expense, spelled as in the candidate list when they match one.
    var participantNames: [String] = []
    var payer: QuickAddPayer?
    var splitHint: QuickAddSplitHint?
    /// True when the equal split was written as "50/50", which is between two people.
    var splitsInHalf = false
    var category: ExpenseCategoryHint?
    /// The day the note names, such as "yesterday" or "on Dec 3". Never later than the day it was written.
    var date: Date?
    /// What the note says that could not be placed. See `QuickAddDoubt`.
    var doubts: [QuickAddDoubt] = []
    var source: Source = .rules

    var payerName: String? {
        if case .person(let name) = payer { return name }
        return nil
    }

    /// True when the split has amounts of its own, as in "Sam owes 10 less". They are in the note's currency.
    var writesShares: Bool {
        switch splitHint {
        case .adjustments, .exactAmounts: true
        case .equal, nil: false
        }
    }

    /// True when the note gives a price that can't be read for sure, so the amount is blank on purpose.
    var leavesAmountBlank: Bool {
        amount == nil && (doubts.contains(.amount) || doubts.contains(.unclearAmount))
    }

    var isEmpty: Bool {
        title.isEmpty && amount == nil && participantNames.isEmpty && payer == nil && splitHint == nil && doubts.isEmpty
    }
}

/// What the parser knows about the group the expense is being added to.
struct QuickAddContext: Sendable {
    /// Members of the group other than the person typing.
    var candidateNames: [String]
    var defaultCurrencyCode: String
    /// The year the note is written in. A number that could be this year is less likely to be the price.
    var year: Int
    /// How the person writes numbers, so "1 200" is twelve hundred where spaces group thousands.
    var locale: Locale
    /// The moment the note is written, so "yesterday" and "on Dec 3" become a day that has passed.
    var now: Date
    var calendar: Calendar

    init(
        candidateNames: [String] = [], defaultCurrencyCode: String = "USD",
        year: Int? = nil,
        locale: Locale = .current, now: Date = Date(), calendar: Calendar = .current
    ) {
        self.candidateNames = candidateNames
        self.defaultCurrencyCode = defaultCurrencyCode
        self.year = year ?? Calendar(identifier: .gregorian).component(.year, from: now)
        self.locale = locale
        self.now = now
        self.calendar = calendar
    }
}

/// Reads a short note such as "dinner 60 with Sam and Priya, I paid" into a draft.
protocol QuickAddParsing: Sendable {
    func parse(_ text: String, context: QuickAddContext) async -> QuickAddDraft
}

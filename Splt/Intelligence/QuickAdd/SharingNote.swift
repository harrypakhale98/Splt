import Foundation
import SpltCore

extension RuleBasedQuickAddParser {
    /// The rules' reading of a note that says how a cost is shared, or nil when it does not. A note says so when
    /// it names someone in the group as paying or owing ("Lunch $40, Priya paid"), names the writer as the payer
    /// ("I paid", "paid by me"), asks for an even split, or names someone in the group it was shared with
    /// ("Dinner €60 with Sam").
    ///
    /// Bank texts and receipts write "You paid", "Paid $12 at" or "sent to Priya" instead, so a pasted text that
    /// reads as a payment too can go to the reader it was written for. A name can still turn up in a bank's or a
    /// shop's words: "with Apple Pay", "riding with Jane", "Bill paid", a receipt's "Server: Sam" above "Paid
    /// $45.00". So only the writer named as payer counts in a text with such words.
    func sharingReading(_ text: String, context: QuickAddContext) -> QuickAddDraft? {
        let draft = parseNow(text, context: context)
        if Self.writerPaidPattern.isMatch(in: QuickAddText.normalized(text, locale: context.locale)) { return draft }
        guard !Self.readsAsBankWording(text) else { return nil }
        func isMember(_ name: String) -> Bool { Self.isMember(name, context: context) }
        let shares: [QuickAddShare] = switch draft.splitHint {
        case .adjustments(let shares), .exactAmounts(let shares): shares
        case .equal, nil: []
        }
        // the payer the rules read is among the people too
        let namesMember = draft.participantNames.contains(where: isMember) || draft.payerName.map(isMember) == true
            || shares.contains { isMember($0.name) }
        return namesMember || draft.splitHint == .equal ? draft : nil
    }

    private static func isMember(_ name: String, context: QuickAddContext) -> Bool {
        let resolver = NameResolver(candidates: context.candidateNames)
        return resolver.matchingCandidate(for: name) != nil || resolver.fitsSeveral(name)
    }

    /// True for a note in a person's own words, where a price quick add can't read is in doubt. A bank or a shop
    /// writes other numbers beside a price that is sure: "1% cashback", "your balance is $1.204", a card's number.
    /// With such a word, or over several lines, it is a person's when it names who in the group paid.
    func readsAsOwnWords(_ text: String, context: QuickAddContext) -> Bool {
        if Self.toSomeonePattern.isMatch(in: text) { return false }
        func namesPayer(_ line: String) -> Bool {
            parseNow(line, context: context).payerName.map { Self.isMember($0, context: context) } == true
        }
        let hasBankWord = Self.bankWordingPattern.isMatch(in: text)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        if lines.count < 2, namesPayer(text) { return true }
        if text.contains("%"), !Self.addedPercentPattern.isMatch(in: text) { return false }
        guard lines.count < 2 || !hasBankWord else { return false }
        return lines.count < 2 && !hasBankWord || lines.contains { Self.writerPaidPattern.isMatch(in: $0) || namesPayer($0) }
    }

    private static let toSomeonePattern = TextPattern(#"\byour?\b"#)
    /// "with 18%", "+ 10%": added to the price by the person splitting it.
    private static let addedPercentPattern = TextPattern(#"(?:\+|\b(?:with|plus))\s*(?:a\s+)?\d{1,2}(?:[.,]\d+)?\s*%"#)

    /// "I paid", "I covered it", "paid by me", "my treat". Never "Paid $12 at", which is how bank texts begin.
    private static let writerPaidPattern = TextPattern(
        #"\b(?:i|i'll|i’ll)\s+(?:already\s+|both\s+)?(?:paid|covered|treated|got\s+(?:it|this|that|the\s+(?:bill|check|tab))|picked\s+up\s+the\s+(?:bill|check|tab))\b|\bpaid\s+by\s+me\b|\bmy\s+treat\b"#
    )

    /// Words a bank, a card or a shop writes and a person jotting down a shared cost does not.
    private static let bankWordingPattern = TextPattern(
        #"\b(?:cards?|account|acct|a/c|apple\s+(?:pay|cash|card)|google\s+pay|visa|mastercard|amex|upi|transaction|txn|purchase|charged|debited|withdrawn|receipt|subtotal|you\s+made|was\s+used)\b"#
    )

    /// True for a text in a bank's or a shop's words, or one over several lines as receipts and emails are.
    static func readsAsBankWording(_ text: String) -> Bool {
        text.contains(where: \.isNewline) || bankWordingPattern.isMatch(in: text)
    }
}

import Foundation
import SpltCore

/// The quick add entry point. Reads a note with the on-device model when it is available and
/// checks every field in plain code. Anything the model gets wrong or leaves out comes from the
/// rule based parser, so the result is always usable and no error ever reaches the person.
struct SmartQuickAddParser: QuickAddParsing {
    var rules = RuleBasedQuickAddParser()
    var reader: (any QuickAddReader)? = FoundationModelsQuickAddReader()
    var categories: any CategorySuggesting = CategorySuggester()

    func parse(_ text: String, context: QuickAddContext) async -> QuickAddDraft {
        let normalized = QuickAddText.normalized(text, locale: context.locale)
        let (ruleDraft, unlikelyAmounts) = rules.reading(text, context: context)
        var draft = ruleDraft
        // a payment back is not read further: the form points to Settle Up
        guard !normalized.isEmpty, !draft.doubts.contains(.repayment) else { return draft }

        if let reader, reader.isAvailable, normalized.count <= FoundationModelsQuickAddReader.maximumCharacters,
           let reading = try? await reader.read(normalized, context: context) {
            var checked = QuickAddValidator.validate(reading, text: normalized, context: context)
            // The model can only pick a number that is written. An amount the rules worked out, such as
            // a price per person times the people, is not written, so it stays.
            if let amount = draft.amount,
               !QuickAddValidator.writtenAmounts(in: normalized, currencyCode: amount.currencyCode, locale: context.locale)
                   .contains(amount.minorUnits) {
                checked.amount = nil
            }
            // "table 12 dinner 140": a number the rules read as a table, a time or a count is never the price,
            // and an amount the rules left blank on purpose stays blank
            if let amount = checked.amount, unlikelyAmounts.contains(amount.minorUnits)
                || draft.doubts.contains(.amount) || draft.doubts.contains(.unclearAmount) {
                checked.amount = nil
                checked.currencyHint = nil
            }
            // "2025 CAD $45": the model picks the number, and the rules read the currency beside it
            if let amount = draft.amount, let picked = checked.amount, picked.currencyCode != amount.currencyCode,
               picked.decimalValue == amount.decimalValue {
                checked.amount = nil
                checked.currencyHint = nil
                if case .adjustments = checked.splitHint { checked.splitHint = nil }
            }
            if draft.doubts.contains(.debt) { checked.splitHint = nil }
            // with no currency, "Sam pays 20 less" has none either
            if draft.doubts.contains(.unclearAmount), case .adjustments = checked.splitHint { checked.splitHint = nil }
            draft = Self.merge(rules: draft, model: checked)
            if draft.payer != nil { draft.doubts.removeAll { $0 == .payer } }
        }

        if draft.category == nil, !draft.title.isEmpty {
            draft.category = await categories.suggest(title: draft.title, merchant: nil)?.category
        }
        return draft
    }

    /// Takes the amount and title from the checked model reading when it has them, otherwise from the
    /// rules. People from both are kept. The payer and the split stay as the rules read them, and so does
    /// the amount when the rules read an exact split.
    static func merge(rules: QuickAddDraft, model: QuickAddDraft) -> QuickAddDraft {
        var merged = rules
        var usedModel = false

        let rulesSplitIsExact: Bool = { if case .exactAmounts = rules.splitHint { return true } else { return false } }()
        // "I owe Sam 15 for dinner 60": the rules worked out Sam's exact share from their own total,
        // so a different amount would leave a split that no longer adds up
        let keepsRulesAmount = rulesSplitIsExact && rules.amount != nil && model.amount != rules.amount
        if model.amount != nil, !keepsRulesAmount {
            // another amount is not the one the rules worked out from the people
            if model.amount != rules.amount { merged.amountCountsPeople = false }
            merged.amount = model.amount
            merged.currencyHint = model.currencyHint
            usedModel = true
        }
        if !model.title.isEmpty, agreesOnTheDay(model.title, with: rules.title) {
            merged.title = model.title
            usedModel = true
        }
        if !model.participantNames.isEmpty {
            // the model's order comes first, and a short answer never drops the people the rules read
            let listed = Set(model.participantNames.map(\.folded))
            merged.participantNames = model.participantNames + rules.participantNames.filter { !listed.contains($0.folded) }
            usedModel = true
        }
        // The rules read who paid and which way a share moves from fixed phrases, so the model may
        // fill those in but never change them.
        if model.payer != nil, rules.payer == nil || rules.payer == model.payer {
            merged.payer = model.payer
            usedModel = true
        }
        // The split the rules read is never replaced: "split" alone lets the model answer equal, which
        // would drop "Sam owes 40". The model only adds people to adjustments or fills in a missing split.
        if case .adjustments(let read) = rules.splitHint, case .adjustments(let added) = model.splitHint {
            let known = Set(read.map(\.name.folded))
            merged.splitHint = .adjustments(read + added.filter { !known.contains($0.name.folded) })
            usedModel = true
        } else if rules.splitHint == nil, model.splitHint != nil {
            merged.splitHint = model.splitHint
            usedModel = true
        }
        merged.source = usedModel ? .model : .rules
        includeNamedPeople(in: &merged)
        return merged
    }

    /// The rules tell a day from a name, so the model's title may not turn "Today Cafe" into "Cafe", nor bring back a
    /// "today" or a date the rules took out.
    private static func agreesOnTheDay(_ title: String, with rules: String) -> Bool {
        func namesToday(_ text: String) -> Bool { QuickAddText.todayPattern.firstMatch(in: text) != nil }
        return namesToday(title) == namesToday(rules) && (!NumericDates.isWritten(in: title) || NumericDates.isWritten(in: rules))
    }

    /// Anyone named as payer or in a share is also a participant.
    private static func includeNamedPeople(in draft: inout QuickAddDraft) {
        var names: [String] = []
        if let payer = draft.payerName { names.append(payer) }
        switch draft.splitHint {
        case .adjustments(let shares), .exactAmounts(let shares): names += shares.map(\.name)
        case .equal, nil: break
        }
        for name in names where !draft.participantNames.contains(where: { $0.folded == name.folded }) {
            draft.participantNames.append(name)
        }
    }
}

import Foundation
import SpltCore
import SwiftUI

extension ExpenseFormModel {
    // MARK: What the bar shows

    /// The people drawn on the bar: everyone in the split, or for an itemized bill everyone with an item.
    var barPeople: [Person] {
        if split.method == .itemized {
            let withItems = Set(split.items.flatMap(\.assignees))
            return members.filter { withItems.contains($0.id) }
        }
        return participantList
    }

    private var minorUnitsPerUnit: Int64 { Currency.minorUnitScale(for: currencyCode) }

    /// The segment weights as basis points of the whole bar, whatever the method.
    func barFractions() -> [Int64] {
        SplitBarMath.scaled(barProportions(), to: SplitBarMath.basisPoints)
    }

    /// Each person's part in the method's own unit, before any rounding to the bar's scale.
    private func barProportions() -> [Int64] {
        let people = barPeople
        switch split.method {
        case .equal:
            return Array(repeating: 1, count: people.count)
        case .percentage:
            return people.map { AmountInput.basisPoints(split.percent[$0.id, default: ""], locale: locale) ?? 0 }
        case .exact:
            // A refund has negative shares. The bar shows proportions, so it uses their size.
            let allowNegative = total?.isNegative == true
            return people.map {
                abs(AmountInput.money(split.exact[$0.id, default: ""], currencyCode: currencyCode, locale: locale, allowNegative: allowNegative)?.minorUnits ?? 0)
            }
        case .shares:
            return people.map { AmountInput.hundredths(split.weights[$0.id, default: "1"], locale: locale) ?? 0 }
        case .adjustment, .itemized:
            let byPerson = Dictionary(uniqueKeysWithValues: sharePreview.map { ($0.person.id, abs($0.amount.minorUnits)) })
            return people.map { byPerson[$0.id] ?? 0 }
        }
    }

    /// The data for the bar, or nil when nobody is in the split yet.
    var barData: SplitBarData? {
        let people = barPeople
        guard !people.isEmpty else { return nil }
        let total = self.total.flatMap { $0.isZero ? nil : $0 }
        let method = split.method

        var weights: [Int64]
        var scale: Int64
        switch method {
        case .exact, .adjustment:
            if let total, total.minorUnits > 0 {
                scale = total.minorUnits
                // Straight from the amounts: through basis points, a drag would rewrite everyone's cents.
                weights = typedBarWeights(scale: scale)
            } else {
                scale = SplitBarMath.basisPoints
                weights = barFractions()
            }
        case .shares:
            weights = people.map { shareWholeWeight(for: $0.id) }
            scale = weights.reduce(0, +)
        case .percentage:
            scale = SplitBarMath.basisPoints
            weights = typedBarWeights(scale: scale)
        default:
            scale = SplitBarMath.basisPoints
            weights = barFractions()
        }

        var amounts: [Money]?
        if let total {
            // The calculator's shares when the split is complete, so the bar says what will be charged.
            let shares = Dictionary(uniqueKeysWithValues: sharePreview.map { ($0.person.id, $0.amount) })
            let real = people.compactMap { shares[$0.id] }
            if real.count == people.count {
                amounts = real
            } else if scale == total.minorUnits, method == .exact || method == .adjustment {
                amounts = weights.map { Money(minorUnits: $0, currencyCode: total.currencyCode) }
            } else if method == .percentage {
                // what the typed percentages come to, with the part nobody has yet left out
                let open = max(scale - weights.reduce(0, +), 0)
                amounts = Array(SplitBarMath.amounts(for: weights + [open], total: total).prefix(people.count))
            } else {
                amounts = SplitBarMath.amounts(for: method == .shares ? weights : barFractions(), total: total)
            }
        }
        var adjustments: [Money]?
        if method == .adjustment, let total, total.minorUnits > 0, let amounts,
           let equal = calculatorEqualShares(for: people.map(\.id), total: total) {
            adjustments = zip(amounts, equal).map { Money(minorUnits: $0.minorUnits - $1, currencyCode: total.currencyCode) }
        }
        let segments = people.indices.map {
            SplitBarSegment(
                person: people[$0], weight: weights[$0], amount: amounts?[$0], adjustment: adjustments?[$0],
                // the label shows the count as typed, 1.5, not the 150 the bar may draw it as
                shareCount: method == .shares ? shareCount(for: people[$0].id) : nil
            )
        }
        return SplitBarData(
            method: method, segments: segments, scale: scale, total: total,
            canDrag: method != .itemized && people.count > 1 && total != nil
        )
    }

    /// The parts as typed, not stretched to fill the bar, so a split still being typed shows what each
    /// person has and a drag moves only what lies between two people. With nothing typed, the parts are equal.
    private func typedBarWeights(scale: Int64) -> [Int64] {
        let typed = barProportions()
        return typed.contains { $0 > 0 } ? typed : SplitBarMath.scaled(typed, to: scale)
    }

    /// A person's share count as a whole number. Fractions scale every count by 100 first.
    private func shareWholeWeight(for id: PersonID) -> Int64 {
        let all = participantList.map { AmountInput.hundredths(split.weights[$0.id, default: "1"], locale: locale) ?? 0 }
        let scale: Int64 = all.allSatisfy { $0 % 100 == 0 } ? 100 : 1
        return max((AmountInput.hundredths(split.weights[id, default: "1"], locale: locale) ?? 0) / scale, 0)
    }

    // MARK: Dragging

    /// Moves a divider to `fraction` of the bar width (0 to 1). `thresholdBasisPoints` is how close
    /// a divider must be to a detent to snap to it. Returns what happened, for haptics.
    @discardableResult
    func dragDivider(_ divider: Int, toFraction fraction: Double, thresholdBasisPoints: Int64 = 150) -> SplitBarDrag? {
        guard let data = barData, data.canDrag else { return nil }
        // Leaving an equal split turns it into percentages; the switcher slides across rather than jumping.
        if split.method == .equal { Motion.perform(Motion.snappy) { selectMethod(.percentage, fromBar: true) } }
        let fraction = min(max(fraction, 0), 1)

        switch split.method {
        case .shares:
            let result = SplitBarMath.dragShares(
                divider: divider, toFraction: fraction, weights: data.weights, inHundredths: sharesHaveFractions
            )
            if result.didChange { writeShares(result.weights, for: data.segments) }
            return result
        case .percentage:
            let weights = barData?.weights ?? data.weights
            let scale = SplitBarMath.basisPoints
            let result = SplitBarMath.dragDivider(
                divider, toFraction: fraction, weights: weights, scale: scale,
                freeStep: 100, thresholdBasisPoints: thresholdBasisPoints
            )
            if result.didChange { writePercent(result.weights, for: data.segments) }
            return result
        case .exact, .adjustment:
            guard let total = data.total, total.minorUnits > 0 else { return nil }
            let unit = minorUnitsPerUnit
            let freeStep = total.minorUnits >= unit * 20 ? unit : 1
            let result = SplitBarMath.dragDivider(
                divider, toFraction: fraction, weights: data.weights, scale: data.scale,
                totalMinor: total.minorUnits, unitMinor: unit, freeStep: freeStep, thresholdBasisPoints: thresholdBasisPoints
            )
            if result.didChange {
                if split.method == .exact {
                    writeExact(result.weights, for: data.segments)
                } else {
                    writeAdjustments(result.weights, for: data.segments)
                }
            }
            return result
        default:
            return nil
        }
    }

    // MARK: Writing back

    private func writePercent(_ weights: [Int64], for segments: [SplitBarSegment]) {
        for (segment, weight) in moved(weights, for: segments) {
            split.percent[segment.id] = AmountInput.hundredthsText(weight, locale: locale)
        }
    }

    private func writeExact(_ weights: [Int64], for segments: [SplitBarSegment]) {
        for (segment, weight) in moved(weights, for: segments) {
            split.exact[segment.id] = AmountInput.text(for: Money(minorUnits: weight, currencyCode: currencyCode), locale: locale)
        }
    }

    /// The segments whose new weight is not what their field already says, so everyone else stays as typed.
    private func moved(_ weights: [Int64], for segments: [SplitBarSegment]) -> [(SplitBarSegment, Int64)] {
        let typed = barProportions()
        return zip(segments, weights).enumerated()
            .filter { !typed.indices.contains($0.offset) || typed[$0.offset] != $0.element.1 }
            .map(\.element)
    }

    /// What an equal split gives each person, from the calculator itself so spare cents match.
    func calculatorEqualShares(for people: [PersonID], total: Money) -> [Int64]? {
        guard let result = try? SplitCalculator.calculate(.equal(participants: Set(people)), total: total) else { return nil }
        return people.map { result.share(for: $0).minorUnits }
    }

    private func writeAdjustments(_ shares: [Int64], for segments: [SplitBarSegment]) {
        let equal = total.flatMap { calculatorEqualShares(for: segments.map(\.id), total: $0) }
        for (segment, value) in zip(segments, SplitBarMath.adjustments(for: shares, equal: equal)) {
            split.adjustments[segment.id] = value == 0 ? "" : AmountInput.text(for: Money(minorUnits: value, currencyCode: currencyCode), locale: locale)
        }
    }

    /// Writes counts the bar worked out. Counts with a fraction were worked in hundredths, and go back as such.
    private func writeShares(_ weights: [Int64], for segments: [SplitBarSegment]) {
        let inHundredths = sharesHaveFractions
        for (segment, weight) in zip(segments, weights) {
            split.weights[segment.id] = inHundredths ? AmountInput.hundredthsText(weight, locale: locale) : String(weight)
        }
    }

    /// True when a share count such as 1.5 makes the bar work in hundredths of a share.
    private var sharesHaveFractions: Bool {
        participantList.contains { (AmountInput.hundredths(split.weights[$0.id, default: "1"], locale: locale) ?? 0) % 100 != 0 }
    }

    // MARK: Switching the model

    /// Switches the split method and carries the current split over, so the bar keeps its shape.
    /// `fromBar` is for a drag or a step on an equal bar: that moves money anyway, so the switch to percentages
    /// goes ahead without a note even when they can't keep every cent where the equal split put it.
    func selectMethod(_ method: SplitMethod, fromBar: Bool = false) {
        var note: String?
        let previous = split.method
        guard method != previous else { return }
        let fractions = barFractions()
        let people = barPeople
        let converts = previous != .itemized && fractions.count == people.count && !people.isEmpty
        let preview = Dictionary(uniqueKeysWithValues: sharePreview.map { ($0.person.id, $0.amount.minorUnits) })
        let currentShares: [Int64]? = people.allSatisfy({ preview[$0.id] != nil }) ? people.map { preview[$0.id] ?? 0 } : nil

        if converts {
            switch method {
            case .percentage:
                // Percentages go to the hundredth, so amounts often can't be kept to the cent, even an equal
                // split's, such as $100.01 or $300 three ways. Typed amounts stay as they are rather than move.
                // An equal split still switches, since thirds never fit percentages, but says the amounts changed.
                // A drag from an equal bar moves money anyway, so it needs no note.
                if let currentShares, let total,
                   charges(.percentages(basisPoints: Dictionary(uniqueKeysWithValues: zip(people.map(\.id), fractions))), people: people, total: total) != currentShares {
                    if previous != .equal {
                        keepMethod(String(localized: "These amounts don't fit exact percentages, so the split stays as it is."))
                        return
                    }
                    if !fromBar {
                        note = String(localized: "An equal split doesn't fit exact percentages, so the amounts changed by a few cents.")
                    }
                }
                for (person, weight) in zip(people, fractions) {
                    split.percent[person.id] = AmountInput.hundredthsText(weight, locale: locale)
                }
            case .exact:
                if let total, total.minorUnits > 0 {
                    let minors = currentShares ?? SplitBarMath.amounts(for: fractions, total: total).map(\.minorUnits)
                    for (person, units) in zip(people, minors) {
                        split.exact[person.id] = AmountInput.text(for: Money(minorUnits: units, currencyCode: currencyCode), locale: locale)
                    }
                }
            case .adjustment:
                if let total, total.minorUnits > 0 {
                    let minors = currentShares ?? SplitBarMath.amounts(for: fractions, total: total).map(\.minorUnits)
                    let equal = calculatorEqualShares(for: people.map(\.id), total: total)
                    for (person, value) in zip(people, SplitBarMath.adjustments(for: minors, equal: equal)) {
                        split.adjustments[person.id] = value == 0 ? "" : AmountInput.text(for: Money(minorUnits: value, currencyCode: currencyCode), locale: locale)
                    }
                }
            case .shares:
                // The exact ratio when it comes to a few whole shares, such as 3 to 2 for 60 and 40. Someone
                // paying nothing gets no share. A ratio that needs more shares than that would move money, so the
                // split stays as it is; with no amount yet there is nothing to move, and a ratio near it will do.
                let wanted: [Int64]
                if let exact = sharesKeepingAmounts(people: people, currentShares: currentShares) {
                    wanted = exact
                } else if currentShares == nil {
                    let parts = barProportions()
                    let near = SplitBarMath.scaled(fractions, to: Int64(people.count) * 4)
                    let rounded = zip(parts, near).map { part, weight in part == 0 && parts.contains { $0 > 0 } ? 0 : max(weight, 1) }
                    let divisor = rounded.reduce(0) { Self.gcd($0, $1) }
                    wanted = rounded.map { $0 / max(divisor, 1) }
                } else {
                    keepMethod(String(localized: "These amounts don't fit a few whole shares, so the split stays as it is."))
                    return
                }
                for (person, weight) in zip(people, wanted) {
                    split.weights[person.id] = String(weight)
                }
            case .equal, .itemized:
                break
            }
        }
        splitNotice = nil
        split.method = method
        if let note { keepMethod(note) }
    }

    /// The most shares anyone gets when a split switches to shares and keeps its exact ratio.
    private static let mostShares: Int64 = 20

    /// Share counts, at most `mostShares` each, that charge everyone what they pay now. Nil when none do.
    /// Without an amount yet, the counts only have to keep the method's own ratio.
    private func sharesKeepingAmounts(people: [Person], currentShares: [Int64]?) -> [Int64]? {
        // the method's own ratio first, such as 3 to 2 for 60 and 40 percent, then the amounts themselves
        var candidates = [barProportions()]
        if let currentShares { candidates.append(currentShares.map { abs($0) }) }
        for parts in candidates where parts.count == people.count && parts.allSatisfy({ $0 >= 0 }) {
            let common = parts.reduce(0) { Self.gcd($0, $1) }
            guard common > 0 else { continue }
            let reduced = parts.map { $0 / common }
            guard reduced.allSatisfy({ $0 <= Self.mostShares }) else { continue }
            guard let currentShares, let total else { return reduced }
            let weights = Dictionary(uniqueKeysWithValues: zip(people.map(\.id), reduced))
            if charges(.shares(weights: weights), people: people, total: total) == currentShares { return reduced }
        }
        return nil
    }

    /// What `definition` charges each of `people`, in order, or nil when it does not work out.
    private func charges(_ definition: SplitDefinition, people: [Person], total: Money) -> [Int64]? {
        guard let result = try? SplitCalculator.calculate(definition, total: total) else { return nil }
        return people.map { result.share(for: $0.id).minorUnits }
    }

    /// Leaves the method as it is and says why, until the split or the amount changes.
    private func keepMethod(_ reason: String) {
        splitNotice = MethodNotice(text: reason, split: split, amountText: amountText, participants: participants)
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var (x, y) = (abs(a), abs(b))
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }

    // MARK: Fine tuning and VoiceOver

    /// One step for the stepper and for VoiceOver: 1 percent, 1 share, or one currency unit.
    @discardableResult
    func adjustShare(of person: PersonID, increase: Bool) -> Bool {
        guard let data = barData, let index = data.segments.firstIndex(where: { $0.id == person }),
              data.segments.count > 1 else { return false }
        // Leaving an equal split turns it into percentages; the switcher slides across rather than jumping.
        if split.method == .equal { Motion.perform(Motion.snappy) { selectMethod(.percentage, fromBar: true) } }
        guard let current = barData else { return false }
        let sign: Int64 = increase ? 1 : -1

        switch split.method {
        case .shares:
            var weights = current.weights
            let one: Int64 = sharesHaveFractions ? 100 : 1
            weights[index] = max(weights[index] + sign * one, one)
            guard weights != current.weights else { return false }
            writeShares(weights, for: current.segments)
            return true
        case .percentage:
            let weights = SplitBarMath.nudge(
                index: index, by: sign * 100, weights: current.weights,
                minimum: SplitBarMath.minimumSegment(count: current.segments.count, scale: SplitBarMath.basisPoints)
            )
            guard weights != current.weights else { return false }
            writePercent(weights, for: current.segments)
            return true
        case .exact, .adjustment:
            guard let total = current.total, total.minorUnits > 0 else { return false }
            let unit = minorUnitsPerUnit
            let step = total.minorUnits >= unit * 20 ? unit : 1
            let weights = SplitBarMath.nudge(
                index: index, by: sign * step, weights: current.weights,
                minimum: SplitBarMath.minimumSegment(count: current.segments.count, scale: current.scale)
            )
            guard weights != current.weights else { return false }
            if split.method == .exact { writeExact(weights, for: current.segments) } else { writeAdjustments(weights, for: current.segments) }
            return true
        default:
            return false
        }
    }

    /// What one VoiceOver step changes, spoken in the hint.
    var barStepDescription: String {
        switch split.method {
        case .shares: String(localized: "One share")
        case .percentage, .equal: String(localized: "One percent")
        case .exact, .adjustment: String(localized: "One \(currencyCode) unit")
        case .itemized: ""
        }
    }
}

/// Why a switch of split method was turned down, with the split as it stood, so the line goes once the split changes.
struct MethodNotice: Equatable {
    var text: String
    var split: SplitEditorState
    var amountText: String
    var participants: Set<PersonID>
}

extension ExpenseFormModel {
    /// Why the split kept its method, while the split and the amount are as they were.
    var methodNotice: String? {
        guard let splitNotice, splitNotice.split == split, splitNotice.amountText == amountText,
              splitNotice.participants == participants else { return nil }
        return splitNotice.text
    }
}

import Foundation
import ImageIO
import SpltCore
import SwiftUI
import UIKit

extension ExpenseFormModel {
    // MARK: Describe it

    static let longestNote = 1_000

    /// Reads the "Describe it" note and fills the form. The model is optional: the rules parser
    /// always answers, so this works without the on-device language model. `keepingAmount` leaves an
    /// amount already typed on the number pad as it is. With `onlyIfTitleIs`, the result is dropped when
    /// the title changed while the note was being read, so a slow read never overwrites newer typing. An amount
    /// typed while it was being read stays too, and so does a currency picked at any time.
    ///
    /// `paid` is what the payment reader found in the same text. When the note gives the same number, the
    /// payment reader's currency stands: it reads "$" and "Rs" against the group's own currency.
    func fillFromNote(keepingAmount: Bool = false, onlyIfTitleIs expected: String? = nil, paid: Money? = nil) async {
        let text = String(describeText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longestNote))
        guard !text.isEmpty else { return }
        beginReading()
        defer { endReading() }
        let others = members.filter { $0.id != me?.id }.map(\.name)
        let context = QuickAddContext(candidateNames: others, defaultCurrencyCode: currencyCode, locale: locale)
        let startedAmount = amountText
        var draft = await dependencies.parser.parse(text, context: context)
        guard !Task.isCancelled else { return }
        if let expected, title.trimmingCharacters(in: .whitespacesAndNewlines) != expected { return }
        if let paid, let read = draft.amount, Self.sameNumber(read, paid) {
            draft.amount = paid
            draft.currencyHint = paid.currencyCode
        }
        var keptCurrency: String?
        if isChosen(.currency), let written = draft.currencyHint, written != currencyCode {
            // 60 euros are not 60 pounds, and "Sam owes €10 less" is not £10 less
            keptCurrency = Self.keptCurrency(over: written, leavesOutAmount: draft.amount != nil || draft.writesShares)
            draft.amount = nil
            draft.currencyHint = nil
            draft.amountCountsPeople = false
            if draft.writesShares {
                draft.splitHint = nil
                draft.doubts.append(.debt)
            }
        } else if isChosen(.currency), let bare = draft.amount, bare.currencyCode != currencyCode {
            // a bare number is in the currency picked while the note was being read
            draft.amount = AmountInput.money(AmountInput.text(for: bare, locale: locale), currencyCode: currencyCode, locale: locale)
        }
        let typedSince = amountText != startedAmount && !AmountInput.isBlank(amountText)
        if keepingAmount || typedSince {
            draft.amount = nil
            draft.currencyHint = nil
            draft.amountCountsPeople = false
        }
        // the form fills in with the motion its Undo puts it back with
        Motion.perform(Motion.snappy) { apply(quickAdd: draft, keptCurrency: keptCurrency) }
    }

    /// Says that a note or a pasted text is in another currency than the one the person chose, which stays.
    private static func keptCurrency(over written: String, leavesOutAmount: Bool) -> String {
        leavesOutAmount
            ? String(localized: "The amount is in \(written), so it wasn't filled in. The currency you chose was kept.")
            : String(localized: "The note is in \(written), but the currency you chose was kept.")
    }

    /// Fills the form from pasted text. A bank text or receipt gives the shop, the amount and the day; anything
    /// else is read like a typed description, and so is a payment that says who shares it or not clearly how much.
    func fill(fromPasted text: String, onlyIfTitleIs expected: String? = nil) async {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longestNote))
        let payment = PaymentTextParser.parse(trimmed, localCurrency: currencyCode, now: dependencies.now())
        if let payment, !isDescription(trimmed, paid: payment) {
            let before = FillState(self)
            // a payment typed into the title is the person's own description, not pasted text
            let typed = expected != nil
            var fillsNothing = false
            Motion.perform(Motion.snappy) {
                beginFill()
                defer { endFill() }
                let written = payment.amount.currencyCode
                let keepsCurrency = isChosen(.currency) && written != currencyCode
                apply(ExpenseDraft(title: payment.merchant ?? "", total: keepsCurrency ? nil : payment.amount))
                // the day the text gives, unless the person picked one already
                var filled: [String] = []
                let day = applyNoteDay(
                    payment.date?.date, hasTime: payment.date?.hasTime == true, filled: &filled, from: typed ? .note : .pastedText
                )
                let source = typed
                    ? String(localized: "Filled in from your description.")
                    : String(localized: "Filled in from the pasted text.")
                let kept = keepsCurrency ? Self.keptCurrency(over: written, leavesOutAmount: true) : nil
                fillsNothing = keepsCurrency && payment.merchant == nil && day == nil
                filledNotice = [fillsNothing ? nil : source, day, kept].compactMap { $0 }.joined(separator: " ")
                unmatchedNames = []
                ambiguousNames = []
            }
            finishFill(before: fillsNothing ? nil : before)
            return
        }
        describeText = trimmed
        await fillFromNote(onlyIfTitleIs: expected, paid: payment?.amount)
    }

    /// "Lunch $40, Priya paid" reads as a payment too, but it says who shares the cost, so it is a description.
    /// In a person's own words the description wins when it finds an amount, even one it works out, as "$20 each"
    /// does. Beside a bank's words, only when both readers find the same number, so a receipt keeps its total.
    ///
    /// "Sam paid 2 x Rs 500" is one too: the description leaves the amount blank because it can't tell the total, and
    /// the payment reader would fill in 500. A bank text's other numbers are no such doubt.
    private func isDescription(_ text: String, paid payment: ParsedPaymentText) -> Bool {
        let others = members.filter { $0.id != me?.id }.map(\.name)
        let context = QuickAddContext(candidateNames: others, defaultCurrencyCode: currencyCode, locale: locale, now: dependencies.now())
        let rules = RuleBasedQuickAddParser()
        let note = rules.sharingReading(text, context: context)
        if (note ?? rules.parseNow(text, context: context)).leavesAmountBlank {
            if note != nil, !text.contains(where: \.isNewline) { return true }
            return rules.readsAsOwnWords(text, context: context)
        }
        guard let note else { return false }
        guard RuleBasedQuickAddParser.readsAsBankWording(text) else { return note.amount != nil }
        return note.amount.map { Self.sameNumber($0, payment.amount) } == true
    }

    /// True when two readings of a text give the same number. Only the number counts, since the two readers can
    /// take "$" or "Rs" for different currencies, and those currencies must have the same number of decimals.
    private static func sameNumber(_ one: Money, _ other: Money) -> Bool {
        one.minorUnits == other.minorUnits
            && Currency.minorUnitExponent(for: one.currencyCode) == Currency.minorUnitExponent(for: other.currencyCode)
    }

    private func beginReading() {
        readers += 1
        isReading = true
    }

    private func endReading() {
        readers = max(readers - 1, 0)
        isReading = readers > 0
    }

    // MARK: The title as "Describe it"

    /// Words that say a title is describing the split, such as "with" in "Lunch 48 with Maya".
    private static let splitWords: Set<String> = ["with", "paid", "owes", "owe", "split"]

    /// Starts filling the form from the title when it reads like a description, and hands back the fill
    /// so Save can wait for it. Each text fills once: leaving the field again with the same title hands
    /// back the fill already made, or nothing.
    @discardableResult
    func describeFromTitle() -> Task<Void, Never>? {
        guard case .add = mode else { return nil }
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == lastDescribedTitle { return titleFillTask }
        titleFillTask?.cancel()
        titleFillTask = nil
        guard titleReadsAsDescription(text) else { return nil }
        lastDescribedTitle = text
        let task = Task { await fillFromTitle(text) }
        titleFillTask = task
        return task
    }

    /// The person is back in the title: a fill still reading would land on what they type next, so it stops,
    /// and leaving the field later reads the title afresh.
    func cancelTitleFill() {
        guard let task = titleFillTask else { return }
        task.cancel()
        titleFillTask = nil
        lastDescribedTitle = nil
    }

    /// Fills from the title now, for tests and for the fill `describeFromTitle()` starts.
    func fillFromTitleIfDescribed() async {
        await describeFromTitle()?.value
    }

    private func fillFromTitle(_ text: String) async {
        if total == nil {
            await fill(fromPasted: text, onlyIfTitleIs: text)
        } else {
            describeText = text
            await fillFromNote(keepingAmount: true, onlyIfTitleIs: text)
        }
        // the title the fill left counts as read too, so leaving the field again never fills a second time
        if !Task.isCancelled { lastDescribedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// True for a title that describes the split rather than naming it: someone in the group beside a word
    /// such as "with" or "paid" ("Cake with Sam"), or, before an amount is typed, a number with a currency or
    /// such a word ("Taxi €30", "Dinner 60 with Bob"). "7-Eleven", "2 coffees", "Uber to Terminal 2" and
    /// "Sam's birthday" stay titles.
    func titleReadsAsDescription(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let words = Set(text.foldedWords)
        let hasSplitWord = !words.isDisjoint(with: Self.splitWords)
        let namesSomeone = members.contains { person in
            guard person.id != me?.id, let first = person.name.foldedWords.first else { return false }
            return words.contains(first)
        }
        if hasSplitWord, namesSomeone { return true }
        guard total == nil, text.contains(where: \.isNumber) else { return false }
        return hasSplitWord || Self.mentionsCurrency(text, words: words)
    }

    private static let currencyCodes = Set(Locale.commonISOCurrencyCodes.map { $0.lowercased() })

    private static func mentionsCurrency(_ text: String, words: Set<String>) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol } || !words.isDisjoint(with: currencyCodes)
    }

    /// `keptCurrency` says that the note is in another currency than the one the person chose. See `fillFromNote`.
    func apply(quickAdd draft: QuickAddDraft, keptCurrency: String? = nil) {
        guard !draft.isEmpty || keptCurrency != nil else {
            filledNotice = String(localized: "Nothing to fill in. Try adding an amount and what it was for.")
            unmatchedNames = []
            ambiguousNames = []
            finishFill(before: nil)
            return
        }
        let before = FillState(self)
        beginFill()
        defer { endFill() }
        var filled: [String] = []
        if let amount = draft.amount {
            currencyCode = amount.currencyCode
            // a new amount is a purchase again, even on a form that started as a refund
            setAmount(amount)
            filled.append(String(localized: "amount"))
        } else if let hint = draft.currencyHint {
            currencyCode = hint
        }
        if !draft.title.isEmpty {
            title = draft.title
            filled.append(String(localized: "title"))
        }
        if let found = rememberedCategory(for: draft.title) ?? draft.category.map({ ExpenseCategory($0) }) {
            // read from the whole note, which says more than the title alone, so the title is not read again
            suggestedCategory = found
            categoryTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            categoryTask?.cancel()
            // a category the person chose stays, and the found one is only offered
            if mayAutoSetCategory {
                category = found
                autoCategory = found
                filled.append(String(localized: "category"))
            }
        }

        // Who paid is one field, and who is in with how it splits is another. Each stays as the person set it; a
        // fill only sets what the form chose.
        let keepsPeople = autoPeople != PeopleChoice(self)
        let resolver = NameResolver(candidates: members.map(\.name))
        func member(_ name: String) -> Person? {
            resolver.matchingCandidate(for: name).flatMap { match in members.first { $0.name == match } }
        }
        var unmatched: [String] = []
        var named: [Person] = []
        for name in draft.participantNames {
            if let person = member(name) { named.append(person) } else { unmatched.append(name) }
        }
        let describesPeople = !named.isEmpty || draft.splitHint != nil
        let notePayer: PersonID? = switch draft.payer {
        case .me: me?.id
        case .person(let name): member(name)?.id
        case nil: nil
        }
        // The payer the person picked stays. When the note names the same one, nothing in it was overruled.
        let agreesOnPayer = !payer.isMultiple && notePayer != nil && payer.single == notePayer
        let overrulesPayer = payerPickedByHand && draft.payer != nil && !agreesOnPayer
        // A note lists its own payer among its people. When that payer was overruled, a note that names nobody else
        // says nothing about who is in, so that stays too. It does say it when it writes a share for someone, when
        // its amount was worked out from its people, or when it splits 50/50, which is only right between two.
        let countsItsPeople = draft.writesShares || draft.amountCountsPeople || draft.splitsInHalf
        let namesOnlyItsPayer = notePayer != nil && unmatched.isEmpty && named.allSatisfy { $0.id == notePayer }
        let saysWhoIsIn = !named.isEmpty && !(overrulesPayer && namesOnlyItsPayer && !countsItsPeople)
        if !keepsPeople, saysWhoIsIn {
            participants = Set(named.map(\.id) + [me?.id].compactMap { $0 })
            filled.append(String(localized: "people"))
        }
        if !overrulesPayer {
            applyPayer(draft.payer, joinsSplit: !keepsPeople, member: member, unmatched: &unmatched, filled: &filled)
        }
        if !keepsPeople {
            applySplitHint(draft.splitHint, member: member, unmatched: &unmatched, filled: &filled)
            autoPeople = PeopleChoice(self)
        }

        func fitsSeveral(_ name: String) -> Bool {
            members.filter { $0.name.foldedWords.first == name.foldedWords.first }.count > 1
        }
        unmatchedNames = unmatched.filter { !fitsSeveral($0) }
        ambiguousNames = unmatched.filter(fitsSeveral)
        // one short line under the title, with Undo beside it; the form itself shows what changed
        if keepsPeople, describesPeople {
            filledNotice = filled.isEmpty
                ? String(localized: "Kept the people you chose.")
                : String(localized: "Filled in. Kept the people you chose.")
        } else if overrulesPayer {
            filledNotice = filled.isEmpty
                ? String(localized: "Kept the payer you chose.")
                : String(localized: "Filled in. Kept the payer you chose.")
        } else {
            filledNotice = filled.isEmpty ? nil : String(localized: "Filled in from your description.")
        }
        // the day the note names, and what it says that could not be placed, each said in the notice
        let notes = [keptCurrency, applyNoteDay(draft.date, filled: &filled)].compactMap { $0 }
            + draft.doubts.filter { ($0 != .amount && $0 != .unclearAmount) || total == nil }.map(\.notice)
        if !notes.isEmpty { filledNotice = ([filledNotice].compactMap { $0 } + notes).joined(separator: " ") }
        finishFill(before: filled.isEmpty ? nil : before)
    }

    /// Notes what a fill did: the form just before it and as it left it, for Undo, and the parts its notice
    /// describes, so the notice goes away once the person changes any of them. Nil `before` offers no Undo.
    private func finishFill(before: FillState?, isScan: Bool = false) {
        fillUndo = before.map { FillUndo(before: $0, after: FillState(self), isScan: isScan) }
        if before != nil { fillCount += 1 }
        fillMark = FillMark(self)
    }

    /// True while the form is as the last fill left it. The notice, its Undo and any names it could not
    /// place show only then: after the next edit they would describe a form that has moved on.
    var showsFillNotice: Bool {
        (filledNotice != nil || !unmatchedNames.isEmpty || !ambiguousNames.isEmpty) && fillMark == FillMark(self)
    }

    var canUndoFill: Bool { showsFillNotice && fillUndo != nil }

    /// True when Undo would take back a receipt scan rather than a description or a pasted text.
    var undoesScan: Bool { fillUndo?.isScan == true }

    /// Puts back what the last fill changed, the typed title included, and leaves what the person changed since.
    /// That title then counts as read, so leaving the field does not fill it again.
    func undoFill() {
        guard let undo = fillUndo else { return }
        titleFillTask?.cancel()
        titleFillTask = nil
        // a category still being found for the filled title would land on the title put back
        categoryTask?.cancel()
        undo.restore(into: self)
        lastDescribedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        fillUndo = nil
        fillMark = nil
        filledNotice = nil
        unmatchedNames = []
        ambiguousNames = []
    }

    /// Sets who paid, or leaves the payer when the person already picked the same one. `joinsSplit` puts them in
    /// the split too; when the person chose who is in, a payer who isn't has paid without sharing.
    private func applyPayer(
        _ payerHint: QuickAddPayer?, joinsSplit: Bool, member: (String) -> Person?, unmatched: inout [String], filled: inout [String]
    ) {
        func setPayer(_ id: PersonID?) {
            guard !payerPickedByHand else { return }
            payer = PayerState()
            payer.single = id
        }
        switch payerHint {
        case .me:
            setPayer(me?.id)
            filled.append(String(localized: "payer"))
        case .person(let name):
            if let person = member(name) {
                setPayer(person.id)
                if joinsSplit { participants.insert(person.id) }
                filled.append(String(localized: "payer"))
            } else if !unmatched.contains(name) {
                unmatched.append(name)
            }
        case nil:
            break
        }
    }

    private func applySplitHint(
        _ hint: QuickAddSplitHint?, member: (String) -> Person?, unmatched: inout [String], filled: inout [String]
    ) {
        switch hint {
        case .equal:
            split.method = .equal
            filled.append(String(localized: "split"))
        case .adjustments(let shares):
            var applied = false
            for share in shares {
                guard let person = member(share.name) else {
                    if !unmatched.contains(share.name) { unmatched.append(share.name) }
                    continue
                }
                participants.insert(person.id)
                split.adjustments[person.id] = AmountInput.text(for: share.amount, locale: locale)
                applied = true
            }
            if applied {
                split.method = .adjustment
                filled.append(String(localized: "split"))
            }
        case .exactAmounts(let shares):
            applyExact(shares, member: member, unmatched: &unmatched, filled: &filled)
        case nil:
            break
        }
    }

    /// The named people owe what the note says; everyone else in the split shares the rest equally.
    private func applyExact(
        _ shares: [QuickAddShare], member: (String) -> Person?, unmatched: inout [String], filled: inout [String]
    ) {
        var fixed: [PersonID: Money] = [:]
        for share in shares {
            if let person = member(share.name) {
                fixed[person.id] = share.amount
                participants.insert(person.id)
            } else if !unmatched.contains(share.name) {
                unmatched.append(share.name)
            }
        }
        guard !fixed.isEmpty else { return }
        split.method = .exact
        for (person, amount) in fixed { split.exact[person] = AmountInput.text(for: amount, locale: locale) }
        let others = participants.subtracting(fixed.keys)
        if let total, !others.isEmpty {
            let left = total.minorUnits - fixed.values.reduce(0) { $0 + $1.minorUnits }
            if let parts = try? LargestRemainderAllocator.allocate(
                total: max(left, 0), weights: Dictionary(uniqueKeysWithValues: others.map { ($0, Int64(1)) })
            ) {
                for (person, units) in parts {
                    split.exact[person] = AmountInput.text(for: Money(minorUnits: units, currencyCode: total.currencyCode), locale: locale)
                }
            }
        }
        filled.append(String(localized: "split"))
    }

    // MARK: Dictation

    /// Dictation begins. A title already typed stays, and the words heard go after it. Words an earlier dictation
    /// left, or a title the last fill wrote, make way for the new ones.
    func beginDictation() {
        if let dictatedTitle, title == dictatedTitle { return }
        let filled = fillUndo.map { $0.before.title != $0.after.title && $0.after.title == title } ?? false
        titleBeforeDictation = filled ? "" : title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts everything heard so far in the title.
    func hear(_ words: String) {
        title = [titleBeforeDictation, words].filter { !$0.isEmpty }.joined(separator: " ")
        dictatedTitle = title
    }

    // MARK: Category detection

    /// Works out the category a moment after the title stops changing and sets it, unless the person
    /// picked one themselves or the expense already had one. Then it is only offered.
    func titleDidChange() {
        detectCategory()
    }

    /// The suggestion to offer beside the title: one that was found but not applied.
    var offeredCategory: ExpenseCategory? {
        suggestedCategory == category ? nil : suggestedCategory
    }

    /// True when the detector may change the category: nobody chose it, and it is still the
    /// default or the one the detector set.
    var mayAutoSetCategory: Bool {
        !categoryPickedByHand && (category == .general || category == autoCategory)
    }

    /// `quietly` is for a title the form was opened with, so the found category does not count as an edit.
    func detectCategory(quietly: Bool = false, delay: Duration = .milliseconds(450)) {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != categoryTitle else { return }
        categoryTask?.cancel()
        let remembered = rememberedCategory(for: text)
        guard text.count >= 3 || remembered != nil else {
            categoryTitle = nil
            apply(detectedCategory: nil)
            return
        }
        let suggester = dependencies.categories
        categoryTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            var found = remembered
            if found == nil { found = await suggester.suggest(title: text, merchant: nil).map { ExpenseCategory($0.category) } }
            guard !Task.isCancelled, let self else { return }
            self.categoryTitle = text
            if quietly {
                self.changeQuietly { self.apply(detectedCategory: found) }
            } else {
                self.apply(detectedCategory: found)
            }
        }
    }

    /// The category you chose in To Split last time for the shop with this name, as To Split fills it in. General is no
    /// finding: an expense nobody gave a category has it too.
    private func rememberedCategory(for title: String) -> ExpenseCategory? {
        dependencies.rememberedCategory(title).flatMap { $0 == .general ? nil : $0 }
    }

    /// Sets the found category when allowed. When nothing is found, a category the detector set
    /// for an earlier title goes back to the default, so a stale guess never stays.
    func apply(detectedCategory found: ExpenseCategory?) {
        suggestedCategory = found
        guard mayAutoSetCategory else { return }
        if let found {
            category = found
            autoCategory = found
        } else if autoCategory != nil {
            category = .general
            autoCategory = nil
        }
    }

    /// The person chose a category: it stays whatever the title says.
    func pickCategory(_ picked: ExpenseCategory) {
        category = picked
        categoryPickedByHand = true
        autoCategory = nil
    }

    func acceptSuggestedCategory() {
        guard let suggestedCategory else { return }
        pickCategory(suggestedCategory)
    }

    // MARK: Receipts

    /// Scans a photo from the library or the camera and fills the itemized editor. The spinner shows
    /// while the photo is still loading, and a second pick during a scan is ignored.
    func importReceipt(loading load: @escaping @Sendable () async -> Data?) async {
        await scan { model in
            let data = await load()
            guard !Task.isCancelled else { return }
            guard let data else {
                model.scanNotice = String(localized: "That photo couldn't be read. Try another one.")
                return
            }
            await model.read(pages: [data], unreadable: String(localized: "That photo couldn't be read. Try another one."))
        }
    }

    /// Scans a photo given as image data.
    func importReceipt(imageData: Data) async {
        await scan { await $0.read(pages: [imageData], unreadable: String(localized: "That photo couldn't be read. Try another one.")) }
    }

    /// Scans the pages of a document camera result, in reading order.
    func importReceipt(pageImages: [UIImage]) async {
        await scan { model in
            let pages = await Self.encoded(pageImages)
            await model.read(pages: pages, unreadable: String(localized: "That scan couldn't be read. Try again."))
        }
    }

    /// Scans the pages of a document camera result, given as image data in reading order.
    func importReceipt(pages: [Data]) async {
        await scan { await $0.read(pages: pages, unreadable: String(localized: "That scan couldn't be read. Try again.")) }
    }

    /// The document camera stopped with an error, and closes.
    func scannerFailed() {
        scanNotice = String(localized: "That scan couldn't be read. Try again.")
    }

    /// Runs one scan at a time: another one is ignored while it lasts, so its items are never overwritten.
    private func scan(_ work: @escaping @MainActor (ExpenseFormModel) async -> Void) async {
        guard !isScanning else { return }
        isScanning = true
        scanNotice = nil
        let task = Task { await work(self) }
        scanTask = task
        await task.value
        // a canceled scan can end after the next one has begun
        guard scanTask == task else { return }
        scanTask = nil
        isScanning = false
    }

    /// Gives up the scan running now. The form stays as it is, with no photo added.
    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    /// Encoding full size camera pages takes a while, so it happens away from the main actor.
    @concurrent
    private nonisolated static func encoded(_ images: [UIImage]) async -> [Data] {
        images.compactMap { image in autoreleasepool { image.jpegData(compressionQuality: 0.9) } }
    }

    /// The photo to keep with the expense, showing every page. Nil when no page is an image.
    @concurrent
    private nonisolated static func photo(of pages: [Data]) async -> Data? {
        let compressed = pages.compactMap { page in autoreleasepool { PhotoStore.compressed(page) } }
        return compressed.count > 1 ? PhotoStore.stitched(compressed) ?? compressed.first : compressed.first
    }

    private func read(pages: [Data], unreadable: String) async {
        // shrinking and stitching photos is slow, so none of it runs on the main actor
        guard let photo = await Self.photo(of: pages) else {
            if !Task.isCancelled { scanNotice = unreadable }
            return
        }
        guard !Task.isCancelled else { return }
        // the full photos are read, since the small copy kept with the expense blurs small print
        let parsed = await dependencies.scanner(currencyCode).scan(pages: pages)
        guard !Task.isCancelled else { return }
        // The items come from every page, so the photo kept with them shows every page too.
        receipt.pendingImage = photo
        // the items arrive as a switch to Items would bring them
        Motion.perform(Motion.snappy) { apply(receipt: parsed) }
    }

    /// Fills the form from a scan. Items someone is already on are never replaced, and neither is a day or a
    /// currency the person chose.
    func apply(receipt parsed: ParsedReceipt) {
        guard !split.items.contains(where: { !$0.assignees.isEmpty }) else {
            scanNotice = String(localized: "The receipt is attached. The items you already assigned stay as they are.")
            return
        }
        let charged = parsed.items.filter { !$0.total.isNegative }
        let lineDiscounts = parsed.items.reduce(Int64(0)) { $0 + max(-$1.total.minorUnits, 0) }
        guard !charged.isEmpty else {
            scanNotice = String(localized: "The receipt is attached, but no items could be read. Add them by hand.")
            return
        }
        let otherCurrency = parsed.currencyCode != currencyCode
        let keepsCurrency = otherCurrency && isChosen(.currency)
        // the receipt's numbers would replace an amount that is right in the person's currency with a wrong one
        if keepsCurrency, let total, !total.isZero {
            scanNotice = String(localized: "The receipt is attached. It's in \(parsed.currencyCode), so its prices weren't filled in.")
            return
        }
        // the form as it was, so a scan that replaces a typed amount can say so and Undo can go back to it
        let before = FillState(self)
        beginFill()
        defer { endFill() }
        let typed = total
        if let merchant = parsed.merchant, title.trimmingCharacters(in: .whitespaces).isEmpty { title = merchant }
        var changedDay: Date?
        if let receiptDate = parsed.date, !isChosen(.date) {
            if !Calendar.current.isDate(receiptDate, inSameDayAs: date) { changedDay = receiptDate }
            date = receiptDate
        }
        if !keepsCurrency { currencyCode = parsed.currencyCode }
        split.items = charged.map {
            ItemDraft(name: $0.name, amountText: AmountInput.text(for: $0.total, locale: locale), assignees: [])
        }
        let other = parsed.otherCharges?.minorUnits ?? 0
        let tax = (parsed.tax?.minorUnits ?? 0) + max(other, 0)
        split.taxText = tax == 0 ? "" : AmountInput.text(for: Money(minorUnits: tax, currencyCode: parsed.currencyCode), locale: locale)
        split.tipText = parsed.tip.map { AmountInput.text(for: $0, locale: locale) } ?? ""
        let discount = lineDiscounts + max(-other, 0)
        split.discountText = discount > 0
            ? AmountInput.text(for: Money(minorUnits: discount, currencyCode: parsed.currencyCode), locale: locale) : ""
        split.method = .itemized
        selectedItemID = split.items.first?.id
        let computed = split.itemizedTotal(currencyCode: parsed.currencyCode, locale: locale)
        var replaced: Money?
        if let amount = parsed.total ?? computed {
            if let typed, !typed.isZero, typed != amount { replaced = amount }
            setAmount(amount)
        }
        var notice = parsed.isConsistent
            ? String(localized: "Scanned \(charged.count) items. Choose who had each one.")
            : String(localized: "Scanned \(charged.count) items. The numbers don't fully add up, so check them against the receipt.")
        // the date moves quietly otherwise, and a misread one would file the expense on the wrong day
        if let changedDay {
            let day = changedDay.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
            notice += " " + String(localized: "The date is now \(day), from the receipt.")
        }
        if keepsCurrency {
            notice += " " + String(localized: "The receipt is in \(parsed.currencyCode), but the currency you chose was kept.")
        } else if otherCurrency {
            notice += " " + String(localized: "The currency is now \(parsed.currencyCode), from the receipt.")
        }
        scanNotice = notice

        // A typed amount the receipt replaced is said under the amount, with Undo. Undo goes back to the form
        // before the scan: the amount, its currency, and the split without the scanned items.
        guard let replaced else { return }
        let amount = MoneyFormatting.string(replaced, locale: locale)
        filledNotice = String(localized: "The amount is now \(amount), from the receipt.")
        unmatchedNames = []
        ambiguousNames = []
        finishFill(before: before, isScan: true)
    }
}

/// Who is in the split and how it divides, which go together: the split's fields are per person.
struct PeopleChoice: Equatable {
    var participants: Set<PersonID>
    var split: SplitEditorState

    @MainActor init(_ model: ExpenseFormModel) {
        participants = model.participants
        split = model.split
    }
}

/// The parts of the form a fill can change, at one moment.
struct FillState: Equatable {
    /// The amount as typed, whether it is a refund, and its currency.
    struct Amount: Equatable {
        var text: String
        var isRefund: Bool
        var currencyCode: String
    }

    /// The category, and whether the person or the app chose it.
    struct Category: Equatable {
        var category: ExpenseCategory
        var autoCategory: ExpenseCategory?
        var pickedByHand: Bool
        var suggested: ExpenseCategory?
        /// The title the category was worked out for, so the title put back is not read again.
        var title: String?
    }

    var amount: Amount
    var title: String
    var category: Category
    var date: Date
    var participants: Set<PersonID>
    var payer: PayerState
    var payerPickedByHand: Bool
    var split: SplitEditorState
    var selectedItemID: ItemDraft.ID?
    var autoPeople: PeopleChoice?
    var filledFields: Set<FilledField>
    var scanNotice: String?

    @MainActor init(_ model: ExpenseFormModel) {
        amount = Amount(text: model.amountText, isRefund: model.isRefund, currencyCode: model.currencyCode)
        title = model.title
        category = Category(
            category: model.category, autoCategory: model.autoCategory, pickedByHand: model.categoryPickedByHand,
            suggested: model.suggestedCategory, title: model.categoryTitle
        )
        date = model.date
        participants = model.participants
        payer = model.payer
        payerPickedByHand = model.payerPickedByHand
        split = model.split
        selectedItemID = model.selectedItemID
        autoPeople = model.autoPeople
        filledFields = model.filledFields
        scanNotice = model.scanNotice
    }
}

/// What the last fill changed, for its Undo: the form just before the fill and as the fill left it. Undo puts
/// back only the parts that are still as the fill left them, so whatever the person changed since stays, such
/// as a day or a category they picked. A category the app found since, for the filled title, goes back too.
struct FillUndo {
    var before: FillState
    var after: FillState
    /// True when the fill was a receipt scan, so Undo's hint can say so.
    var isScan = false

    @MainActor func restore(into model: ExpenseFormModel) {
        let now = FillState(model)
        if now.amount == after.amount {
            model.amountText = before.amount.text
            model.isRefund = before.amount.isRefund
            model.currencyCode = before.amount.currencyCode
            putBackSparkle(.currency, in: model)
        }
        if now.title == after.title { model.title = before.title }
        // a category found for the filled title since goes back too; one the person picked stays
        if now.category == after.category || !now.category.pickedByHand {
            model.category = before.category.category
            model.autoCategory = before.category.autoCategory
            model.categoryPickedByHand = before.category.pickedByHand
            model.suggestedCategory = before.category.suggested
            model.categoryTitle = before.category.title
        }
        if now.date == after.date {
            // putting it back is not a pick
            let picked = model.datePickedByHand
            model.date = before.date
            model.datePickedByHand = picked
            putBackSparkle(.date, in: model)
        }
        if now.participants == after.participants { model.participants = before.participants }
        // choosing the filled payer again by hand keeps them
        if now.payer == after.payer, now.payerPickedByHand == after.payerPickedByHand {
            model.payer = before.payer
            model.payerPickedByHand = before.payerPickedByHand
            putBackSparkle(.payer, in: model)
        }
        if now.split == after.split {
            model.split = before.split
            model.selectedItemID = before.selectedItemID
        }
        // who is in and the split count as the form's own choice again only when both went back
        if now.participants == after.participants, now.split == after.split {
            model.autoPeople = before.autoPeople
        }
        if now.scanNotice == after.scanNotice { model.scanNotice = before.scanNotice }
    }

    /// A field put back shows the sparkle only if it did before the fill, as when an earlier fill had set it.
    @MainActor private func putBackSparkle(_ field: FilledField, in model: ExpenseFormModel) {
        if before.filledFields.contains(field) {
            model.filledFields.insert(field)
        } else {
            model.filledFields.remove(field)
        }
    }
}

/// The form as a fill left it. A notice about that fill shows only while the form still matches.
struct FillMark: Equatable {
    var amountText: String
    var currencyCode: String
    var title: String
    var payer: PayerState
    var people: PeopleChoice

    @MainActor init(_ model: ExpenseFormModel) {
        amountText = model.amountText
        currencyCode = model.currencyCode
        title = model.title
        payer = model.payer
        people = PeopleChoice(model)
    }
}

import Foundation
import Observation
import SpltCore

/// How often a new expense repeats, chosen in the form. Nil frequency means it does not.
struct RepeatChoice: Equatable, Sendable {
    var frequency: RecurrenceFrequency?
    var endDate: Date?
}

/// The receipt photo attached to the expense: one already stored, or a new one waiting for Save.
struct ReceiptAttachment: Equatable, Sendable {
    var storedFileName: String?
    var pendingImage: Data?

    var isEmpty: Bool { storedFileName == nil && pendingImage == nil }
}

/// What the expense form shows and edits. Views bind to the plain fields; the computed
/// properties turn them into a validated `Expense` with the SpltCore calculator.
@MainActor
@Observable
final class ExpenseFormModel {
    struct Dependencies {
        var parser: any QuickAddParsing = SmartQuickAddParser()
        var categories: any CategorySuggesting = CategorySuggester()
        /// The category chosen for a shop in To Split last time.
        var rememberedCategory: @MainActor @Sendable (_ shop: String) -> ExpenseCategory? = {
            PaymentInbox.shared.rememberedCategory(merchant: $0)
        }
        var scanner: @Sendable (_ defaultCurrencyCode: String) -> any ReceiptScanning = {
            VisionReceiptScanner(defaultCurrencyCode: $0)
        }
        var receipts: PhotoStore = .receipts
        /// Nil uses the app's cached rates, `DataServices.expenseRates`.
        var rates: ExpenseRates?
        /// Looks up rates for an expense date and currency without blocking. Nil uses `DataServices.rates`.
        var rateLookup: (@Sendable (_ group: SplitGroup, _ date: Date, _ currencyCode: String) async -> ExchangeRates?)?
        var defaults: UserDefaults = .standard
        var locale: Locale = .current
        var now: @Sendable () -> Date = { Date() }
    }

    let mode: ExpenseFormMode
    let dependencies: Dependencies
    @ObservationIgnored let services: DataServices

    var group: SplitGroup?
    var members: [Person] = []
    var me: Person?
    var loadFailed = false
    /// The expense being edited, with the extras and history stored beside it.
    @ObservationIgnored var original: Expense?
    @ObservationIgnored var originalExtras = ExpenseExtras()
    /// What the form would have saved the moment it opened. A field the form still builds the same way
    /// was not edited here, so saving keeps whatever synced into it meanwhile.
    @ObservationIgnored var openedAsBuilt: Expense?
    @ObservationIgnored var template: RecurringExpense?

    /// True when the form was filled from a refund. The amount text holds the size only, as the
    /// number pad has no minus key, so this is what keeps a refund one while its amount is retyped.
    var isRefund = false
    var amountText = ""
    var currencyCode = "USD" { didSet { fieldWasSet(.currency) } }
    /// Holds as much as a description or a pasted bank text is read from. Saving keeps less: `RecordLimits.name`.
    var title = "" {
        didSet {
            let fitted = title.limited(to: Self.longestNote).drawable
            if fitted != title { title = fitted }
        }
    }
    var category: ExpenseCategory = .general
    var date: Date { didSet { if date != oldValue { fieldWasSet(.date) } } }
    var note = "" {
        didSet {
            let fitted = note.drawable
            if fitted != note { note = fitted }
        }
    }
    var payer = PayerState() { didSet { fieldWasSet(.payer) } }
    var participants: Set<PersonID> = []
    var split = SplitEditorState()
    var repeatChoice = RepeatChoice()
    var receipt = ReceiptAttachment()
    var isFindingRate = false
    /// The receipt item waiting for a tap on a person chip to be assigned.
    var selectedItemID: ItemDraft.ID?
    /// True while the payments were divided evenly by the payer chips, so they follow the amount.
    var payersFollowAmount = false
    @ObservationIgnored var fetchedRates: (key: String, rates: ExchangeRates?)?

    var describeText = ""
    var isReading = false
    /// How many reads are running, so one finishing does not hide the spinner of another.
    @ObservationIgnored var readers = 0
    /// The fill from the title running now, so Save can wait for it. See `describeFromTitle()`.
    @ObservationIgnored var titleFillTask: Task<Void, Never>?
    /// The title last filled from, so leaving the field again with the same text never fills twice.
    @ObservationIgnored var lastDescribedTitle: String?
    /// Counts fills that changed the form, so Save can tell one just landed and let the person check it.
    @ObservationIgnored var fillCount = 0
    /// The fields a fill set that nobody has changed since. Their chips show the sparkle. See `endFill()`.
    var filledFields: Set<FilledField> = []
    /// The form as the fill running now found it. Nil outside a fill, when a change is the person's own.
    @ObservationIgnored var fillStart: FillState?
    /// Who is in and the split as the form set them itself: on opening, on a group switch or by a fill.
    /// When they differ from this, the person changed them by hand, and a fill leaves them alone.
    @ObservationIgnored var autoPeople: PeopleChoice?
    /// True once the person chose who paid, even the one already there. A fill then leaves the payer alone.
    @ObservationIgnored var payerPickedByHand = false
    /// True once the person picked the day, or opened an expense already saved with one. A receipt scan then
    /// leaves it alone, unless a fill has changed it since. See `isChosen(_:)`.
    @ObservationIgnored var datePickedByHand = false
    /// The currency the person picked, or the one a saved expense opened with. Kept as its code, so a currency
    /// that a group switch or a fill set since is not taken for theirs.
    @ObservationIgnored var pickedCurrency: String?
    /// The title typed before dictation began. The words heard go after it.
    @ObservationIgnored var titleBeforeDictation = ""
    /// The title as dictation last left it.
    @ObservationIgnored var dictatedTitle: String?
    /// What the last fill changed, for its Undo. Nil when it changed nothing or was undone.
    @ObservationIgnored var fillUndo: FillUndo?
    /// The form as the last fill left it; its notice shows only while the form still matches.
    @ObservationIgnored var fillMark: FillMark?
    var filledNotice: String?
    var unmatchedNames: [String] = []
    /// Names in a note that fit more than one person in the group.
    var ambiguousNames: [String] = []
    /// The latest category the detector found for the title, whether or not it was applied.
    var suggestedCategory: ExpenseCategory?
    /// The category the detector set by itself. Nil once the person picks one, so it is never overwritten.
    var autoCategory: ExpenseCategory?
    /// True once the person chose a category in the sheet. Detection then only offers, never changes it.
    var categoryPickedByHand = false
    /// The title the category was last worked out for, so the same title is not read twice.
    @ObservationIgnored var categoryTitle: String?
    var possibleDuplicates: [Expense] = []
    var isScanning = false
    var scanNotice: String?
    /// The receipt being read, so it can be canceled.
    @ObservationIgnored var scanTask: Task<Void, Never>?
    /// Why the split kept its method when another was picked. See `methodNotice`.
    var splitNotice: MethodNotice?
    var saveCount = 0
    var saveError: String?
    /// What this form stored. A second tap on Save hands this back and stores nothing.
    @ObservationIgnored var savedExpense: Expense?
    @ObservationIgnored private var snapshot: Snapshot?
    @ObservationIgnored var categoryTask: Task<Void, Never>?

    init(mode: ExpenseFormMode, services: DataServices, dependencies: Dependencies = Dependencies()) {
        self.mode = mode
        self.services = services
        self.dependencies = dependencies
        self.date = dependencies.now()
        load()
        snapshot = Snapshot(self)
        autoPeople = PeopleChoice(self)
        payerPickedByHand = false
        datePickedByHand = isEditing
        pickedCurrency = isEditing ? currencyCode : nil
    }

    // MARK: Derived values

    var isEditing: Bool {
        switch mode {
        case .add: false
        case .edit, .editRecurring: true
        }
    }

    var isEditingRecurring: Bool {
        if case .editRecurring = mode { return true }
        return false
    }

    /// A recurring template stores no photo, so offering one there would drop it on Save.
    var canAttachReceipt: Bool { !isEditingRecurring }

    var locale: Locale { dependencies.locale }
    var groupCurrencyCode: String { group?.currencyCode ?? currencyCode }

    var total: Money? {
        guard let typed = AmountInput.money(amountText, currencyCode: currencyCode, locale: locale, allowNegative: isRefund) else {
            return nil
        }
        return isRefund && typed.isPositive ? Money(minorUnits: -typed.minorUnits, currencyCode: typed.currencyCode) : typed
    }

    /// The amount as typed, with the minus sign of a refund, for the large figure.
    var signedAmountText: String {
        isRefund && !amountText.isEmpty && !amountText.hasPrefix("-") ? "-" + amountText : amountText
    }

    var isDirty: Bool { snapshot.map { $0 != Snapshot(self) } ?? false }

    /// The member's name, or "You" for the person using the app.
    func displayName(for id: PersonID) -> String {
        if id == me?.id { return String(localized: "You") }
        return members.first { $0.id == id }?.name ?? String(localized: "Someone")
    }

    func person(_ id: PersonID) -> Person? { members.first { $0.id == id } }

    /// Members in display order who are in the split, for the editors.
    var participantList: [Person] { members.filter { participants.contains($0.id) } }

    // MARK: Editing helpers

    func toggleParticipant(_ id: PersonID) {
        if participants.contains(id) {
            participants.remove(id)
        } else {
            participants.insert(id)
        }
    }

    func addItem() {
        split.items.append(ItemDraft(assignees: []))
    }

    func removeItems(at offsets: IndexSet) {
        split.items.remove(atOffsets: offsets)
    }

    func assign(_ person: PersonID, to item: ItemDraft.ID) {
        guard let index = split.items.firstIndex(where: { $0.id == item }) else { return }
        if split.items[index].assignees.contains(person) {
            split.items[index].assignees.remove(person)
        } else {
            split.items[index].assignees.insert(person)
        }
    }

    func assignEveryone(to item: ItemDraft.ID) {
        guard let index = split.items.firstIndex(where: { $0.id == item }) else { return }
        let everyone = Set(members.map(\.id))
        split.items[index].assignees = split.items[index].assignees == everyone ? [] : everyone
    }

    /// Sets the amount to what the items, tax and tip come to.
    func useItemsAsTotal() {
        guard let value = split.itemizedTotal(currencyCode: currencyCode, locale: locale), value.isPositive else { return }
        amountText = AmountInput.text(for: value, locale: locale)
    }

    func selectPayer(_ id: PersonID) {
        payer.single = id
    }

    func setMultiplePayers(_ enabled: Bool) {
        payersFollowAmount = false
        payer.isMultiple = enabled
        guard enabled else { return }
        if payer.selected.isEmpty, let single = payer.single ?? me?.id { payer.selected = [single] }
        if let total, payer.selected.count == 1, let only = payer.selected.first, payer.amounts[only, default: ""].isEmpty {
            payer.amounts[only] = AmountInput.text(for: total, locale: locale)
        }
    }

    func togglePayer(_ id: PersonID) {
        payersFollowAmount = false
        if payer.selected.contains(id) {
            payer.selected.remove(id)
        } else {
            payer.selected.insert(id)
        }
    }

    /// A payment typed by hand. It stays as typed when the amount changes afterwards.
    func setPayerAmount(_ text: String, for id: PersonID) {
        payersFollowAmount = false
        payer.amounts[id] = text
    }

    func splitPaymentsEvenly() {
        guard let total else { return }
        payer.splitEvenly(total: total, locale: locale)
    }

    func changeCurrency(to code: String) {
        currencyCode = code.uppercased()
        pickedCurrency = currencyCode
    }

    func clearReceipt() {
        receipt = ReceiptAttachment()
    }

    /// Makes a change the form made by itself, such as a category found for a prefilled title, without
    /// it counting as an edit when the form was untouched before.
    func changeQuietly(_ change: () -> Void) {
        let wasClean = !isDirty
        change()
        if wasClean { snapshot = Snapshot(self) }
    }

    /// The values that matter for "discard changes?".
    private struct Snapshot: Equatable {
        var amountText: String
        var isRefund: Bool
        var currencyCode: String
        var title: String
        var category: ExpenseCategory
        var note: String
        var date: Date
        var groupID: GroupID?
        var payer: PayerState
        var participants: Set<PersonID>
        var split: SplitEditorState
        var repeatChoice: RepeatChoice
        var receipt: ReceiptAttachment

        @MainActor init(_ model: ExpenseFormModel) {
            amountText = model.amountText
            isRefund = model.isRefund
            currencyCode = model.currencyCode
            title = model.title
            category = model.category
            note = model.note
            date = model.date
            groupID = model.group?.id
            payer = model.payer
            participants = model.participants
            split = model.split
            repeatChoice = model.repeatChoice
            receipt = model.receipt
        }
    }
}

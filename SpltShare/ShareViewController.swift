import SpltCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Takes a screenshot, or a copied bank text, from the share sheet and saves the payment in it to To Split.
/// It reads on the device, shows what it found, and keeps nothing but the shop and the amount.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        PasteGuard.shared.install()
        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor
@Observable
final class ShareModel {
    var merchant = ""
    var amountText = ""
    var currencyCode = PaymentAmount.localCurrencyCode
    var isReading = true
    var foundNothing = false
    /// When the screenshot or text says it was paid. Nil means now.
    var paidAt: PaymentDate?
    /// The day shown in the sheet: the day that was read, or today when nothing was.
    var pickedDay = Date()
    /// The payment couldn't be saved, so the sheet stays open to try again.
    var saveFailed = false
    /// The payment was split before, so nothing was added.
    var isAlreadySplit = false

    private let context: NSExtensionContext?

    init(context: NSExtensionContext?) {
        self.context = context
    }

    /// Read as the app's amount field reads it, in this iPhone's way of writing numbers, and failing that
    /// the forgiving way bank texts are read, so "12.50" still works on a phone that writes "12,50".
    var amount: Money? {
        let text = amountText.trimmingCharacters(in: .whitespaces)
        if let parsed = try? MoneyParser.parse(text, currencyCode: currencyCode, locale: .current, allowNegative: false),
           parsed.isPositive {
            return parsed
        }
        return PaymentTextParser.decimal(text, fractionDigits: Currency.minorUnitExponent(for: currencyCode))
            .flatMap { PaymentAmount.money($0, currencyCode: currencyCode) }
    }

    /// The currency menu: what was found and this iPhone's currency first, then every other in code order.
    var currencyChoices: [String] {
        let lead = [currencyCode, PaymentAmount.localCurrencyCode]
        var seen = Set<String>()
        return (lead + Self.allCurrencies).filter { seen.insert($0).inserted }
    }

    private static let allCurrencies = Locale.commonISOCurrencyCodes.sorted()

    /// A currency in the menu: "USD · US Dollar", or the code alone when the system has no name for it.
    static func menuTitle(for code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code).map { String(localized: "\(code) · \($0)") } ?? code
    }

    func load() async {
        defer { isReading = false }
        let providers = (context?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }),
           let data = await Self.data(from: provider, type: .image),
           // A camera photo keeps its turn in its metadata, so it is turned upright before reading.
           // A full-size photo is also too large for an extension's memory, so it is read smaller.
           let image = UprightImage.makeForExtension(data) {
            fill(await ScreenshotPaymentReader.read(image))
        } else if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }),
                  let data = await Self.data(from: provider, type: .plainText),
                  let fullText = String(data: data, encoding: .utf8) {
            // as the Shortcuts action does: a payment is near the top, and a long statement would take seconds
            let text = String(fullText.prefix(2_000))
            if let parsed = PaymentTextParser.parse(text) {
                fill(ScreenshotPaymentReader.Reading(merchant: parsed.merchant, amount: parsed.amount, date: parsed.date))
            } else {
                fill(ScreenshotPaymentReader.reading(from: text.components(separatedBy: .newlines)))
            }
        }
        foundNothing = amount == nil
    }

    private func fill(_ reading: ScreenshotPaymentReader.Reading) {
        merchant = reading.merchant ?? ""
        paidAt = reading.date
        pickedDay = reading.date?.date ?? Date()
        if let found = reading.amount {
            currencyCode = found.currencyCode
            // written as the app writes amounts: "12.50", or "12,50" where that is the way
            amountText = found.plainString(locale: .current)
        }
    }

    func save() {
        guard let amount else { return }
        let now = Date()
        let name = merchant, paid = PaymentDate.resolved(read: paidAt, pickedDay: pickedDay, now: now)
        guard let saved = PaymentInboxFile.shared.captureByHand(
            merchant: name, amount: amount, date: paid.date, timeKnown: paid.hasTime, now: now
        ) else {
            saveFailed = true
            return
        }
        guard saved.status != .split else {
            isAlreadySplit = true
            return
        }
        WidgetCenter.shared.reloadAllTimelines()
        finish()
    }

    func finish() {
        context?.completeRequest(returningItems: nil)
    }

    func cancel() {
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private static func data(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            // @Sendable so it never takes on the main actor: the provider calls it on its own queue
            _ = provider.loadDataRepresentation(for: type) { @Sendable data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            Form {
                if model.isReading {
                    Section {
                        RaisedRows {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Reading…")
                                    .foregroundStyle(Ink.secondary)
                            }
                        }
                    }
                    .raisedSection()
                } else {
                    Section {
                        RaisedRows {
                            TextField("Shop or person", text: $model.merchant)
                            HStack {
                                TextField("Amount", text: $model.amountText)
                                    .keyboardType(.decimalPad)
                                    .font(Typeface.figure)
                                // names in the menu, and only the code once it closes, so the amount keeps its room
                                Picker(selection: $model.currencyCode) {
                                    ForEach(model.currencyChoices, id: \.self) { Text(ShareModel.menuTitle(for: $0)).tag($0) }
                                } label: {
                                    Text("Currency")
                                } currentValueLabel: {
                                    Text(model.currencyCode)
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }
                            DatePicker("Date", selection: $model.pickedDay, in: ...Date(), displayedComponents: .date)
                        }
                    } footer: {
                        Text(model.foundNothing
                             ? "Splt couldn't find an amount. Type it in, and it waits in To Split until you split it."
                             : "Check what Splt found. It waits in To Split on this iPhone until you split it.")
                            .paperFooter()
                    }
                    .raisedSection()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle("Add to To Split")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { model.cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { model.save() }
                        .disabled(model.amount == nil)
                }
            }
            .alert("Couldn't Save", isPresented: $model.saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The payment couldn't be saved. Try again.")
            }
            .alert("Already Added", isPresented: $model.isAlreadySplit) {
                Button("OK", role: .cancel) { model.finish() }
            } message: {
                Text("You already split this payment, so nothing was added.")
            }
        }
        // the extension has no asset catalog, so without this its buttons fall back to system blue
        .tint(Ink.text)
    }
}

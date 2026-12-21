#if DEBUG
import Foundation
import SpltCore

extension ExpenseFormModel {
    /// `-samplereceipt` scans a receipt over a typed amount when a new expense opens, to see the line that
    /// says the amount changed, with its Undo. Debug builds only.
    func applySampleReceiptIfAsked(arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard arguments.contains("-samplereceipt"), filledNotice == nil, total == nil else { return }
        let currency = currencyCode
        func money(_ minorUnits: Int64) -> Money { Money(minorUnits: minorUnits, currencyCode: currency) }
        setAmount(money(4000))
        var receipt = ParsedReceipt(currencyCode: currency)
        receipt.merchant = "Time Out Market"
        receipt.items = [
            ReceiptLineItem(name: "Pastéis de nata", quantity: 4, unitPrice: money(150), total: money(600)),
            ReceiptLineItem(name: "Bacalhau à Brás", quantity: 2, unitPrice: money(1450), total: money(2900)),
            ReceiptLineItem(name: "Vinho verde", quantity: 1, unitPrice: nil, total: money(1320))
        ]
        receipt.total = money(4820)
        apply(receipt: receipt)
    }
}
#endif

import CoreGraphics
import Foundation
import SpltCore
import Vision

/// Reads a payment from a screenshot of Wallet, a bank app or a receipt. Everything stays on the device,
/// and the person checks what it found before it is kept.
enum ScreenshotPaymentReader {
    struct Reading: Equatable, Sendable {
        var merchant: String?
        var amount: Money?
        /// When the screen says it was paid. Nil means now.
        var date: PaymentDate?

        init(merchant: String?, amount: Money?, date: PaymentDate? = nil) {
            self.merchant = merchant
            self.amount = amount
            self.date = date
        }
    }

    /// Put between pieces of text that sit side by side on one row, such as a label and its amount.
    /// Wider than one space, so a quantity and a price never read as one grouped number.
    static let cellGap = "   "

    @concurrent
    static func read(_ image: CGImage, localCurrency: String = PaymentAmount.localCurrencyCode, now: Date = Date()) async -> Reading {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        let observations = (try? await request.perform(on: image)) ?? []
        let cells = observations.compactMap { observation -> (text: String, box: CGRect)? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return (text, observation.boundingBox.cgRect)
        }
        return reading(from: rows(of: cells), localCurrency: localCurrency, now: now)
    }

    /// Text that sits at one height, left to right, top of the screen first: "Total" and "$39.90" make one row.
    static func rows(of cells: [(text: String, box: CGRect)]) -> [String] {
        var rows: [[(text: String, box: CGRect)]] = []
        for cell in cells.filter({ $0.box.height > 0 }).sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last?.last, abs(cell.box.midY - last.box.midY) <= 0.6 * min(cell.box.height, last.box.height) {
                rows[rows.count - 1].append(cell)
            } else {
                rows.append([cell])
            }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: cellGap) }
    }

    /// The charged amount, read as bank texts are: balances, limits, plus amounts and money coming in are
    /// left out, a total line wins, and otherwise the first amount from the top. The merchant comes from the
    /// sentence around the amount when it reads like a bank text, otherwise from the amount's own row or the
    /// first line of words that isn't screen furniture.
    static func reading(
        from lines: [String], localCurrency: String = PaymentAmount.localCurrencyCode, now: Date = Date()
    ) -> Reading {
        let amount = PaymentTextParser.chargeAmount(in: lines, localCurrency: localCurrency)
        let row = amount.flatMap { amount in
            lines.firstIndex { PaymentTextParser.located(in: $0, localCurrency: localCurrency).contains { $0.money == amount } }
        }
        return Reading(
            merchant: merchant(in: lines, amountRow: row).map { String($0.prefix(60)) },
            amount: amount,
            date: date(in: lines, localCurrency: localCurrency, now: now)
        )
    }

    // MARK: Merchant

    private static let chrome = [
        "wallet", "transactions", "latest transactions", "transaction details", "done", "back", "apple pay", "pending",
        "card balance", "details", "receipt", "today", "yesterday", "total", "amount", "status", "approved", "search",
        "now", "checkout", "inbox", "accounts", "edit", "cancel", "close", "gesamt", "montant", "totale", "betrag",
        "order total", "amount charged", "amount paid", "grand total", "subtotal", "tax", "tip",
        "foreign transaction", "exchange rate", "original amount", "converted amount"
    ]
    private static let furniture = [
        "\\b(?:text message|imessage|sms)\\b", "\\bending(?: in)?\\b", "•••", "\\b(?:visa|mastercard|amex) [•*x]",
        "^to:", "\\byour\\b", "\\bthanks?\\b", "\\bthank you\\b", "\\border\\b", "\\breceipt\\b", "\\bcheckout\\b",
        "\\b(?:balance|available|avl|limit|payment due|kontostand|saldo|guthaben|verfügbar|solde|disponible|disponibile|beschikbaar|limite)\\b"
    ]

    private static func merchant(in lines: [String], amountRow: Int?) -> String? {
        if let amountRow {
            let window = lines[max(0, amountRow - 2)...min(lines.count - 1, amountRow + 2)].joined(separator: " ")
                .replacingOccurrences(of: cellGap, with: " ")
            if PaymentTextParser.isDebit(window.lowercased()), let name = PaymentTextParser.merchant(in: window) {
                return name
            }
            // a list row, such as "Blue Bottle Coffee   $6.50"
            let label = lines[amountRow].components(separatedBy: cellGap).first { cell in
                PaymentTextParser.amounts(in: cell).isEmpty && !cell.contains(where: \.isNumber)
            }
            if let label, isName(label) { return label.trimmingCharacters(in: .whitespaces) }
        }
        for (index, line) in lines.enumerated() {
            let next = index + 1 < lines.count ? lines[index + 1].lowercased() : ""
            // the sender above "Text Message" in Messages, or above "To: me" in Mail
            if next.hasPrefix("text message") || next.hasPrefix("imessage") || next.hasPrefix("to:") { continue }
            guard PaymentTextParser.amounts(in: line).isEmpty else { continue }
            let cells = line.components(separatedBy: cellGap).filter { cell in
                let lower = cell.lowercased().trimmingCharacters(in: .whitespaces)
                return !chrome.contains(lower) && lower.range(of: "^[0-9]{1,2}[:.][0-9]{2}|ago$", options: .regularExpression) == nil
            }
            guard let first = cells.first, isName(first) else { continue }
            return cells.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func isName(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        guard trimmed.filter(\.isLetter).count >= 2, let first = trimmed.first, !"‹<←〈✕×".contains(first),
              !chrome.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") }),
              lower.range(of: "^[0-9]{1,2}[:.][0-9]{2}", options: .regularExpression) == nil,
              !PaymentDateReader.mentionsDay(trimmed) else { return false }
        return !furniture.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: Date

    /// The one day the screen shows, leaving out due dates. Nothing when it shows several, as a list does.
    private static func date(in lines: [String], localCurrency: String, now: Date) -> PaymentDate? {
        let priced = lines.filter { !PaymentTextParser.amounts(in: $0, localCurrency: localCurrency).isEmpty }
        guard priced.count < 3 || lines.contains(where: { $0.lowercased().contains("total") }) else { return nil }
        var found: [PaymentDate] = []
        for line in lines where line.lowercased().range(of: "\\bdue\\b", options: .regularExpression) == nil {
            if let date = PaymentDateReader.find(in: line, now: now), !found.contains(date) { found.append(date) }
        }
        return found.count == 1 ? found[0] : nil
    }
}

import Foundation
import SpltCore

/// Reads a group's CSV export and rebuilds the expenses and settlements in it.
///
/// Each row holds the cost and, per member, what that person paid minus what they owe. The
/// importer works back from that. With one payer, shares are exact, or an equal split when
/// they are equal. With several payers it assumes an equal split among everyone with a
/// non zero balance, and when that does not fit it keeps what each person paid or owes on
/// balance. Rows it cannot rebuild are skipped and reported as warnings.
enum GroupCSVImporter {
    private static let fixedColumns = ["date", "description", "category", "cost", "currency"]
    /// More than any real expense. It bounds single cells only: a row can have any number of
    /// columns, so sums over a row's cells are done in Int128.
    private static let largestAmount: Int64 = 1_000_000_000_000_000

    static func parse(
        _ text: String,
        groupID: GroupID,
        knownPeople: [String: PersonID] = [:],
        timeZone: TimeZone = .current
    ) throws -> GroupCSVImport {
        let rows = CSVText.rows(text)
        guard let header = rows.first else { throw DataError.unreadableCSV("The file is empty.") }
        let calendar = calendar(timeZone)
        let columns: Columns
        var byPosition = false
        switch namedColumns(header) {
        case .success(let named):
            columns = named
        case .failure(let error):
            // The names are in the language of the exporting account, the order is not. Without
            // the English names, a file with enough columns and a date in the first is read by position.
            guard header.count > fixedColumns.count,
                  rows.dropFirst().contains(where: { date(($0.first ?? "").trimmingCharacters(in: .whitespaces), calendar: calendar) != nil })
            else { throw error }
            columns = Columns()
            byPosition = true
        }

        var known: [String: PersonID] = [:]
        for (name, id) in knownPeople { known[normalized(name)] = id }
        var members: [String: PersonID] = [:]
        let memberOrder = memberColumns(in: header, from: columns.firstMember)
        for member in memberOrder {
            // two columns never become one person, even when their names match the same known person
            let match = known[normalized(member.name)].flatMap { members.values.contains($0) ? nil : $0 }
            members[member.name] = match ?? PersonID()
        }

        var result = GroupCSVImport(
            memberNames: memberOrder.map(\.name), members: members, expenses: [], payments: [], warnings: []
        )

        for (offset, row) in rows.dropFirst().enumerated() {
            let line = offset + 2
            func cell(_ column: Int) -> String {
                column < row.count ? row[column].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            let description = CSVText.restored(cell(columns.description))
            if description.isEmpty && cell(columns.cost).isEmpty { continue }
            if cell(columns.cost).isEmpty,
               description.caseInsensitiveCompare(GroupCSVExporter.totalBalanceLabel) == .orderedSame { continue }
            // the closing row has another label in another language, but still no date and no cost
            if byPosition, cell(columns.cost).isEmpty, cell(columns.date).isEmpty { continue }

            func skip(_ message: String) {
                result.warnings.append(ImportWarning(line: line, message: message))
            }
            guard let date = date(cell(columns.date), calendar: calendar) else { skip("Unreadable date."); continue }
            let currency = cell(columns.currency).uppercased()
            guard currency.count == 3, currency.allSatisfy({ $0.isASCII && $0.isLetter }) else { skip("Missing currency."); continue }
            guard let cost = try? MoneyParser.parse(cell(columns.cost), currencyCode: currency, locale: GroupCSVExporter.posix),
                  !cost.isZero, abs(cost.minorUnits) <= largestAmount else { skip("Unreadable or zero cost."); continue }

            var nets: [PersonID: Int64] = [:]
            // people with a zero in this row: they are in it, but owe and are owed nothing
            var even: [PersonID] = []
            var readable = true
            for member in memberOrder {
                let text = cell(member.column)
                if text.isEmpty { continue }
                guard let amount = try? MoneyParser.parse(text, currencyCode: currency, locale: GroupCSVExporter.posix),
                      abs(amount.minorUnits) <= largestAmount,
                      let id = members[member.name] else { readable = false; break }
                if amount.isZero { even.append(id) } else { nets[id] = amount.minorUnits }
            }
            guard readable else { skip("Unreadable member amount."); continue }
            guard nets.values.reduce(Int128(0), { $0 + Int128($1) }) == 0 else { skip("Member amounts do not add up to zero."); continue }

            let category = cell(columns.category)
            if category.caseInsensitiveCompare(GroupCSVExporter.paymentCategory) == .orderedSame {
                guard let payment = payment(nets: nets, cost: cost, date: date, groupID: groupID) else {
                    skip("A payment needs exactly one payer and one receiver.")
                    continue
                }
                result.payments.append(payment)
                continue
            }
            // A file exported in another language names payments in that language. Only a row shaped
            // like a payment becomes one; any other row stays an expense, which keeps the same balances.
            if isPaymentWord(category), let payment = payment(nets: nets, cost: cost, date: date, groupID: groupID) {
                result.payments.append(payment)
                continue
            }
            if nets.isEmpty && even.isEmpty { skip("No one in this row paid or owes anything."); continue }
            guard let expense = expense(
                title: title(from: description), category: ImportCategoryMap.category(for: category),
                cost: cost, date: date, nets: nets, even: even, groupID: groupID
            ) else { skip("The amounts cannot be matched to payers and shares."); continue }
            result.expenses.append(expense)
        }
        return result
    }

    /// The title as the expense editor saves one: on one line, with nothing around it. A row with a cost
    /// and no description still changes balances, so it is kept, under the title Siri gives an expense
    /// that has none.
    private static func title(from description: String) -> String {
        let line = description.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? String(localized: "Expense") : line
    }

    private static func payment(nets: [PersonID: Int64], cost: Money, date: Date, groupID: GroupID) -> Payment? {
        guard nets.count == 2,
              let payer = nets.first(where: { $0.value > 0 }),
              let receiver = nets.first(where: { $0.value < 0 })?.key,
              payer.value == abs(cost.minorUnits) else { return nil }
        let amount = Money(minorUnits: abs(cost.minorUnits), currencyCode: cost.currencyCode)
        return Payment(groupID: groupID, payer: payer.key, receiver: receiver, amount: amount, date: date)
    }

    private static func expense(
        title: String, category: ExpenseCategory, cost: Money, date: Date,
        nets: [PersonID: Int64], even: [PersonID], groupID: GroupID
    ) -> Expense? {
        let sign: Int64 = cost.minorUnits < 0 ? -1 : 1
        let total = abs(cost.minorUnits)
        let signed = nets.mapValues { $0 * sign }
        let payers = signed.filter { $0.value > 0 }
        let currency = cost.currencyCode
        func money(_ units: Int64) -> Money { Money(minorUnits: units * sign, currencyCode: currency) }

        let paid: [PersonID: Int64]
        let shares: [PersonID: Int64]
        if payers.count == 1, let payer = payers.first {
            paid = [payer.key: total]
            var owed = signed.filter { $0.value < 0 }.mapValues { -$0 }
            let own = total - payer.value
            guard own >= 0 else { return nil }
            if own > 0 { owed[payer.key] = own }
            shares = owed
        } else if payers.count > 1 {
            guard let rebuilt = equalSplit(signed: signed, total: total, currency: currency)
                ?? keepingNets(signed: signed, total: total) else { return nil }
            paid = rebuilt.paid
            shares = rebuilt.shares
        } else {
            // Nobody owes anybody: the people in the row paid their own equal shares.
            guard let equal = try? SplitCalculator.shares(
                for: .equal(participants: Set(even)), total: Money(minorUnits: total, currencyCode: currency)
            ) else { return nil }
            paid = equal.mapValues(\.minorUnits).filter { $0.value != 0 }
            shares = equal.mapValues(\.minorUnits)
        }

        let participants = Set(shares.keys)
        let exact = shares.mapValues(money)
        let equalShares = try? SplitCalculator.shares(for: .equal(participants: participants), total: cost)
        let split: SplitDefinition = equalShares == exact ? .equal(participants: participants) : .exact(amounts: exact)
        let expense = Expense(
            groupID: groupID, title: title, total: cost, date: date, category: category,
            payers: paid.mapValues(money), split: split
        )
        return (try? expense.validate()) == nil ? nil : expense
    }

    private typealias Rebuilt = (paid: [PersonID: Int64], shares: [PersonID: Int64])

    /// Several payers and an equal split among everyone in the row, when the amounts allow it.
    private static func equalSplit(signed: [PersonID: Int64], total: Int64, currency: String) -> Rebuilt? {
        let people = Array(signed.keys)
        let equal = try? SplitCalculator.shares(for: .equal(participants: Set(people)), total: Money(minorUnits: total, currencyCode: currency))
        guard let equal else { return nil }
        var contributions: [PersonID: Int64] = [:]
        for person in people {
            let value = signed[person, default: 0] + (equal[person]?.minorUnits ?? 0)
            guard value >= 0 else { return nil }
            if value > 0 { contributions[person] = value }
        }
        return (contributions, equal.mapValues(\.minorUnits))
    }

    /// The file does not say who paid what, only each person's balance, so this keeps the balances:
    /// people who are owed paid that much and people who owe have that share. What is left of the
    /// cost was paid by one payer for themselves, which changes nobody's balance.
    private static func keepingNets(signed: [PersonID: Int64], total: Int64) -> Rebuilt? {
        var paid = signed.filter { $0.value > 0 }
        var shares = signed.filter { $0.value < 0 }.mapValues { -$0 }
        let paidSum = paid.values.reduce(Int128(0)) { $0 + Int128($1) }
        // the people who paid can never have paid more than the cost
        guard paidSum <= Int128(total) else { return nil }
        let rest = total - Int64(paidSum)
        guard rest >= 0, let payer = paid.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return nil }
        if rest > 0 {
            paid[payer, default: 0] += rest
            shares[payer] = rest
        }
        return (paid, shares)
    }

    /// The word for a payment in the languages a group can be exported in, folded like `matchKey`.
    private static let paymentWords: Set<String> = [
        "payment", "pago", "pagamento", "paiement", "zahlung", "betaling", "betalning", "maksu", "platba",
        "platnosc", "płatnosc", "plata", "odeme", "pembayaran", "thanh toan", "платеж", "оплата", "תשלום",
        "دفعة", "支払い", "付款", "支付", "결제", "지불"
    ].reduce(into: []) { $0.insert($1.matchKey) }

    private static func isPaymentWord(_ text: String) -> Bool {
        paymentWords.contains(text.matchKey)
    }

    /// The member columns of a header and a name for each. A name that is already taken gets a
    /// number, as the exporter numbers two people with the same name, so every column stays its own person.
    static func memberColumns(in header: [String], from first: Int) -> [(name: String, column: Int)] {
        var taken: Set<String> = []
        var result: [(name: String, column: Int)] = []
        for column in first..<max(header.count, first) {
            // as long as any name can be, so the person can still be sent to iCloud
            let name = CSVText.restored(header[column].trimmingCharacters(in: .whitespacesAndNewlines))
                .limited(to: RecordLimits.name)
            guard !name.isEmpty else { continue }
            var unique = name
            var count = 1
            while taken.contains(unique) {
                count += 1
                unique = "\(name) (\(count))"
            }
            taken.insert(unique)
            result.append((unique, column))
        }
        return result
    }

    /// Where the fixed columns are. The defaults are the usual export order.
    struct Columns {
        var date = 0, description = 1, category = 2, cost = 3, currency = 4
        var firstMember: Int { max(date, description, category, cost, currency) + 1 }
    }

    /// The fixed columns of a header, by their English names or else by position. Nil when the
    /// header has too few columns to be an export.
    static func columns(in header: [String]) -> Columns? {
        if case .success(let named) = namedColumns(header) { return named }
        return header.count > fixedColumns.count ? Columns() : nil
    }

    private static func namedColumns(_ header: [String]) -> Result<Columns, DataError> {
        let names = header.map { normalized($0) }
        var columns = Columns()
        for name in fixedColumns {
            guard let index = names.firstIndex(of: name) else {
                return .failure(.unreadableCSV("The header has no \(name) column."))
            }
            switch name {
            case "date": columns.date = index
            case "description": columns.description = index
            case "category": columns.category = index
            case "cost": columns.cost = index
            default: columns.currency = index
            }
        }
        return .success(columns)
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// A date such as 2025-03-14, placed at noon so a shifted time zone does not change the day.
    private static func date(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
              (1900...2200).contains(year) else { return nil }
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
        else { return nil }
        return date
    }
}

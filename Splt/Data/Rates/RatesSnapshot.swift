import Foundation
import Observation
import SpltCore
import Synchronization

/// The latest tables the app already holds, readable without waiting. Forms that need an answer
/// on the spot read this; the service fills it in the background. Until it has, the tables saved by an
/// earlier run answer, so the same amount leads from the moment the app opens. A screen that reads it is
/// drawn again when new rates load, and anything else can listen for `didChange`.
final class RatesSnapshot: Sendable, Observable {
    /// Posted after a new table loads.
    static let didChange = Notification.Name("RatesSnapshot.didChange")

    private struct Held {
        /// Loaded or downloaded since the app started.
        var loaded: [String: RateTable] = [:]
        /// Left by an earlier run. They can be old, so they answer only until one loads.
        var saved: [String: RateTable] = [:]

        /// Any table, for amounts in several currencies: the first by base, or the newest saved one.
        var any: RateTable? {
            loaded.values.min { $0.base < $1.base } ?? saved.values.max { $0.fetchedAt < $1.fetchedAt }
        }

        func table(for base: String) -> RateTable? {
            (loaded.isEmpty ? saved : loaded)[base] ?? any
        }
    }

    private let state = Mutex(Held())
    private let registrar = ObservationRegistrar()

    private var held: Held {
        registrar.access(self, keyPath: \.held)
        return state.withLock { $0 }
    }

    /// Takes the tables an earlier run saved.
    func start(with saved: [RateTable]) {
        state.withLock { $0.saved = Dictionary(saved.map { ($0.base, $0) }, uniquingKeysWith: { first, _ in first }) }
    }

    func store(_ table: RateTable) {
        let isNew = state.withLock { held in
            guard held.loaded[table.base] != table else { return false }
            held.loaded[table.base] = table
            return true
        }
        guard isNew else { return }
        // said once the table is in, so whoever reads again finds it
        registrar.withMutation(of: self, keyPath: \.held) {}
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// What one unit of each currency is worth in the base of a held table, for ranking amounts across currencies.
    /// Empty until a table has ever been loaded.
    func unitValues() -> [String: Double] {
        guard let table = held.any else { return [:] }
        var values = [table.base: 1.0]
        for (code, rate) in table.rates {
            let perBase = NSDecimalNumber(decimal: rate).doubleValue
            if perBase > 0 { values[code] = 1 / perBase }
        }
        return values
    }

    /// Rates for a group: its pinned rate wins for its own currency pair, and any held table
    /// answers the other pairs. Nil when the group has neither.
    func exchangeRates(for group: SplitGroup) -> ExchangeRates? {
        RatesService.exchangeRates(table: held.table(for: group.currencyCode), pinned: group.pinnedRate)
    }
}

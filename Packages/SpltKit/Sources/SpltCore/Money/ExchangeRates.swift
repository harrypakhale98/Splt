import Foundation

/// Exchange rates against a base currency, with optional hand pinned pairs.
///
/// `rates` holds how many units of each currency one unit of the base buys, the shape that
/// ECB backed feeds use. Pinned rates win over the table and work in both directions.
/// Rates are only used to convert; stored amounts stay integer minor units.
public struct ExchangeRates: Hashable, Sendable, Codable {
    public var baseCurrency: String
    public var rates: [String: Decimal]
    public var pinned: [PinnedRate]
    public var asOf: Date?

    public init(
        baseCurrency: String,
        rates: [String: Decimal],
        pinned: [PinnedRate] = [],
        asOf: Date? = nil
    ) {
        self.baseCurrency = baseCurrency.uppercased()
        self.rates = Dictionary(rates.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { _, latest in latest })
        self.pinned = pinned
        self.asOf = asOf
    }

    /// Units of `to` for one unit of `from`, or nil when the pair is unknown.
    public func rate(from: String, to: String) -> Decimal? {
        rateParts(from: from, to: to).map { $0.multiplier / $0.divisor }
    }

    /// The rate as a fraction. Decimal division cuts off rather than rounds, so converting
    /// divides last: a result of exactly half a minor unit then stays exact and rounds away from zero.
    private func rateParts(from: String, to: String) -> (multiplier: Decimal, divisor: Decimal)? {
        let from = from.uppercased()
        let to = to.uppercased()
        if from == to { return (1, 1) }
        if let direct = pinned.first(where: { $0.from == from && $0.to == to }), direct.rate > 0 {
            return (direct.rate, 1)
        }
        if let reverse = pinned.first(where: { $0.from == to && $0.to == from }), reverse.rate > 0 {
            return (1, reverse.rate)
        }
        guard let fromRate = quote(for: from), let toRate = quote(for: to), fromRate > 0, toRate > 0 else {
            return nil
        }
        return (toRate, fromRate)
    }

    /// Converts one amount, rounding half away from zero.
    public func convert(_ money: Money, to currencyCode: String) throws -> Money {
        let target = currencyCode.uppercased()
        let exact = try exactMinorUnits(of: money, in: target)
        guard let value = exact.roundedHalfAwayFromZero.exactInt64 else { throw ExchangeRatesError.overflow }
        return Money(minorUnits: value, currencyCode: target)
    }

    private func quote(for code: String) -> Decimal? {
        code == baseCurrency ? 1 : rates[code]
    }

    /// The amount in the target currency's minor units, not yet rounded.
    private func exactMinorUnits(of money: Money, in target: String) throws -> Decimal {
        guard let rate = rateParts(from: money.currencyCode, to: target) else {
            throw ExchangeRatesError.missingRate(from: money.currencyCode, to: target)
        }
        let shift = Currency.minorUnitExponent(for: target) - money.exponent
        return Decimal(money.minorUnits) * rate.multiplier * Decimal(sign: .plus, exponent: shift, significand: 1) / rate.divisor
    }
}

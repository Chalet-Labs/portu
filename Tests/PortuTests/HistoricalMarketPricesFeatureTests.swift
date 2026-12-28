import Foundation
@testable import Portu
import PortuCore
import Testing

/// The USD half of the valuation inputs: which stored rows reach it. The close and fraction rules
/// are Core's.
struct HistoricalMarketPricesFeatureTests {
    /// 2025-10-06 12:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_759_752_000)

    private static func day(_ offset: Int) -> Date {
        HistoricalPriceCalendar.utcStartOfDay(for: now).addingTimeInterval(TimeInterval(offset) * 86400)
    }

    private static func point(
        _ priceID: String,
        _ price: Decimal,
        day offset: Int,
        currency: FiatCurrency = .usd) -> HistoricalPricePoint {
        HistoricalPricePoint(coinGeckoId: priceID, day: day(offset), currency: currency, price: price)
    }

    /// A same-day CHF row priced above the USD one: a leaked CHF row would win the close.
    private static var mixedCurrencyPoints: [HistoricalPricePoint] {
        [
            point("bitcoin", 50000, day: 0),
            point("bitcoin", 70000, day: 0, currency: .chf),
            point("ethereum", 1000, day: -1),
            point("ethereum", 2000, day: -1, currency: .chf),
            point("ethereum", 1100, day: 0),
            point("chf-only", 10, day: 0, currency: .chf),
            point("old", 5, day: -3)
        ]
    }

    private static func expectUSDOnly(_ prices: HistoricalMarketPrices) throws {
        #expect(prices.closesUSD["bitcoin"] == HistoricalClose(day: day(0), price: 50000))
        #expect(prices.closesUSD["ethereum"] == HistoricalClose(day: day(0), price: 1100))
        #expect(prices.closesUSD["chf-only"] == nil)
        #expect(prices.closesUSD["old"] == nil)
        let tenPercent = try #require(Decimal(string: "0.1"))
        #expect(prices.changes24h == ["ethereum": tenPercent])
    }

    @Test func `entry point publishes usd closes with their day and drops non usd rows`() throws {
        let prices = HistoricalMarketPricesFeature.prices(
            from: Self.mixedCurrencyPoints,
            isBackfillEnabled: true,
            now: Self.now)

        try Self.expectUSDOnly(prices)
    }

    @Test func `entry point publishes the consecutive day usd fraction`() {
        let prices = HistoricalMarketPricesFeature.prices(
            from: [
                Self.point("ethereum", 1000, day: -1),
                Self.point("ethereum", 2000, day: -1, currency: .chf),
                Self.point("ethereum", 1100, day: 0),
                Self.point("bitcoin", 50000, day: -2),
                Self.point("bitcoin", 60000, day: 0)
            ],
            isBackfillEnabled: true,
            now: Self.now)

        #expect(prices.changes24h["ethereum"] == Decimal(string: "0.1"))
        #expect(prices.changes24h["bitcoin"] == nil)
    }

    @Test func `entry point is empty when historical backfill is disabled`() {
        let prices = HistoricalMarketPricesFeature.prices(
            from: Self.mixedCurrencyPoints,
            isBackfillEnabled: false,
            now: Self.now)

        #expect(prices == .empty)
    }

    @Test func `rows stored without a currency count as usd`() {
        let legacy = Self.point("ethereum", 1100, day: 0)
        legacy.currency = nil

        let prices = HistoricalMarketPricesFeature.prices(from: [legacy], isBackfillEnabled: true, now: Self.now)

        #expect(prices.closesUSD["ethereum"]?.price == 1100)
    }
}

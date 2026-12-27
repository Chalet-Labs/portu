import Foundation
@testable import Portu
import PortuCore
import SwiftData
import Testing

/// The closes a Performance load values eligibility with (#124, spec F1). One holding synced at $0.50
/// is dust at its sync value and visible at a $2 close, so the bottom panel lists its category only
/// when the load read that close.
@MainActor
struct PerformanceClosesTests {
    private typealias Fixture = PortfolioValuationFixture

    private static let coin = "coin"

    /// The holding, synced five days ago, with a recorded value on each of the days since.
    private static func makeContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory().makeInMemory()
        let context = container.mainContext
        let asset = Asset(id: Fixture.uuid(1), symbol: "COIN", name: "Coin", coinGeckoId: coin, category: .other)
        let account = Account(id: Fixture.uuid(2), name: "Wallet", kind: .wallet, dataSource: .manual)
        account.positions = [
            Position(
                positionType: .idle,
                tokens: [PositionToken(role: .balance, amount: 1, usdValue: Fixture.decimal("0.5"), asset: asset)],
                account: account,
                syncedAt: Fixture.noon(-5))
        ]
        context.insert(account)
        for day in -4 ... 1 {
            context.insert(AssetSnapshot(
                syncBatchId: UUID(), timestamp: Fixture.noon(day), accountId: account.id, assetId: asset.id,
                symbol: "COIN", category: .other, amount: 1, usdValue: Fixture.decimal("0.5")))
        }
        try context.save()
        return container
    }

    /// Saved from a context of its own, as the backfill writes them.
    private static func saveClose(day: Int, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.insert(HistoricalPricePoint(coinGeckoId: coin, day: Fixture.day(day), usdPrice: 2))
        try context.save()
    }

    private static func isVisible(
        _ fetcher: PerformanceDataFetcher,
        from startDate: Date = Fixture.day(-4),
        asOf: Date = Fixture.noon(0),
        backfill: Bool = true) async throws -> Bool {
        let snapshot = try await fetcher.load(PerformanceDataRequest(
            startDate: startDate,
            asOf: asOf,
            historicalBackfillEnabled: backfill))
        return !snapshot.bottomPanel.categoryChanges.isEmpty
    }

    /// Production keeps one fetcher for the app's life, so its second load has to see the new row.
    @Test func `a load sees a close another context saved just before it`() async throws {
        let container = try Self.makeContainer()
        let fetcher = await PerformanceDataClient.makeFetcher(modelContainer: container)
        #expect(try await !Self.isVisible(fetcher), "at its sync value the holding is dust")

        try Self.saveClose(day: 0, in: container)

        #expect(try await Self.isVisible(fetcher))
    }

    /// The window starts two UTC days before the request's own time, not before the clock's.
    @Test func `the request's time decides which closes count`() async throws {
        let container = try Self.makeContainer()
        try Self.saveClose(day: 0, in: container)
        let fetcher = await PerformanceDataClient.makeFetcher(modelContainer: container)

        #expect(try await Self.isVisible(fetcher, asOf: Fixture.noon(2)), "the window's first day")
        #expect(try await !Self.isVisible(fetcher, asOf: Fixture.noon(3)), "a day before the window")
    }

    /// On January 1 the year-to-date range starts today, two days after the window does.
    @Test func `a close from before the chart range still counts`() async throws {
        let container = try Self.makeContainer()
        try Self.saveClose(day: 0, in: container)
        let fetcher = await PerformanceDataClient.makeFetcher(modelContainer: container)

        #expect(try await Self.isVisible(fetcher, from: Fixture.day(1), asOf: Fixture.noon(1)))
    }

    @Test func `with backfill off no close is read`() async throws {
        let container = try Self.makeContainer()
        try Self.saveClose(day: 0, in: container)
        let fetcher = await PerformanceDataClient.makeFetcher(modelContainer: container)

        #expect(try await Self.isVisible(fetcher), "the close is in the window")
        #expect(try await !Self.isVisible(fetcher, backfill: false))
    }
}

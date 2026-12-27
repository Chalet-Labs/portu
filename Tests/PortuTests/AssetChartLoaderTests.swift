import Foundation
@testable import Portu
import PortuCore
import SwiftData
import Testing

/// Asset Detail's chart load (#124, spec D2) and what of it a request shows (spec D3).
///
/// The load runs at day 0, 15:00 UTC, over one week, so the range starts inside a day.
///
/// | When | Snapshots of the asset | |
/// |---|---|---|
/// | a minute before the start | account 2: 7 | before the range |
/// | the start | account 1: 100 | |
/// | day −3, 12:00 | account 1: 200, account 2: 40 | account 1's is superseded |
/// | day −3, 12:10 | account 1: 260, 40 borrowed | |
/// | an hour before the load | account 1: 300 | |
@MainActor
struct AssetChartLoaderTests {
    private typealias Fixture = PortfolioValuationFixture

    private static let asset = Fixture.uuid(1)
    private static let now = Fixture.day(0).addingTimeInterval(15 * 3600)
    private static let start = ChartTimeRange.oneWeek.startDate(at: now)
    private static let startDay = HistoricalPriceCalendar.utcStartOfDay(for: start)
    private static let liveRate = Fixture.decimal("0.5")

    /// One rate per day around the range. Day 0 has one too, which the live rate replaces.
    private static let eurRates: [Date: Decimal] = [
        startDay.addingTimeInterval(-86400): Fixture.decimal("0.6"),
        startDay: Fixture.decimal("0.7"),
        Fixture.day(-4): Fixture.decimal("0.8"),
        Fixture.day(-3): Fixture.decimal("0.9"),
        Fixture.day(-2): Fixture.decimal("0.95"),
        Fixture.day(0): Fixture.decimal("0.1")
    ]

    private static let entries: [SnapshotEntry] = [
        entry(at: start.addingTimeInterval(-60), account: 2, usd: 7),
        entry(at: start, account: 1, usd: 100),
        entry(at: Fixture.noon(-3), account: 1, usd: 200),
        entry(at: Fixture.noon(-3), account: 2, usd: 40),
        entry(at: Fixture.noon(-3).addingTimeInterval(600), account: 1, usd: 260, borrowed: 40),
        entry(at: now.addingTimeInterval(-3600), account: 1, usd: 300)
    ]

    /// Amounts are a tenth of the money, so the two series cannot be mixed up unnoticed.
    private static func entry(
        at timestamp: Date,
        account: Int,
        asset: UUID = Self.asset,
        usd: Decimal,
        borrowed: Decimal = 0) -> SnapshotEntry {
        SnapshotEntry(
            accountId: Fixture.uuid(100 + account),
            assetId: asset,
            timestamp: timestamp,
            grossUSD: usd,
            borrowUSD: borrowed,
            grossAmount: usd / 10,
            borrowAmount: borrowed / 10)
    }

    private static func insert(_ entry: SnapshotEntry, into context: ModelContext) {
        context.insert(AssetSnapshot(
            syncBatchId: UUID(),
            timestamp: entry.timestamp,
            accountId: entry.accountId,
            assetId: entry.assetId,
            symbol: "ETH",
            category: .major,
            amount: entry.grossAmount,
            usdValue: entry.grossUSD,
            borrowAmount: entry.borrowAmount,
            borrowUsdValue: entry.borrowUSD))
    }

    /// The price rows of the asset's ID. Day −3 has a EUR row of its own; day −2 was fetched twice.
    private static func priceRows() -> [HistoricalPricePoint] {
        [
            HistoricalPricePoint(coinGeckoId: "ethereum", day: startDay.addingTimeInterval(-86400), usdPrice: 10),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: startDay, usdPrice: 1000),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(-3), usdPrice: 2000),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(-3), currency: .eur, price: 1700),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(-2), usdPrice: 2200, fetchedAt: Fixture.noon(-1)),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(-2), usdPrice: 2100, fetchedAt: Fixture.noon(-2)),
            HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(0), usdPrice: 3000)
        ]
    }

    private static func makeContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory().makeInMemory()
        let context = container.mainContext
        // Plus what must stay out: another asset's snapshot, and another ID's price on a day of its own.
        for snapshot in entries + [entry(at: Fixture.noon(-3), account: 3, asset: Fixture.uuid(2), usd: 9999)] {
            insert(snapshot, into: context)
        }
        for row in priceRows() + [HistoricalPricePoint(coinGeckoId: "bitcoin", day: Fixture.day(-1), usdPrice: 99999)] {
            context.insert(row)
        }
        for (day, rate) in eurRates {
            context.insert(CurrencyConversionRatePoint(baseCurrency: .usd, quoteCurrency: .eur, day: day, rate: rate))
            context.insert(CurrencyConversionRatePoint(baseCurrency: .usd, quoteCurrency: .chf, day: day, rate: 7))
        }
        try context.save()
        return container
    }

    private static func request(
        currency: FiatCurrency = .usd,
        priceID: String? = "ethereum",
        isBackfillEnabled: Bool = true) -> AssetChartRequest {
        AssetChartRequest(
            assetID: asset,
            priceID: priceID,
            range: .oneWeek,
            currency: currency,
            usdToDisplayRate: currency == .usd ? 1 : liveRate,
            isBackfillEnabled: isBackfillEnabled)
    }

    private static func load(_ request: AssetChartRequest) async throws -> AssetChartData {
        let fetcher = try await PerformanceDataClient.makeFetcher(modelContainer: makeContainer())
        return try await fetcher.loadAssetChart(request, now: now)
    }

    // MARK: - D2: content

    @Test(arguments: [FiatCurrency.usd, .eur])
    func `each series equals the chart functions over the asset's rows in the range`(currency: FiatCurrency) async throws {
        let request = Self.request(currency: currency)
        let conversion = CurrencyConversionContext(
            displayCurrency: currency,
            currentUSDToDisplayRate: request.usdToDisplayRate,
            historicalUSDToDisplayRatesByDay: Self.eurRates)
        let amounts = AssetDetailFeature.aggregateSnapshots(
            entries: Self.entries.filter { $0.timestamp >= Self.start })

        let loaded = try await Self.load(request)

        #expect(loaded.amounts == amounts)
        #expect(loaded.values == AssetDetailFeature.convertedValueChartPoints(
            amounts, conversionContext: conversion, today: Self.now))
        #expect(loaded.prices == AssetDetailFeature.historicalPricePoints(
            Self.priceRows(),
            startDate: Self.start,
            displayCurrency: currency,
            conversionContext: conversion,
            isHistoricalBackfillEnabled: true,
            today: Self.now))
    }

    /// The row a minute before the start falls on the first day, so counted by day it would add 7.
    @Test func `the range starts at an instant for value and amount and at its UTC day for the price`() async throws {
        let loaded = try await Self.load(Self.request())

        #expect(loaded.amounts.map(\.grossUSD) == [100, 300, 300])
        #expect(loaded.amounts.map(\.borrowUSD) == [0, 40, 0])
        #expect(loaded.amounts.map(\.grossAmount) == [10, 30, 30])
        #expect(loaded.values == loaded.amounts, "USD is not converted")
        #expect(loaded.prices.map(\.day) == [Self.startDay, Fixture.day(-3), Fixture.day(-2), Fixture.day(0)])
        #expect(loaded.prices.map(\.price) == [1000, 2000, 2200, 3000])
    }

    /// 1000 × 0.7 on the start day, whose rate row is older than the start; EUR's own 1700;
    /// 2200 × 0.95; and 3000 at the live rate on the load's own day, whatever today is.
    @Test func `prices take the currency's own row, else the day's rate, else the live one today`() async throws {
        let loaded = try await Self.load(Self.request(currency: .eur))

        #expect(loaded.prices.map(\.price) == [700, 1700, 2090, 1500])
    }

    /// In a time zone east of UTC the range's first local day starts on the UTC day before the
    /// start's, in one west of it on the same day. Either way its own rate converts it.
    @Test func `the range's first local day converts at its own rate`() async throws {
        let loaded = try await Self.load(Self.request(currency: .eur))
        let first = try #require(loaded.values.first)
        let rate = try #require(Self.eurRates[HistoricalPriceCalendar.utcStartOfDay(for: first.date)])

        #expect(first.grossUSD == 100 * rate)
        #expect(first.grossAmount == 10)
    }

    @Test func `the price ID is matched in its stored form`() async throws {
        let loaded = try await Self.load(Self.request(priceID: " Ethereum "))

        #expect(loaded.prices.map(\.price) == [1000, 2000, 2200, 3000])
    }

    @Test(arguments: [
        ("ethereum", false),
        (nil, true),
        (" ", true)
    ] as [(String?, Bool)])
    func `with backfill off or no price ID only value and amount are loaded`(priceID: String?, isBackfillEnabled: Bool) async throws {
        let loaded = try await Self.load(Self.request(priceID: priceID, isBackfillEnabled: isBackfillEnabled))

        #expect(loaded.prices.isEmpty)
        #expect(loaded.values.map(\.grossUSD) == [100, 300, 300])
        #expect(loaded.amounts.map(\.grossAmount) == [10, 30, 30])
    }

    // MARK: - The client

    /// The app keeps one background context, so a reload must see what others saved since.
    @Test func `the live client sees rows saved and changed since its last load`() async throws {
        let container = try Self.makeContainer()
        let client = PerformanceDataClient.live(modelContainer: container)
        let before = try await client.loadAssetChart(Self.request(), Self.now)

        let context = container.mainContext
        Self.insert(Self.entry(at: Fixture.noon(-5), account: 1, usd: 150), into: context)
        let today = Fixture.day(0)
        let todayRows = FetchDescriptor<HistoricalPricePoint>(predicate: #Predicate { $0.day == today })
        let latest = try #require(context.fetch(todayRows).first)
        latest.price = 3300
        try context.save()
        let after = try await client.loadAssetChart(Self.request(), Self.now)

        #expect(before.amounts.map(\.grossUSD) == [100, 300, 300])
        #expect(before.prices.last?.price == 3000)
        #expect(after.amounts.map(\.grossUSD) == [100, 150, 300, 300])
        #expect(after.prices.last?.price == 3300)
    }

    @Test func `the default live client reports a missing container for the chart too`() async {
        let missing = PerformanceDataClientError(message: "PerformanceDataClient.liveValue must be overridden at Store creation")
        await #expect(throws: missing) {
            _ = try await PerformanceDataClient.liveValue.loadAssetChart(Self.request(), Self.now)
        }
    }

    // MARK: - D3: which saves reload

    @Test func `the reload list is what the loader fetches and the snapshot a sync saves after pruning`() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repoRoot.appending(path: "Sources/Portu/Features/AssetDetail/AssetChartLoader.swift"),
            encoding: .utf8)
        let descriptors = source.matches(of: /FetchDescriptor<\s*(\w+)\s*>/)
        let predicates = source.matches(of: /#Predicate<\s*(\w+)\s*>/)
        let fetched = Set((descriptors + predicates).map { String($0.output.1) })

        #expect(!fetched.isEmpty)
        #expect(fetched.union(["PortfolioSnapshot"]) == PerformanceDataFetcher.assetChartEntityNames)
        #expect(PerformanceDataFetcher.assetChartEntityNames.isSubset(of: PerformanceDataFetcher.readEntityNames))
    }

    // MARK: - D3: what a request shows

    @Test func `a series is shown only for what it was loaded for`() {
        let loaded = Self.request()
        let point = ChartDataPoint(date: Fixture.day(-1), grossUSD: 100, borrowUSD: 0, grossAmount: 1, borrowAmount: 0)
        let converted = ChartDataPoint(date: Fixture.day(-1), grossUSD: 90, borrowUSD: 0, grossAmount: 1, borrowAmount: 0)
        let data = AssetChartData(
            prices: [HistoricalAssetPricePoint(day: Fixture.day(-1), price: 1000)],
            values: [converted],
            amounts: [point])
        let chart = AssetChart(request: loaded, data: data)
        func changed(_ change: (inout AssetChartRequest) -> Void) -> AssetChartRequest {
            var request = loaded
            change(&request)
            return request
        }
        let table: [(what: String, shown: AssetChartRequest, price: Bool, snapshots: Bool)] = [
            ("the same request", loaded, true, true),
            ("the same price ID, spelled differently", changed { $0.priceID = " Ethereum " }, true, true),
            ("another rate", changed { $0.usdToDisplayRate = 2 }, true, true),
            ("another backfill flag", changed { $0.isBackfillEnabled = false }, true, true),
            ("another price ID", changed { $0.priceID = "bitcoin" }, false, true),
            ("no price ID", changed { $0.priceID = nil }, false, true),
            ("another asset", changed { $0.assetID = Fixture.uuid(2) }, false, false),
            ("another range", changed { $0.range = .oneYear }, false, false),
            ("another currency", changed { $0.currency = .eur }, false, false)
        ]

        let loadedWithoutBackfill = AssetChart(request: Self.request(isBackfillEnabled: false), data: .empty)
        #expect(loadedWithoutBackfill.prices(for: loaded) == nil, "backfill was off, so no price was read")

        for row in table {
            #expect(chart.prices(for: row.shown) == (row.price ? data.prices : nil), "\(row.what)")
            #expect(chart.values(for: row.shown) == (row.snapshots ? data.values : nil), "\(row.what)")
            #expect(chart.amounts(for: row.shown) == (row.snapshots ? data.amounts : nil), "\(row.what)")
        }
    }
}

import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import Testing

/// The Value Change series a load returns (#124, spec F3).
///
/// Recorded totals in USD; the selected account holds half of each. The range starts on day 0 at
/// 06:00.
///
/// | When | Total | |
/// |---|---|---|
/// | day −1, 12:00 | 500 | before the range: the account's first fresh row, which the value chart probes |
/// | day 0, 03:00 | 900 | the start day, before the start time |
/// | day 1, 08:00 | 1050 | superseded the same day |
/// | day 1, 12:00 | 1000 | |
/// | day 2, 12:00 | 1100 | |
/// | day 3, 12:00 | 700 | unreliable: partial, and not fresh for the account |
/// | day 4, 12:00 | 1200 | |
/// | day 5, 12:00 | 1300 | |
@MainActor
struct PerformanceValueChangeLoadTests {
    private typealias Fixture = PortfolioValuationFixture

    private static let account = Fixture.uuid(1)
    private static let startDate = Fixture.day(0).addingTimeInterval(6 * 3600)

    private static func makeContainer() throws -> ModelContainer {
        let container = try ModelContainerFactory().makeInMemory()
        let context = container.mainContext
        let totals: [(timestamp: Date, value: Decimal, isReliable: Bool)] = [
            (Fixture.noon(-1), 500, true),
            (Fixture.day(0).addingTimeInterval(3 * 3600), 900, true),
            (Fixture.day(1).addingTimeInterval(8 * 3600), 1050, true),
            (Fixture.noon(1), 1000, true),
            (Fixture.noon(2), 1100, true),
            (Fixture.noon(3), 700, false),
            (Fixture.noon(4), 1200, true),
            (Fixture.noon(5), 1300, true)
        ]
        for total in totals {
            let batch = UUID()
            context.insert(PortfolioSnapshot(
                syncBatchId: batch, timestamp: total.timestamp, totalValue: total.value,
                idleValue: total.value, deployedValue: 0, debtValue: 0, isPartial: !total.isReliable))
            context.insert(AccountSnapshot(
                syncBatchId: batch, timestamp: total.timestamp, accountId: account,
                totalValue: total.value / 2, isFresh: total.isReliable))
            // Another account's rows, a little later each day: taken in by mistake, they would win.
            context.insert(AccountSnapshot(
                syncBatchId: batch, timestamp: total.timestamp.addingTimeInterval(60), accountId: Fixture.uuid(2),
                totalValue: total.value * 3, isFresh: true))
        }
        let rates: [(day: Int, currency: FiatCurrency, rate: Decimal)] = [
            (1, .eur, Fixture.decimal("0.9")),
            (2, .eur, Fixture.decimal("0.8")),
            (2, .chf, Fixture.decimal("0.1"))
        ]
        for rate in rates {
            context.insert(CurrencyConversionRatePoint(
                baseCurrency: .usd, quoteCurrency: rate.currency, day: Fixture.day(rate.day), rate: rate.rate))
        }
        try context.save()
        return container
    }

    private static func load(_ request: PerformanceDataRequest) async throws -> PerformanceValueChangeData? {
        let fetcher = try await PerformanceDataClient.makeFetcher(modelContainer: makeContainer())
        return try await fetcher.load(request).valueChange
    }

    private static func bar(day: Int, change: Decimal, cumulative: Decimal) -> ValueChangeBar {
        ValueChangeBar(id: Fixture.noon(day), date: Fixture.noon(day), change: change, cumulative: cumulative)
    }

    /// Day 1 is the baseline and gets no bar, so nothing from before the start time took part. Day 3
    /// drops its own bar and day 4's.
    @Test(arguments: [false, true])
    func `the series follows the last reliable total of each day in the range`(ofOneAccount: Bool) async throws {
        let accountId = ofOneAccount ? Self.account : nil
        let step: Decimal = ofOneAccount ? 50 : 100
        let loaded = try await Self.load(PerformanceDataRequest(
            accountId: accountId,
            startDate: Self.startDate,
            range: .threeMonths,
            chartMode: .valueChange))

        #expect(loaded == PerformanceValueChangeData(
            accountId: accountId,
            range: .threeMonths,
            displayCurrency: .usd,
            series: ValueChangeSeries(
                bars: [
                    Self.bar(day: 2, change: step, cumulative: step),
                    Self.bar(day: 5, change: step, cumulative: step * 2)
                ],
                hasSkippedTransitions: true)))
    }

    /// Days 1 and 2 take their own EUR rate: 1000 × 0.9 and 1100 × 0.8. Days 4 and 5 have none and
    /// take the live 0.5: 600 and 650.
    @Test func `another currency converts each day at its own rate, else at the live one`() async throws {
        let loaded = try await Self.load(PerformanceDataRequest(
            startDate: Self.startDate,
            chartMode: .valueChange,
            displayCurrency: .eur,
            currentUSDToDisplayRate: Fixture.decimal("0.5")))

        #expect(loaded?.displayCurrency == .eur)
        #expect(loaded?.series.bars == [
            Self.bar(day: 2, change: -20, cumulative: -20),
            Self.bar(day: 5, change: 50, cumulative: 30)
        ])
    }

    @Test(arguments: [PerformanceChartMode.value, .assets, .pnl])
    func `the other modes load no series`(mode: PerformanceChartMode) async throws {
        let loaded = try await Self.load(PerformanceDataRequest(startDate: Self.startDate, chartMode: mode))

        #expect(loaded == nil)
    }

    // MARK: - What the page shows

    private static let series = ValueChangeSeries(
        bars: [bar(day: 2, change: 100, cumulative: 100)],
        hasSkippedTransitions: false)

    private static func loaded(for accountId: UUID?) -> PerformanceValueChangeData {
        PerformanceValueChangeData(accountId: accountId, range: .oneMonth, displayCurrency: .usd, series: series)
    }

    private static func state(selecting accountId: UUID?, showing valueChange: PerformanceValueChangeData?) -> PerformanceFeature.State {
        var state = PerformanceFeature.State()
        state.selectedAccountId = accountId
        state.chartMode = .valueChange
        state.valueChange = valueChange
        return state
    }

    @Test func `a series is shown only for the account, range and currency it was loaded for`() {
        let shown = Self.state(selecting: Self.account, showing: Self.loaded(for: Self.account))
        #expect(shown.valueChangeSeries(in: .usd) == Self.series)

        #expect(shown.valueChangeSeries(in: .eur) == nil, "another currency")
        var otherRange = shown
        otherRange.selectedRange = .oneWeek
        #expect(otherRange.valueChangeSeries(in: .usd) == nil, "another range")
        var allAccounts = shown
        allAccounts.selectedAccountId = nil
        #expect(allAccounts.valueChangeSeries(in: .usd) == nil, "all accounts")
        var otherAccount = shown
        otherAccount.selectedAccountId = Fixture.uuid(2)
        #expect(otherAccount.valueChangeSeries(in: .usd) == nil, "another account")
    }

    @Test func `a failed reload keeps the series of the same account and shows it for no other`() async {
        let store = TestStore(initialState: Self.state(selecting: Self.account, showing: Self.loaded(for: Self.account))) {
            PerformanceFeature()
        } withDependencies: {
            $0.performanceData.load = { _ in throw PerformanceDataClientError(message: "Store unavailable") }
        }
        store.exhaustivity = .off

        await store.send(.dataRequested(PerformanceDataRequest(
            accountId: Self.account, startDate: Self.startDate, chartMode: .valueChange)))
        await store.receive(\.dataResponse)
        #expect(store.state.dataLoadError == "Store unavailable")
        #expect(store.state.valueChangeSeries(in: .usd) == Self.series)

        await store.send(.accountSelected(Fixture.uuid(2)))
        await store.send(.dataRequested(PerformanceDataRequest(
            accountId: Fixture.uuid(2), startDate: Self.startDate, chartMode: .valueChange)))
        await store.receive(\.dataResponse)
        #expect(store.state.valueChangeSeries(in: .usd) == nil)
    }

    /// The account changes while its load runs, and the result lands before the page asks for the
    /// next one.
    @Test func `a late result is not shown for the account selected meanwhile`() async {
        let store = TestStore(initialState: Self.state(selecting: Self.account, showing: nil)) {
            PerformanceFeature()
        } withDependencies: {
            $0.performanceData.load = { _ in try await Task.never() }
        }
        store.exhaustivity = .off
        await store.send(.dataRequested(PerformanceDataRequest(
            accountId: Self.account, startDate: Self.startDate, chartMode: .valueChange)))
        let requestID = store.state.activeDataRequestID ?? ""
        await store.send(.accountSelected(Fixture.uuid(2)))

        await store.send(.dataResponse(requestID, .success(PerformanceDataSnapshot(valueChange: Self.loaded(for: Self.account)))))
        #expect(store.state.valueChangeSeries(in: .usd) == nil)

        await store.send(.accountSelected(Self.account))
        #expect(store.state.valueChangeSeries(in: .usd) == Self.series, "back on the account it was loaded for")
        await store.skipInFlightEffects(strict: false)
    }
}

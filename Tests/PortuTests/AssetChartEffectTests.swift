import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import Testing

private func isOnMainThread() -> Bool {
    Thread.isMainThread
}

/// When Asset Detail's chart loads, and what it keeps meanwhile (#124, spec D3). The stores are
/// exhaustive: a load that should not have run fails its test.
@MainActor
struct AssetChartEffectTests {
    private typealias Fixture = PortfolioValuationFixture

    nonisolated private static let first = AssetChartRequest(
        assetID: Fixture.uuid(1),
        priceID: "ethereum",
        range: .oneMonth,
        currency: .usd,
        usdToDisplayRate: 1,
        isBackfillEnabled: true)

    nonisolated private static let second: AssetChartRequest = {
        var request = first
        request.range = .oneYear
        return request
    }()

    /// The chart a load of `request` gives in these tests; its price tells the ranges apart.
    nonisolated private static func chart(_ request: AssetChartRequest) -> AssetChart {
        AssetChart(request: request, data: data(request))
    }

    nonisolated private static func data(_ request: AssetChartRequest) -> AssetChartData {
        AssetChartData(
            prices: [HistoricalAssetPricePoint(day: Fixture.day(-1), price: request.range == .oneMonth ? 1000 : 2000)],
            values: [],
            amounts: [])
    }

    private func makeStore(
        initialState: AssetDetailFeature.State = AssetDetailFeature.State(),
        clock: TestClock<Duration> = TestClock(),
        saves: AsyncStream<ModelSaveEvent> = AsyncStream { $0.finish() },
        load: @escaping @Sendable (AssetChartRequest, Date) async throws -> AssetChartData = { request, _ in
            Self.data(request)
        }) -> TestStoreOf<AssetDetailFeature> {
        TestStore(initialState: initialState) {
            AssetDetailFeature()
        } withDependencies: {
            $0.continuousClock = clock
            $0.currentDate.now = { Fixture.noon(0) }
            $0.modelSave.saves = { saves }
            $0.performanceData.loadAssetChart = load
        }
    }

    /// Shows the chart and takes its first load.
    private func show(_ request: AssetChartRequest, in store: TestStoreOf<AssetDetailFeature>) async -> TestStoreTask {
        let task = await store.send(.chartShown(request)) {
            $0.chartRequest = request
        }
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded) {
            $0.chart = Self.chart(request)
        }
        return task
    }

    // MARK: - The first load

    @Test func `the save subscription exists before the first load, which runs at the current date`() async {
        let events = SendableArray<String>()
        let dates = SendableArray<Date>()
        let store = makeStore { request, now in
            events.append("load")
            dates.append(now)
            return Self.data(request)
        }
        store.dependencies.modelSave.saves = {
            events.append("subscribe")
            return AsyncStream { $0.finish() }
        }

        _ = await show(Self.first, in: store)
        await store.finish()

        #expect(events.values == ["subscribe", "load"])
        #expect(dates.values == [Fixture.noon(0)])
    }

    /// A `@ModelActor` runs on its caller's thread, so what matters is where the effect calls it from.
    /// A real store: a test store runs every effect on the main thread.
    @Test func `the effect loads off the main thread`() async {
        let onMain = SendableArray<Bool>()
        let store = StoreOf<AssetDetailFeature>(initialState: AssetDetailFeature.State()) {
            AssetDetailFeature()
        } withDependencies: {
            $0.continuousClock = TestClock()
            $0.currentDate.now = { Fixture.noon(0) }
            $0.performanceData.loadAssetChart = { request, _ in
                onMain.append(isOnMainThread())
                return Self.data(request)
            }
        }

        await store.send(.chartShown(Self.first)).finish()

        #expect(onMain.values == [false])
    }

    // MARK: - Saves

    /// `PortfolioSnapshot` is not read: it is the save that follows a sync's pruning.
    @Test(arguments: [
        .entities(["AssetSnapshot"]),
        .entities(["HistoricalPricePoint"]),
        .entities(["CurrencyConversionRatePoint"]),
        .entities(["PortfolioSnapshot"]),
        .all
    ] as [ModelSaveEvent])
    func `a save the chart depends on reloads it after the debounce`(event: ModelSaveEvent) async {
        let clock = TestClock()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let store = makeStore(clock: clock, saves: saves)
        let task = await show(Self.first, in: store)

        feed.yield(event)
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .milliseconds(300))
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded)

        await task.cancel()
        await store.finish()
    }

    @Test func `a save of anything else does not reload`() async {
        let clock = TestClock()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let store = makeStore(clock: clock, saves: saves)
        let task = await show(Self.first, in: store)

        feed.yield(.entities(["Position", "AccountSnapshot"]))
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .seconds(1))

        await task.cancel()
        await store.finish()
    }

    @Test func `a burst of saves reloads once, after the last one`() async {
        let clock = TestClock()
        let loads = SendableArray<AssetChartRequest>()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let store = makeStore(clock: clock, saves: saves) { request, _ in
            loads.append(request)
            return Self.data(request)
        }
        let task = await show(Self.first, in: store)

        feed.yield(.entities(["AssetSnapshot"]))
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .milliseconds(299))
        feed.yield(.entities(["PortfolioSnapshot"]))
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .milliseconds(299))
        #expect(loads.values.count == 1)
        await clock.advance(by: .milliseconds(1))
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded)
        await clock.advance(by: .seconds(1))
        #expect(loads.values.count == 2)

        await task.cancel()
        await store.finish()
    }

    // MARK: - The latest request wins

    @Test func `a new request cancels the previous load`() async {
        let clock = TestClock()
        let store = makeStore(clock: clock) { request, _ in
            if request == Self.first {
                try await clock.sleep(for: .seconds(60))
            }
            return Self.data(request)
        }
        await store.send(.chartShown(Self.first)) {
            $0.chartRequest = Self.first
        }
        await store.receive(\.chartLoadRequested)

        _ = await show(Self.second, in: store)
        await clock.advance(by: .seconds(60))

        await store.finish()
        #expect(store.state.chart == Self.chart(Self.second))
    }

    /// The old request's reload is still waiting when the new one shows. It loads the new request, so
    /// the old chart can't come back. The old subscription is gone.
    @Test func `a reload pending from the previous request loads the shown one`() async {
        let clock = TestClock()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let (laterSaves, laterFeed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let store = makeStore(clock: clock, saves: saves)
        _ = await show(Self.first, in: store)
        feed.yield(.entities(["AssetSnapshot"]))
        await store.receive(\.chartSaveObserved)

        store.dependencies.modelSave.saves = { laterSaves }
        let task = await show(Self.second, in: store)
        feed.yield(.entities(["AssetSnapshot"]))
        await clock.advance(by: .seconds(1))
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded, Self.chart(Self.second))

        laterFeed.yield(.entities(["AssetSnapshot"]))
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .milliseconds(300))
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded)

        await task.cancel()
        await store.finish()
    }

    /// The view only cancels the task that sent `chartShown`. Here the subscription, a load and a
    /// pending reload, each started by a different action, are all alive when it does.
    @Test func `leaving the page cancels the load, a pending reload and the subscription`() async {
        let clock = TestClock()
        let loads = SendableArray<AssetChartRequest>()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        let store = makeStore(clock: clock, saves: saves) { request, _ in
            loads.append(request)
            try await clock.sleep(for: .seconds(60))
            return Self.data(request)
        }
        let task = await store.send(.chartShown(Self.first)) {
            $0.chartRequest = Self.first
        }
        await store.receive(\.chartLoadRequested)
        feed.yield(.entities(["AssetSnapshot"]))
        await store.receive(\.chartSaveObserved)

        await task.cancel()
        feed.yield(.entities(["AssetSnapshot"]))
        await clock.advance(by: .seconds(60))

        await store.finish()
        #expect(loads.values.count == 1)
        #expect(store.state.chart == nil)
    }

    // MARK: - Failure

    @Test func `a failed load keeps the chart and says why until a load lands`() async {
        let clock = TestClock()
        let loads = SendableArray<AssetChartRequest>()
        let (saves, feed) = AsyncStream.makeStream(of: ModelSaveEvent.self)
        var initialState = AssetDetailFeature.State()
        initialState.chart = Self.chart(Self.second)
        let store = makeStore(initialState: initialState, clock: clock, saves: saves) { request, _ in
            loads.append(request)
            guard loads.values.count > 1 else {
                throw PerformanceDataClientError(message: "Store unavailable")
            }
            return Self.data(request)
        }

        let task = await store.send(.chartShown(Self.first)) {
            $0.chartRequest = Self.first
        }
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoadFailed) {
            $0.chartFailure = AssetChartFailure(request: Self.first, message: "Store unavailable")
        }
        #expect(store.state.chart == Self.chart(Self.second))

        feed.yield(.entities(["AssetSnapshot"]))
        await store.receive(\.chartSaveObserved)
        await clock.advance(by: .milliseconds(300))
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded) {
            $0.chart = Self.chart(Self.first)
            $0.chartFailure = nil
        }

        await task.cancel()
        await store.finish()
    }

    @Test func `a new request clears the previous request's error`() async {
        var initialState = AssetDetailFeature.State()
        initialState.chartFailure = AssetChartFailure(request: Self.second, message: "Store unavailable")
        let store = makeStore(initialState: initialState)

        await store.send(.chartShown(Self.first)) {
            $0.chartRequest = Self.first
            $0.chartFailure = nil
        }
        await store.receive(\.chartLoadRequested)
        await store.receive(\.chartLoaded) {
            $0.chart = Self.chart(Self.first)
        }
        await store.finish()
    }

    // MARK: - Mode

    @Test func `a mode change loads nothing and keeps the chart`() async {
        let loads = SendableArray<AssetChartRequest>()
        let store = makeStore { request, _ in
            loads.append(request)
            return Self.data(request)
        }
        _ = await show(Self.first, in: store)

        await store.send(.chartModeChanged(.dollarValue)) {
            $0.chartMode = .dollarValue
        }
        await store.send(.chartModeChanged(.amount)) {
            $0.chartMode = .amount
        }

        await store.finish()
        #expect(loads.values.count == 1)
        #expect(store.state.chart == Self.chart(Self.first))
    }
}

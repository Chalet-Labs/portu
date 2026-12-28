import AppKit
import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Synchronization
import Testing

/// Hosts the real `PerformanceView` and records the loads it asks for. The view's task identity
/// can't be read from outside, so these tests watch what it causes: which changes reload the
/// data, and what a reload asks for.
@MainActor
struct PerformanceLoadIdentityTests {
    private typealias Fixture = PortfolioValuationFixture

    private static let accountID = Fixture.uuid(1)

    /// The fixture's portfolio with one Zerion wallet at `address`, or with no account.
    private static func projection(
        address: String?,
        isActive: Bool = true,
        dropping count: Int = 0,
        historical: HistoricalMarketPrices = .empty) -> PortfolioProjection {
        var projection = PortfolioProjection.fixture(dropping: count, historical: historical)
        projection.accounts = address.map { [account(address: $0, isActive: isActive)] } ?? []
        return projection
    }

    private static func account(address: String, isActive: Bool = true) -> PortfolioAccountEntry {
        PortfolioAccountEntry(
            name: "Wallet",
            kind: .wallet,
            exchangeType: nil,
            group: nil,
            lastSyncError: nil,
            analytics: PortfolioAnalyticsAccountInput(
                id: accountID,
                dataSource: .zerion,
                isActive: isActive,
                addresses: [PortfolioAnalyticsAddressInput(chain: nil, address: address)],
                implementations: []))
    }

    /// The wallet selected, with provider history available.
    private static func selectWallet(at address: String, in state: inout AppFeature.State) {
        state.portfolio.projection = projection(address: address)
        state.performance.selectedAccountId = accountID
        state.performance.analytics.isAvailable = true
    }

    private static let firstAddress = "0x1111111111111111111111111111111111111111"
    private static let secondAddress = "0x2222222222222222222222222222222222222222"

    // MARK: - Entering

    /// The first load waits for the save subscription, and its start is not a second reason to load.
    @Test(arguments: [false, true])
    func `each entry loads once`(observesSaves: Bool) async throws {
        let harness = try Harness(observesSaves: observesSaves)
        defer { harness.tearDown() }
        #expect(await harness.settles(atLoads: 1))

        harness.store.send(.sectionSelected(.overview))
        #expect(await harness.waitUntil { !harness.store.performance.isObservingSaves }, "Leaving the page ends its visit")
        harness.store.send(.sectionSelected(.performance))
        #expect(await harness.settles(atLoads: 2))
    }

    /// The Value Change series is tagged with the request's range, so it has to be the one the start
    /// date came from.
    @Test func `a load carries its range and its own time`() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        let earliest = Date.now
        #expect(await harness.settles(atLoads: 1))

        harness.store.send(.performance(.timeRangeChanged(.oneWeek)))
        #expect(await harness.settles(atLoads: 2))
        #expect(harness.requests.map(\.range) == [.oneMonth, .oneWeek])
        for request in harness.requests {
            #expect(request.startDate == request.range.startDate(at: request.asOf))
            #expect((earliest ... Date.now).contains(request.asOf))
        }
    }

    // MARK: - Prices

    @Test func `live price updates do not reload the data`() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        #expect(await harness.waitUntil { harness.requests.count == 1 }, "Showing the page loads once")

        harness.store.send(.pricesReceived(PriceUpdate(
            currency: .usd,
            prices: ["ethereum": 3200],
            changes24h: [:])))
        let reloaded = await harness.waitUntil(timeout: .milliseconds(600)) { harness.requests.count > 1 }
        #expect(!reloaded, "A price tick must not restart the load")

        // A real input still reloads, and the reload reads the prices of that moment.
        harness.store.send(.performance(.chartModeChanged(.assets)))
        #expect(await harness.waitUntil { harness.requests.count > 1 }, "A real input must still reload")
        #expect(harness.requests.map(\.chartMode) == [.value, .assets])
        #expect(harness.requests.last?.livePricesUSD == ["ethereum": 3200])
    }

    /// S10: the load carries the USD book as polled, whatever the display currency.
    @Test func `a load carries the live USD book unscaled by the display rate`() async throws {
        let harness = try Harness(usdToDisplayRate: 2)
        defer { harness.tearDown() }
        #expect(await harness.waitUntil { harness.requests.count == 1 }, "Showing the page loads once")

        harness.store.send(.pricesReceived(PriceUpdate(
            currency: .usd,
            prices: ["ethereum": 3200],
            changes24h: [:])))
        harness.store.send(.performance(.chartModeChanged(.assets)))
        #expect(await harness.waitUntil { harness.requests.count > 1 }, "A real input must still reload")
        #expect(harness.requests.last?.currentUSDToDisplayRate == 2)
        #expect(harness.requests.last?.livePricesUSD == ["ethereum": 3200])
    }

    // MARK: - The read model

    /// The load reads the closes and the holdings itself; the save that changed them reloads.
    @Test func `a rebuilt projection with new closes and holdings does not reload the data`() async throws {
        let harness = try Harness { Self.selectWallet(at: Self.firstAddress, in: &$0) }
        defer { harness.tearDown() }
        #expect(await harness.settles(atLoads: 1))

        let rebuilt = Self.projection(address: Self.firstAddress, dropping: 3, historical: Fixture.historical)
        #expect(rebuilt != harness.store.portfolio.projection)
        harness.store.send(.portfolio(.projectionBuilt(rebuilt)))
        #expect(harness.store.portfolio.projection == rebuilt)
        #expect(await harness.settles(atLoads: 1), "A rebuild must not restart the load")

        harness.store.send(.performance(.chartModeChanged(.assets)))
        #expect(await harness.settles(atLoads: 2), "A real input must still reload")
    }

    /// The scope decides which stored provider history the chart reads. Turning the account off
    /// leaves its scope alone; deleting it leaves none, but its recorded history still shows.
    @Test func `a rebuilt projection reloads when it changes the selected account's scope`() async throws {
        let harness = try Harness { Self.selectWallet(at: Self.firstAddress, in: &$0) }
        defer { harness.tearDown() }
        let scope = { (address: String) in
            PortfolioAnalyticsScopeFactory.scopeOptions(account: Self.account(address: address).analytics).first?.id
        }
        #expect(await harness.settles(atLoads: 1))
        #expect(harness.requests.last?.analyticsScopeFingerprint == scope(Self.firstAddress))
        #expect(scope(Self.firstAddress) != nil && scope(Self.firstAddress) != scope(Self.secondAddress))

        harness.store.send(.portfolio(.projectionBuilt(Self.projection(address: Self.secondAddress))))
        #expect(await harness.settles(atLoads: 2))
        #expect(harness.requests.last?.analyticsScopeFingerprint == scope(Self.secondAddress))

        harness.store.send(.portfolio(.projectionBuilt(Self.projection(address: Self.secondAddress, isActive: false))))
        #expect(await harness.settles(atLoads: 2), "An inactive account keeps its scope")

        harness.store.send(.portfolio(.projectionBuilt(Self.projection(address: nil))))
        #expect(await harness.settles(atLoads: 3))
        #expect(harness.requests.last?.analyticsScopeFingerprint == nil)
        #expect(harness.requests.map(\.accountId) == [Self.accountID, Self.accountID, Self.accountID])
    }

    /// A settings change also rebuilds the projection, or revalues with it, which must not add a load.
    @Test func `each display setting and the backfill flag reload once and a watchlist edit never`() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        #expect(await harness.settles(atLoads: 1))

        var settings = DashboardSettings.defaults
        settings.watchlistIDs = ["bitcoin"]
        harness.store.send(.portfolio(.settingsChanged(settings)))
        #expect(harness.store.portfolio.settings == settings)
        #expect(await harness.settles(atLoads: 1), "Performance shows no watchlist")

        let changes: [(inout DashboardSettings) -> Void] = [
            { $0.dashboard.minimumDashboardValue = 25 },
            { $0.dashboard.hideUnpriced.toggle() },
            { $0.dashboard.hideDust.toggle() },
            { $0.isHistoricalBackfillEnabled.toggle() }
        ]
        for (index, change) in changes.enumerated() {
            change(&settings)
            harness.store.send(.portfolio(.settingsChanged(settings)))
            #expect(await harness.settles(atLoads: index + 2), "change \(index)")
            #expect(harness.requests.last?.dashboardSettings == settings.dashboard)
            #expect(harness.requests.last?.historicalBackfillEnabled == settings.isHistoricalBackfillEnabled)
        }

        harness.store.send(.portfolio(.settingsChanged(settings)))
        #expect(await harness.settles(atLoads: 5), "An equal echo changes nothing")
    }

    // MARK: - Saves

    @Test func `a save during the first load reloads the page after the debounce`() async throws {
        let harness = try Harness(observesSaves: true, loadBehavior: .hold)
        defer { harness.tearDown() }
        #expect(await harness.settles(atLoads: 1))
        #expect(harness.store.performance.isDataLoading, "the first load is still running")

        harness.setLoadBehavior(.succeed)
        let context = harness.container.mainContext
        context.insert(HistoricalPricePoint(coinGeckoId: "bitcoin", day: .now, usdPrice: 64000))
        try context.save()
        #expect(await harness.settles(atLoads: 1), "the debounce has not passed")

        #expect(await harness.waitUntil(advancingClock: true) { harness.requests.count > 1 })
        #expect(await harness.settles(atLoads: 2))
    }

    @Test func `a save reloads the page only when it touches what the page reads`() async throws {
        let harness = try Harness(observesSaves: true)
        defer { harness.tearDown() }
        let context = harness.container.mainContext
        #expect(await harness.waitUntil { harness.requests.count == 1 }, "Showing the page loads once")

        context.insert(WalletAddress(address: "0xabc"))
        try context.save()
        let reloaded = await harness.waitUntil(timeout: .milliseconds(900), advancingClock: true) {
            harness.requests.count > 1
        }
        #expect(!reloaded, "Performance reads no wallet addresses")

        context.insert(PortfolioCategory(name: "Custom", sortOrder: 0))
        try context.save()
        #expect(
            await harness.waitUntil(advancingClock: true) { harness.requests.count > 1 },
            "A save to a model Performance reads must reload the page")
        #expect(harness.requests.count == 2)
    }
}

/// The same hosted page, measured: the status of a load has to change what it shows and never
/// how tall the page is, or everything below it jumps while a sync saves in the background.
@MainActor
struct PerformancePageLayoutTests {
    @Test func `loading and failing to load keep the height of the page`() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        #expect(await harness.waitUntil { harness.requests.count == 1 }, "Showing the page loads once")
        #expect(await harness.waitUntil { !harness.store.performance.isDataLoading })
        let idle = try #require(await harness.pageContentHeight(), "The page content has to be measurable")
        #expect(idle > 0)

        harness.setLoadBehavior(.hold)
        harness.store.send(.performance(.dataInvalidated))
        #expect(await harness.waitUntil { harness.store.performance.isDataLoading })
        #expect(await harness.pageContentHeight() == idle, "A load in flight must not move the page")

        harness.releaseHeldLoad()
        #expect(await harness.waitUntil { !harness.store.performance.isDataLoading })
        #expect(await harness.pageContentHeight() == idle, "A finished load must not move the page")

        harness.setLoadBehavior(.fail)
        harness.store.send(.performance(.dataInvalidated))
        #expect(await harness.waitUntil { harness.store.performance.dataLoadError != nil })
        #expect(await harness.pageContentHeight() == idle, "A failed load must not move the page")
    }

    @Test func `the Value Change chart fills the blank area it had while loading`() async throws {
        let day = Date(timeIntervalSince1970: 1_000_000)
        let series = ValueChangeSeries(
            bars: [ValueChangeBar(id: day, date: day, change: 100, cumulative: 100)],
            hasSkippedTransitions: false)
        let harness = try Harness(
            loadBehavior: .hold,
            snapshot: PerformanceDataSnapshot(valueChange: PerformanceValueChangeData(
                accountId: nil, range: .oneMonth, displayCurrency: .usd, series: series))) {
            $0.performance.chartMode = .valueChange
        }
        defer { harness.tearDown() }
        #expect(await harness.waitUntil { harness.requests.count == 1 }, "Showing the page loads once")
        let blank = try #require(await harness.pageContentHeight(), "The page content has to be measurable")

        harness.releaseHeldLoad()
        #expect(await harness.waitUntil { harness.store.performance.valueChangeSeries(in: .usd) == series })
        #expect(await harness.pageContentHeight() == blank)
    }
}

// MARK: - Harness

@MainActor
private final class Harness {
    let store: StoreOf<AppFeature>
    let container: ModelContainer
    private let clock = TestClock<Duration>()
    private let log = RequestLog()
    private let loads = LoadControl()
    private let contentView: NSView
    private let window: NSWindow

    var requests: [PerformanceDataRequest] {
        log.requests
    }

    /// `observesSaves` binds the live save client to the hosted container; otherwise the
    /// inert default is used and no save can reach the page. `snapshot` is what a load that
    /// succeeds returns, and `initial` changes the starting state.
    init(
        observesSaves: Bool = false,
        usdToDisplayRate: Decimal = 1,
        loadBehavior: LoadControl.Behavior = .succeed,
        snapshot: PerformanceDataSnapshot = .empty,
        initial: (inout AppFeature.State) -> Void = { _ in }) throws {
        let log = log
        let clock = clock
        let loads = loads
        loads.behavior = loadBehavior
        let container = try ModelContainer(
            for: ModelContainerFactory.schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        self.container = container
        var initialState = AppFeature.State(selectedSection: .performance)
        if usdToDisplayRate != 1 {
            initialState.selectedCurrency = .eur
            initialState.currentUSDToDisplayRate = usdToDisplayRate
        }
        initial(&initialState)
        self.store = Store(initialState: initialState) {
            AppFeature()
        } withDependencies: {
            $0.performanceData.load = { request in
                log.record(request)
                switch loads.behavior {
                case .succeed:
                    return snapshot
                case .hold:
                    for await _ in loads.heldLoads {
                        break
                    }
                    return snapshot
                case .fail:
                    throw PerformanceDataClientError(message: "Store unavailable")
                }
            }
            if observesSaves {
                $0.modelSave = .live(container: container)
            }
            $0.continuousClock = clock
            $0.currentDate.now = { Date(timeIntervalSince1970: 1_000_000) }
        }

        let hostingView = NSHostingView(rootView: PerformanceHost(store: store)
            .frame(width: 1400, height: 900))
        self.window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1400, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        // `tearDown` closes the window while this harness still owns it; a window made in code
        // releases itself on close by default, and ARC's later release then over-releases it.
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.contentView = hostingView
    }

    func tearDown() {
        window.close()
    }

    func setLoadBehavior(_ newValue: LoadControl.Behavior) {
        loads.behavior = newValue
    }

    func releaseHeldLoad() {
        loads.release()
    }

    /// Height of what the page's scroll view scrolls, measured after SwiftUI has had a few
    /// run-loop turns to lay out the latest state. It is what shifts when a row appears.
    func pageContentHeight() async -> CGFloat? {
        try? await Task.sleep(for: .milliseconds(150))
        contentView.layoutSubtreeIfNeeded()
        return Self.firstScrollView(in: contentView)?.documentView?.frame.height
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        return view.subviews.lazy.compactMap { firstScrollView(in: $0) }.first
    }

    /// Whether the page has asked for exactly `count` loads and, left alone, asks for no more.
    func settles(atLoads count: Int) async -> Bool {
        guard await waitUntil({ requests.count >= count }) else { return false }
        return await !waitUntil(timeout: .milliseconds(400)) { requests.count > count }
    }

    /// Polls on the main actor so SwiftUI keeps running between checks. With `advancingClock`
    /// each poll also moves the injected clock, because a debounce only starts sleeping a few
    /// run-loop turns after the save that armed it.
    func waitUntil(
        timeout: Duration = .seconds(10),
        advancingClock: Bool = false,
        _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            if advancingClock {
                await clock.advance(by: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

/// Shows the page only while its section is selected, as the dashboard does. It gives it no
/// environment: the page reads everything from its store.
private struct PerformanceHost: View {
    let store: StoreOf<AppFeature>

    var body: some View {
        if store.selectedSection == .performance {
            PerformanceView(store: store)
        } else {
            Color.clear
        }
    }
}

/// How the hosted page's loads end: at once, when released, or with an error.
private final class LoadControl: Sendable {
    enum Behavior {
        case succeed
        case hold
        case fail
    }

    private let storage = Mutex<Behavior>(.succeed)
    private let held = AsyncStream<Void>.makeStream()

    var behavior: Behavior {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }

    var heldLoads: AsyncStream<Void> {
        held.stream
    }

    func release() {
        held.continuation.yield()
    }
}

private final class RequestLog: Sendable {
    private let storage = Mutex<[PerformanceDataRequest]>([])

    var requests: [PerformanceDataRequest] {
        storage.withLock { $0 }
    }

    func record(_ request: PerformanceDataRequest) {
        storage.withLock { $0.append(request) }
    }
}

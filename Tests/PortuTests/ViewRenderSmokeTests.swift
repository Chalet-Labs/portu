import AppKit
import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Testing

@MainActor
struct ViewRenderSmokeTests {
    private static let maxRetainedWindows = 16
    private static var retainedWindows: [NSWindow] = []

    @Test(arguments: [
        SidebarSection.overview,
        .exposure,
        .performance,
        .allAssets,
        .allPositions,
        .accounts
    ])
    func `dashboard section renders without crashing`(_ section: SidebarSection) async throws {
        let container = try makeContainer()
        let store = makeStore(section: section, container: container)
        let appState = AppState()
        appState.bridge(from: store)

        let view = ContentView(store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: 1400, height: 900)

        let hostingView = render(view)
        try await Self.awaitBuilds(of: store, relayouting: hostingView)
    }

    @Test(arguments: OverviewRenderSize.allCases)
    func `overview renders at supported dashboard sizes`(_ renderSize: OverviewRenderSize) async throws {
        let container = try makeContainer()
        let store = makeStore(section: .overview, container: container)
        let appState = AppState()
        appState.bridge(from: store)
        let size = renderSize.size

        let view = ContentView(store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: size.width, height: size.height)

        let hostingView = render(view, size: size)
        try await Self.awaitBuilds(of: store, relayouting: hostingView)
    }

    @Test(arguments: ExposureRenderSize.allCases)
    func `exposure renders at supported dashboard sizes`(_ renderSize: ExposureRenderSize) throws {
        let container = try makeContainer()
        let store = makeStore(section: .exposure)
        let appState = AppState()
        appState.bridge(from: store)
        let size = renderSize.size

        let view = ContentView(store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: size.width, height: size.height)

        render(view, size: size)
    }

    @Test(arguments: AssetTab.allCases)
    func `all assets tabs render without crashing`(_ tab: AssetTab) throws {
        let container = try makeContainer()
        var state = populatedState(section: .allAssets)
        state.allAssets.selectedTab = tab
        let store = makeStore(state: state)
        let appState = AppState()
        appState.bridge(from: store)

        let view = ContentView(store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: 1400, height: 900)

        render(view)
    }

    @Test func `asset detail renders without crashing`() throws {
        let container = try makeContainer()
        let asset = try #require(try container.mainContext.fetch(FetchDescriptor<Asset>()).first)
        let store = makeStore(section: .allAssets)
        let appState = AppState()
        appState.bridge(from: store)

        let view = AssetDetailView(assetId: asset.id, store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: 1400, height: 900)

        render(view)
    }

    @Test func `settings view renders without crashing`() throws {
        let container = try makeContainer()
        let store = makeStore(state: populatedState(section: .overview))
        let appState = AppState()
        appState.bridge(from: store)

        let view = SettingsView(store: store, secretStore: InMemorySecretStore())
            .modelContainer(container)
            .environment(appState)
            .frame(width: 1400, height: 900)

        render(view)
    }

    @Test func `credential views retain the injected migration-aware store`() {
        let store = makeStore(section: .accounts)
        let secretStore = InMemorySecretStore()

        let contentView = ContentView(store: store, secretStore: secretStore)
        let settingsView = SettingsView(store: store, secretStore: secretStore)
        let accountsView = AccountsView(store: store, secretStore: secretStore)

        #expect(contentView.secretStore as AnyObject === secretStore)
        #expect(settingsView.secretStore as AnyObject === secretStore)
        #expect(accountsView.secretStore as AnyObject === secretStore)
    }

    @Test func `category settings tab renders without crashing`() throws {
        let container = try makeContainer()

        let view = CategorySettingsView()
            .modelContainer(container)
            .environment(\.colorScheme, .dark)
            .frame(width: 980, height: 720)

        render(view, size: CGSize(width: 980, height: 720))
    }

    @Test func `token settings tab renders without crashing`() throws {
        let container = try makeContainer()
        let appState = AppState()

        let view = TokenSettingsView(store: makeStore(section: .overview))
            .modelContainer(container)
            .environment(appState)
            .environment(\.colorScheme, .dark)
            .frame(width: 980, height: 720)

        render(view, size: CGSize(width: 980, height: 720))
    }

    @Test func `add account sheet renders without crashing`() throws {
        let container = try makeContainer()

        let view = AddAccountSheet()
            .modelContainer(container)
            .environment(\.colorScheme, .dark)
            .frame(width: 920, height: 760)

        render(view)
    }

    @Test func `edit account sheet renders without crashing`() throws {
        let container = try makeContainer()
        let account = try #require(try container.mainContext.fetch(FetchDescriptor<Account>()).first)

        let view = AddAccountSheet(
            mode: .edit(account.id),
            account: account,
            isSyncing: false,
            canSync: true,
            onSync: { _ in })
            .modelContainer(container)
            .environment(\.colorScheme, .dark)
            .frame(width: 920, height: 760)

        render(view)
    }

    @Test func `wallet PnL summary and asset breakdown render without crashing`() {
        let scope = PortfolioAnalyticsScope(
            accountID: UUID(),
            dataSource: .zerion,
            addresses: [.init(
                family: .evm,
                value: "0x1111111111111111111111111111111111111111")])
        let context = PortfolioAnalyticsRequestContext(
            scope: scope,
            chartRange: .oneMonth,
            currency: .chf,
            implementations: [],
            asOf: Date(timeIntervalSince1970: 1_704_153_600))
        var state = populatedState(section: .performance)
        state.performance.analytics = PortfolioAnalyticsFeature.State(
            isAvailable: true,
            activeRequestID: context.requestID(pnlRange: .oneMonth),
            pnl: ProviderPnLDTO(
                range: .oneMonth,
                currency: .chf,
                totalGain: 120,
                realizedGain: 80,
                unrealizedGain: 40,
                totalFee: 4,
                netInvested: 1000,
                receivedExternal: 200,
                excludedIdentifiers: ["ethereum:0xdead"],
                assets: [.init(
                    implementationID: "ethereum:",
                    identity: .init(chain: .ethereum, contractAddress: nil),
                    averageBuyPrice: 2000,
                    totalGain: 120,
                    realizedGain: 80,
                    unrealizedGain: 40,
                    totalFee: 4,
                    totalInvested: 1000)],
                fetchedAt: Date(timeIntervalSince1970: 1_704_153_600)),
            pnlStatus: .loaded)
        let store = makeStore(state: state)

        let view = WalletPnLChartMode(
            store: store,
            context: context,
            scopeOptions: [.init(label: "Wallet", scope: scope)])
            .environment(\.colorScheme, .dark)
            .frame(width: 1200, height: 700)

        render(view, size: CGSize(width: 1200, height: 700))
    }

    // MARK: - Updater status notice render

    @Test func `update status notice renders without crashing when validation failure is present`() {
        let status = UpdaterStatus(availability: .available, canCheckForUpdates: true, failure: .validationFailed)
        let view = SettingsUpdateStatusNotice(
            status: status,
            onDismiss: {})
            .environment(\.colorScheme, .dark)
            .frame(width: 780, height: 200)

        render(view, size: CGSize(width: 780, height: 200))
    }

    func makeStore(section: SidebarSection, container: ModelContainer? = nil) -> StoreOf<AppFeature> {
        makeStore(state: populatedState(section: section), container: container)
    }

    /// With a `container`, the portfolio's projectors read it, so the dashboard's `.task` builds the
    /// read model the panels render. Without one they build an empty portfolio, as every dependency
    /// does under test.
    private func makeStore(state: AppFeature.State, container: ModelContainer? = nil) -> StoreOf<AppFeature> {
        Store(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.syncEngine.sync = { _ in SyncResult(failedAccounts: []) }
            $0.priceService.fetchPrices = { _ in PriceUpdate(prices: [:], changes24h: [:]) }
            $0.priceService.invalidateCache = {}
            $0.continuousClock = TestClock()
            $0.currentDate.now = { Date(timeIntervalSince1970: 1_000_000) }
            if let container {
                $0.portfolioProjector = .live(modelContainer: container)
                $0.portfolioValueChartProjector = .live(modelContainer: container)
            }
        }
    }

    private func populatedState(section: SidebarSection) -> AppFeature.State {
        var state = AppFeature.State(selectedSection: section)
        state.livePricesUSD = ["ethereum": 3050, "usd-coin": 1]
        state.priceChanges24h = ["ethereum": 0.021, "usd-coin": 0]
        state.lastPriceUpdate = Date(timeIntervalSinceReferenceDate: 800_000_000)
        return state
    }

    func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Account.self,
            WalletAddress.self,
            Position.self,
            PositionToken.self,
            Asset.self,
            TokenPricingOverride.self,
            TokenIdentityMapping.self,
            HistoricalPricePoint.self,
            CurrencyConversionRatePoint.self,
            PortfolioCategory.self,
            CategorySymbolRule.self,
            PortfolioSnapshot.self,
            AccountSnapshot.self,
            AssetSnapshot.self,
            ProviderPortfolioValuePoint.self,
            ProviderPortfolioHistoryRefresh.self,
            ProviderPnLSnapshot.self,
            ProviderPnLAssetBreakdown.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        try seedSampleData(in: container)
        return container
    }

    private func seedSampleData(in container: ModelContainer) throws {
        let context = container.mainContext
        try PortfolioCategorySeeder.seedIfNeeded(in: context)
        let ids = SampleIDs()
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let assets = makeSampleAssets(ids: ids)
        let account = makeSampleAccount(id: ids.account, now: now, assets: assets)

        context.insert(assets.eth)
        context.insert(assets.usdc)
        context.insert(account)
        insertSnapshots(context: context, ids: ids, now: now)

        try context.save()
    }

    private func makeSampleAssets(ids: SampleIDs) -> (eth: Asset, usdc: Asset) {
        let eth = Asset(
            id: ids.eth,
            symbol: "ETH",
            name: "Ethereum",
            coinGeckoId: "ethereum",
            category: .major,
            isVerified: true)
        let usdc = Asset(
            id: ids.usdc,
            symbol: "USDC",
            name: "USD Coin",
            coinGeckoId: "usd-coin",
            category: .stablecoin,
            isVerified: true)
        return (eth, usdc)
    }

    private func makeSampleAccount(
        id: UUID,
        now: Date,
        assets: (eth: Asset, usdc: Asset)) -> Account {
        let account = Account(
            id: id,
            name: "Primary Wallet",
            kind: .wallet,
            dataSource: .zerion,
            lastSyncedAt: now)
        let ethToken = PositionToken(role: .balance, amount: 2, usdValue: 6000, asset: assets.eth)
        let usdcToken = PositionToken(role: .supply, amount: 4000, usdValue: 4000, asset: assets.usdc)
        let borrowToken = PositionToken(role: .borrow, amount: 500, usdValue: 500, asset: assets.usdc)

        account.positions = [
            Position(
                positionType: .idle,
                chain: .ethereum,
                netUSDValue: 6000,
                tokens: [ethToken],
                account: account,
                syncedAt: now),
            Position(
                positionType: .lending,
                chain: .ethereum,
                protocolId: "aave-v3",
                protocolName: "Aave V3",
                healthFactor: 2.4,
                netUSDValue: 3500,
                tokens: [usdcToken, borrowToken],
                account: account,
                syncedAt: now)
        ]
        return account
    }

    private func insertSnapshots(context: ModelContext, ids: SampleIDs, now: Date) {
        for day in 0 ..< 5 {
            let timestamp = now.addingTimeInterval(Double(day - 4) * 86400)
            let total = Decimal(8600 + day * 240)
            context.insert(PortfolioSnapshot(
                syncBatchId: ids.batch,
                timestamp: timestamp,
                totalValue: total,
                idleValue: total * Decimal(60) / Decimal(100),
                deployedValue: total * Decimal(40) / Decimal(100),
                debtValue: 500,
                isPartial: false))
            context.insert(AccountSnapshot(
                syncBatchId: ids.batch,
                timestamp: timestamp,
                accountId: ids.account,
                totalValue: total,
                isFresh: true))
            context.insert(AssetSnapshot(
                syncBatchId: ids.batch,
                timestamp: timestamp,
                accountId: ids.account,
                assetId: ids.eth,
                symbol: "ETH",
                category: .major,
                amount: 2,
                usdValue: 6000))
            context.insert(AssetSnapshot(
                syncBatchId: ids.batch,
                timestamp: timestamp,
                accountId: ids.account,
                assetId: ids.usdc,
                symbol: "USDC",
                category: .stablecoin,
                amount: 4000,
                usdValue: 4000,
                borrowAmount: 500,
                borrowUsdValue: 500))
        }
    }

    private struct SampleIDs {
        let account = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let eth = UUID(uuidString: "00000000-0000-0000-0000-0000000000E1")!
        let usdc = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
        let batch = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
    }

    @discardableResult
    func render(
        _ view: some View,
        size: CGSize = CGSize(width: 1400, height: 900)) -> NSView {
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = CGRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)

        window.contentView = hostingView
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()

        Self.retainedWindows.append(window)
        if Self.retainedWindows.count > Self.maxRetainedWindows {
            Self.retainedWindows.removeFirst(Self.retainedWindows.count - Self.maxRetainedWindows)
        }
        return hostingView
    }

    enum OverviewRenderSize: CaseIterable {
        case large
        case compact

        var size: CGSize {
            switch self {
            case .large: CGSize(width: 1400, height: 900)
            case .compact: CGSize(width: 900, height: 600)
            }
        }
    }

    enum ExposureRenderSize: CaseIterable {
        case large
        case compact

        var size: CGSize {
            switch self {
            case .large: CGSize(width: 1400, height: 900)
            case .compact: CGSize(width: 900, height: 600)
            }
        }
    }
}

extension ViewRenderSmokeTests {
    @Test func `performance section renders populated dto state without awaiting task`() throws {
        let container = try makeContainer()
        var state = populatedState(section: .performance)
        let anchor = Date(timeIntervalSinceReferenceDate: 800_000_000)
        state.performance.valueChartData = PerformanceValueChartData(points: [
            PerformanceValueChartPoint(
                date: anchor.addingTimeInterval(-86400),
                value: 9200,
                isPartial: false,
                source: .local),
            PerformanceValueChartPoint(
                date: anchor,
                value: 10000,
                isPartial: true,
                source: .local)
        ])
        #expect(!state.performance.valueChartData.points.isEmpty)

        let store = makeStore(state: state)
        let appState = AppState()
        appState.bridge(from: store)
        let view = ContentView(store: store)
            .modelContainer(container)
            .environment(appState)
            .frame(width: 1400, height: 900)

        render(view)
    }
}

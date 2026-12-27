import ComposableArchitecture
import Observation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Synchronization
import Testing

/// What the dashboard's portfolio readers hold, read through `Mirror`. A position query owned by a
/// view re-fetches and re-faults the store on every body pass of that view; the stall the U8 probe
/// measured was two of them walking the same portfolio. Since #123 and #124 every dashboard page
/// reads only reducer state.
@MainActor
struct ActivePortfolioStructureTests {
    private typealias PositionQuery = Query<Position, [Position]>
    private typealias TokenQuery = Query<PositionToken, [PositionToken]>
    private typealias OverrideQuery = Query<TokenPricingOverride, [TokenPricingOverride]>

    private static var sliceViews: [(name: String, view: Any)] {
        let store = StoreOf<PortfolioFeature>(initialState: PortfolioFeature.State()) { PortfolioFeature() }
        return [
            ("SidebarPortfolioHeader", SidebarPortfolioHeader(store: store)),
            ("OverviewTopBar", OverviewTopBar(store: store))
        ]
    }

    /// The migrated Overview views that render from the portfolio store.
    private static var portfolioPanels: [(name: String, view: Any)] {
        let store = StoreOf<PortfolioFeature>(initialState: PortfolioFeature.State()) { PortfolioFeature() }
        return [
            ("OverviewSummaryCards", OverviewSummaryCards(store: store)),
            ("OverviewPositionTabs", OverviewPositionTabs(store: store)),
            ("PortfolioValueChart", PortfolioValueChart(store: store))
        ]
    }

    /// The migrated Overview views that render from the app store.
    private static var appPanels: [(name: String, view: Any)] {
        let store = StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }
        return [
            ("TopAssetsDonut", TopAssetsDonut(store: store)),
            ("PortfolioHealthPanel", PortfolioHealthPanel(store: store)),
            ("PriceWatchlist", PriceWatchlist(store: store))
        ]
    }

    /// Exposure's content, the All Assets tabs, Performance, All Positions and Asset Detail's chart
    /// (#124, spec S2 and S3).
    private static var pages: [(name: String, view: Any)] {
        let store = StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }
        return [
            ("ExposureContent", ExposureContent(store: store)),
            ("AssetsTab", AssetsTab(store: store)),
            ("PlatformsTab", PlatformsTab(store: store)),
            ("NetworksTab", NetworksTab(store: store)),
            ("PerformanceView", PerformanceView(store: store)),
            ("ValueChangeChartMode", ValueChangeChartMode(series: nil, currencyCode: "USD", store: store)),
            ("AllPositionsView", AllPositionsView(store: store)),
            ("AssetPriceChart", AssetPriceChart(assetId: UUID(), coinGeckoId: "ethereum", store: store))
        ]
    }

    /// Each view holds a store, and at no depth a query, app storage or an environment value (which a
    /// model context would be).
    private static func expectRendersOnlyFromItsStore(_ views: [(name: String, view: Any)], isStore: (Any) -> Bool) {
        for entry in views {
            let properties = Self.properties(of: entry.view)
            let names = properties.map { String(describing: type(of: $0)) }
            let holdsStore = properties.contains(where: isStore)
            #expect(holdsStore, "\(entry.name): the walk never reached its store")
            #expect(!names.contains { $0.hasPrefix("Query<") }, "\(entry.name): \(names)")
            #expect(!names.contains { $0.hasPrefix("AppStorage<") }, "\(entry.name): \(names)")
            #expect(!names.contains { $0.hasPrefix("Environment<") }, "\(entry.name): \(names)")
        }
    }

    @Test func `the sidebar header and top bar render only from the portfolio reducer`() {
        Self.expectRendersOnlyFromItsStore(Self.sliceViews) { $0 is StoreOf<PortfolioFeature> }
    }

    @Test func `the migrated Overview views render only from their store`() {
        Self.expectRendersOnlyFromItsStore(Self.portfolioPanels) { $0 is StoreOf<PortfolioFeature> }
        Self.expectRendersOnlyFromItsStore(Self.appPanels) { $0 is StoreOf<AppFeature> }
    }

    @Test func `the migrated pages render only from their store`() {
        Self.expectRendersOnlyFromItsStore(Self.pages) { $0 is StoreOf<AppFeature> }
        // Its header's sync button is all that still reads the app state (#125).
        let exposure = Self.properties(of: ExposureView(store: StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }))
        #expect(!exposure.contains { String(describing: type(of: $0)).hasPrefix("Query<") })
    }

    /// Asset Detail reads its dismiss action from the environment, and nothing of the portfolio.
    @Test func `asset detail holds no query, app storage or app state`() {
        let store = StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }
        let names = Self.properties(of: AssetDetailView(assetId: UUID(), store: store)).map { String(describing: type(of: $0)) }

        #expect(names.contains { $0.hasPrefix("Store<") })
        #expect(!names.contains { $0.hasPrefix("Query<") || $0.hasPrefix("AppStorage<") }, "\(names)")
        #expect(names.filter { $0.hasPrefix("Environment<") } == ["Environment<DismissAction>"], "\(names)")
    }

    @Test func `the detail and filter sidebars hold only values`() {
        let entry = PortfolioAssetEntry(
            symbol: "ETH", name: "Ethereum", category: .major, portfolioCategory: PortfolioCategoryResolver.defaults.categories[0],
            coinGeckoId: nil, onchainIdentity: nil, logoURL: nil, isVerified: false)
        let filter = PositionFilterSidebar(
            typeOptions: [], protocolOptions: [], currencyCode: "USD", selectedType: .constant(nil), selectedProtocol: .constant(.all))

        for view in [AssetMetadataSidebar(asset: entry), filter] as [Any] {
            let names = Self.properties(of: view).map { String(describing: type(of: $0)) }
            #expect(!names.contains { $0.hasPrefix("Query<") || $0.hasPrefix("AppStorage<") || $0.hasPrefix("Environment<") }, "\(names)")
        }
    }

    /// The row menu writes through the model context; everything the page shows is the read model's.
    @Test func `accounts hold only the model context besides their store`() {
        let store = StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }
        let names = Self.properties(of: AccountsView(store: store, secretStore: InMemorySecretStore()))
            .map { String(describing: type(of: $0)) }

        #expect(names.contains { $0.hasPrefix("Store<") })
        #expect(!names.contains { $0.hasPrefix("Query<") || $0.hasPrefix("AppStorage<") }, "\(names)")
        #expect(names.filter { $0.hasPrefix("Environment<") } == ["Environment<ModelContext>"], "\(names)")
    }

    /// The page queries only what it edits: overrides, mappings, categories and rules.
    @Test func `token settings query no token or price and no app state`() {
        let store = StoreOf<AppFeature>(initialState: AppFeature.State()) { AppFeature() }
        let properties = Self.properties(of: TokenSettingsView(store: store))

        #expect(properties.contains { $0 is OverrideQuery })
        #expect(!properties.contains { $0 is PositionQuery || $0 is TokenQuery || $0 is Query<HistoricalPricePoint, [HistoricalPricePoint]> })
        #expect(!properties.contains { $0 is Environment<AppState> })
    }

    /// A body that reads store state re-runs on every navigation click, and rebuilds the dashboard
    /// under it each time.
    @Test func `the content view body reads no observable store state`() {
        let store = ViewRenderSmokeTests().makeStore(section: .allPositions)
        let view = ContentView(store: store)
        let changed = Mutex(false)

        withObservationTracking {
            _ = view.body
        } onChange: {
            changed.withLock { $0 = true }
        }
        store.send(.sectionSelected(.overview))

        #expect(store.selectedSection == .overview)
        #expect(changed.withLock { $0 } == false, "ContentView.body read store state")
    }

    /// Every stored property of `value` and of the structs it holds, down to `depth` levels. A
    /// SwiftUI wrapper (`Query`, `Environment`, `AppStorage`, `State`) is reported and not opened;
    /// class instances are never opened.
    static func properties(of value: Any, depth: Int = 6) -> [Any] {
        guard depth > 0 else { return [] }
        return Mirror(reflecting: value).children.flatMap { child -> [Any] in
            let mirror = Mirror(reflecting: child.value)
            let name = String(describing: type(of: child.value))
            let isWrapper = ["Query<", "Environment<", "AppStorage<", "State<"].contains { name.hasPrefix($0) }
            guard !isWrapper, mirror.displayStyle == .struct else { return [child.value] }
            return [child.value] + properties(of: child.value, depth: depth - 1)
        }
    }
}

import AppKit
import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Testing

/// Asset Detail rendered over the in-memory store and read back as text (S7, T4, U4). The seeded
/// store holds ETH (idle on Ethereum, 2 at live 3050, +2.1%) and an Aave V3 USDC supply of 4000 and
/// borrow of 500 (live 1), all in the Primary Wallet.
extension ViewRenderSmokeTests {
    /// T4: an ignored token's row is greyed (an opacity, which the text tree does not carry) with
    /// its Ignored badge in place of a value.
    @Test(.renderedTextReadable) func `asset detail shows an ignored token with its badge and no value`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let scam = Asset(symbol: "SCAM", name: "Scam Token", coinGeckoId: "scam-token", category: .other)
        context.insert(scam)
        context.insert(TokenPricingOverride(assetId: scam.id, isIgnored: true))
        insertPosition(.idle, on: .ethereum, PositionToken(role: .balance, amount: 1000, usdValue: 50, asset: scam), into: account, context: context)
        try context.save()

        let (rows, _) = try await readAssetDetail(scam.id, in: container, read: Self.tableRows)

        try #require(rows.count == 1, "\(rows)")
        #expect(rows == [["Primary Wallet", "Wallet", "Idle", "Ethereum", AssetDetailFormat.amount(1000), TokenRowLabels.ignored]], "\(rows)")
    }

    /// U4: a counted token with no price shows the Unpriced caption in place of a value.
    @Test(.renderedTextReadable) func `asset detail shows an unpriced token with its caption`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let nope = Asset(symbol: "NOPE", name: "No Price", category: .other)
        context.insert(nope)
        insertPosition(.idle, on: .ethereum, PositionToken(role: .balance, amount: 1, usdValue: 0, asset: nope), into: account, context: context)
        try context.save()

        let (rows, _) = try await readAssetDetail(nope.id, in: container, read: Self.tableRows)

        try #require(rows.count == 1, "\(rows)")
        #expect(rows == [["Primary Wallet", "Wallet", "Idle", "Ethereum", AssetDetailFormat.amount(1), TokenRowLabels.unpriced]], "\(rows)")
    }

    /// U4, S7: a reward shows its own value, 5 × $1, tagged Not counted (the muting is a colour),
    /// and sorts at its contribution of 0, above the borrow, which is negative.
    @Test(.renderedTextReadable) func `asset detail tags a reward as not counted and signs the borrow`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let usdc = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "USDC" })
        insertPosition(.staking, on: .ethereum, PositionToken(role: .reward, amount: 5, usdValue: 5, asset: usdc), into: account, context: context)
        try context.save()

        let (rows, code) = try await readAssetDetail(usdc.id, in: container, read: Self.tableRows)
        let currency = { (value: Decimal) in AssetDetailFormat.currency(value, code: code) }

        try #require(rows.count == 3, "\(rows)")
        #expect(rows.map(\.last) == [currency(4000), "\(TokenRowLabels.notCounted) \(currency(5))", currency(-500)], "\(rows)")
    }

    /// S7, F4: each chain shows its net amount and net value; a net total that is not positive
    /// (6100 − 9150) shows every share as "—". The header shows the V5 price and its fraction.
    @Test(.renderedTextReadable) func `asset detail lists each chain's net with a dash share`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let eth = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "ETH" })
        insertPosition(.lending, on: .arbitrum, PositionToken(role: .borrow, amount: 3, usdValue: 9000, asset: eth), into: account, context: context)
        try context.save()

        let (texts, code) = try await readAssetDetail(eth.id, in: container, read: Self.accessibilityLabels)
        let currency = { (value: Decimal) in AssetDetailFormat.currency(value, code: code) }
        let networks = Array(texts.drop { $0 != "On Networks" }.dropFirst().prefix(8))

        try #require(texts.contains("On Networks"), "\(texts)")
        #expect(texts.contains(currency(3050)), "\(texts)")
        #expect(texts.contains(AssetDetailFormat.change(Decimal(string: "0.021") ?? 0)), "\(texts)")
        #expect(texts.contains(AssetDetailFormat.amount(-1)), "\(texts)")
        #expect(texts.contains(currency(-3050)), "\(texts)")
        #expect(networks == [
            "Ethereum", AssetDetailFormat.amount(2), "—", currency(6100),
            "Arbitrum", AssetDetailFormat.amount(-3), "—", currency(-9150)
        ], "\(texts)")
    }

    private func insertPosition(
        _ type: PositionType,
        on chain: Chain,
        _ token: PositionToken,
        into account: Account,
        context: ModelContext) {
        context.insert(Position(
            positionType: type,
            chain: chain,
            tokens: [token],
            account: account,
            syncedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)))
    }

    /// The text of each `Table` row, cell by cell. `Table` keeps its cells out of the accessibility
    /// tree, so they are read from the table view itself.
    private static func tableRows(_ view: NSView) -> [[String]] {
        guard let table = tableView(in: view) else { return [] }
        return (0 ..< table.numberOfRows).map { row in
            (0 ..< table.numberOfColumns).map { column in
                table.view(atColumn: column, row: row, makeIfNecessary: true)
                    .map { OverviewModelWiringTests.accessibilityTexts($0).joined(separator: " ") } ?? ""
            }
        }
    }

    /// D1: an asset the store doesn't have is "not found" only once a build says so; before the first
    /// one the page dashes, with the build's error if it failed.
    @Test(.renderedTextReadable) func `asset detail claims a missing asset only after a build`() {
        let texts = { (state: PortfolioFeature.State) in
            var app = AppFeature.State(selectedSection: .allAssets)
            app.portfolio = state
            let view = self.render(AssetDetailView(assetId: UUID(), store: StoreOf<AppFeature>(initialState: app) { AppFeature() }))
            return (labels: Self.accessibilityLabels(view), help: Self.helpText(view))
        }
        var failed = PortfolioFeature.State()
        failed.buildError = "store unavailable"
        var built = PortfolioFeature.State()
        built.projection = .empty

        #expect(texts(PortfolioFeature.State()).labels == ["—"])
        #expect(texts(failed).labels == ["—"])
        #expect(texts(failed).help == "Portfolio unavailable: store unavailable")
        #expect(texts(built).labels.contains("Asset Not Found"))
    }

    /// D1: the sidebar's badge is the category the store's rules give, not the asset's own.
    @Test(.renderedTextReadable) func `asset detail's sidebar shows the rule's category`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let eth = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "ETH" })
        let custom = PortfolioCategory(name: "Blue Chips", sortOrder: 99)
        context.insert(custom)
        for rule in try context.fetch(FetchDescriptor<CategorySymbolRule>()) where rule.normalizedSymbol == "ETH" {
            context.delete(rule)
        }
        context.insert(CategorySymbolRule(normalizedSymbol: "ETH", category: custom))
        try context.save()

        let (texts, _) = try await readAssetDetail(eth.id, in: container, read: Self.accessibilityLabels)

        #expect(texts.contains("Blue Chips"), "\(texts)")
    }

    /// D3: what the chart area claims. A blank area means a load is still running; an empty text is a
    /// statement about loaded history, or about a setting no load can change.
    @Test(.renderedTextReadable, arguments: ChartMode.allCases)
    func `the asset chart claims no data only for a loaded series`(_ mode: ChartMode) {
        let assetID = UUID()
        let request = AssetChartRequest(
            assetID: assetID, priceID: "ethereum", range: .oneMonth, currency: .usd, usdToDisplayRate: 1, isBackfillEnabled: true)
        let texts = { (chart: AssetChart?, failure: AssetChartFailure?, isBackfillEnabled: Bool) in
            var state = AppFeature.State(selectedSection: .allAssets)
            state.portfolio.settings.isHistoricalBackfillEnabled = isBackfillEnabled
            state.assetDetail.chartMode = mode
            state.assetDetail.chart = chart
            state.assetDetail.chartFailure = failure
            let store = StoreOf<AppFeature>(initialState: state) { AppFeature() } withDependencies: { $0.continuousClock = TestClock() }
            return Self.accessibilityLabels(self.render(AssetPriceChart(assetId: assetID, coinGeckoId: "ethereum", store: store)))
        }
        let empty = ["No Price History", "No Value Data", "No Amount Data"]
        let title = [ChartMode.price: empty[0], .dollarValue: empty[1], .amount: empty[2]][mode] ?? ""
        let loaded = AssetChart(request: request, data: AssetChartData(prices: [], values: [], amounts: []))
        var otherRequest = request
        otherRequest.currency = .eur
        let other = AssetChart(request: otherRequest, data: loaded.data)

        #expect(!texts(nil, nil, true).contains { empty.contains($0) })
        #expect(!texts(other, nil, true).contains { empty.contains($0) }, "another currency's series is not this chart's")
        #expect(texts(loaded, nil, true).contains(title))
        let failure = AssetChartFailure(request: request, message: "disk full")
        #expect(texts(nil, failure, true).contains { $0.contains("disk full") })
        let otherFailure = AssetChartFailure(request: otherRequest, message: "disk full")
        #expect(!texts(nil, otherFailure, true).contains { $0.contains("disk full") }, "another chart's failure is not this one's")
        #expect(texts(nil, nil, false).contains("Enable historical price backfill in Settings") == (mode == .price))
    }

    /// The page over the built read model, tall enough for every section: what `read` makes of it, and
    /// the currency code its values are in.
    private func readAssetDetail<Result>(
        _ assetId: UUID,
        in container: ModelContainer,
        read: (NSView) throws -> Result) async throws -> (result: Result, currencyCode: String) {
        let store = makeStore(section: .allAssets, container: container)
        try await Self.built(store)
        let size = CGSize(width: 1400, height: 1800)
        let view = render(AssetDetailView(assetId: assetId, store: store).frame(width: size.width, height: size.height), size: size)
        return try (read(view), store.selectedCurrency.displayCode)
    }
}

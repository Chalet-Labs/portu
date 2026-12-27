import Foundation
@testable import Portu
import PortuCore
import Testing

/// The outputs of one revaluation, the Overview panels' and the pages', against today's seams over the
/// contexts the views built in their bodies (#124, spec O1–O2 and G1–G2). The holdings and the active tokens differ
/// in content, order and categories, so a panel fed the wrong list fails.
struct PortfolioOverviewOutputTests {
    private typealias Fixture = PortfolioValuationFixture

    /// The store's rules put DEGEN under Stablecoins; the default rules don't.
    private static let stablecoins = PortfolioCategoryResolver.defaults.categories.first { $0.semanticRole == .stablecoin }!
    private static let storeCategorized = Fixture.inputs.map { input in
        input.token.symbol == "DEGEN" ? recategorized(input, as: stablecoins) : input
    }

    /// Today's lists: the cards and tabs walked the positions, the rest the token table.
    private static let holdingsToday = Array(storeCategorized.dropFirst())
    private static let tokensToday = Array(storeCategorized.reversed())
    /// What polling ranked today: the token table with the default rules.
    private static let pollingToday = Array(Fixture.inputs.reversed())

    private static let candidates = [
        OverviewAssetCandidate(
            id: Fixture.uuid(9001),
            symbol: "BTC",
            name: "Bitcoin",
            category: .major,
            coinGeckoId: "bitcoin",
            logoURL: nil),
        OverviewAssetCandidate(
            id: Fixture.uuid(9002),
            symbol: "DOGE",
            name: "Dogecoin",
            category: .meme,
            coinGeckoId: "dogecoin",
            logoURL: "doge.png")
    ]

    private static var projection: PortfolioProjection {
        var projection = PortfolioProjection.empty
        projection.holdings = PortfolioValuation.prepare(holdingsToday, overrides: Fixture.overrides, mappings: Fixture.mappings)
        projection.activeTokens = PortfolioValuation.prepare(tokensToday, overrides: Fixture.overrides, mappings: Fixture.mappings)
        projection.positionGroups = AllPositionsSeamFixture.cards
        projection.positionMeta = Fixture.positions
        projection.overrides = Fixture.overrides
        projection.mappings = Fixture.mappings
        projection.watchlistCandidates = candidates
        projection.inactiveTokens = PortfolioValuation.prepare([inactiveToken], overrides: Fixture.overrides, mappings: Fixture.mappings)
        projection.accounts = [
            account("Main", Fixture.mainAccount),
            account("Cold", inactiveAccount, isActive: false),
            account("Empty", Fixture.uuid(9102))
        ]
        projection.historical = Fixture.historical
        return projection
    }

    private static let inactiveAccount = Fixture.uuid(9101)
    private static let inactiveToken = ValuationInput(
        tokenId: Fixture.uuid(9103),
        token: Fixture.token(Fixture.AssetID.eth, "ETH", "Ethereum", .major, coinGeckoId: "ethereum", amount: 5, usdValue: 1),
        position: PositionContext(positionId: Fixture.uuid(9104), positionType: .idle, accountId: inactiveAccount))

    private static func account(_ name: String, _ id: UUID, isActive: Bool = true) -> PortfolioAccountEntry {
        PortfolioAccountEntry(
            name: name,
            kind: .wallet,
            exchangeType: nil,
            group: "Family",
            lastSyncError: nil,
            analytics: PortfolioAnalyticsAccountInput(
                id: id,
                dataSource: .zerion,
                isActive: isActive,
                addresses: [PortfolioAnalyticsAddressInput(chain: nil, address: "0xa"), PortfolioAnalyticsAddressInput(chain: .base, address: "0xb")],
                implementations: []))
    }

    private static let settings = DashboardSettings(dashboard: .defaults, isHistoricalBackfillEnabled: true, watchlistIDs: Fixture.watchlistIDs)

    private static func revaluation(
        _ projection: PortfolioProjection = projection,
        rate: Decimal = 1,
        currency: FiatCurrency = .usd,
        liveChanges24h: [String: Decimal] = Fixture.liveChanges24h) -> PortfolioRevaluation {
        PortfolioValuator.compute(PortfolioValuationRequest(
            projection: projection,
            prices: PortfolioPriceInputs(
                livePricesUSD: Fixture.livePricesUSD,
                liveChanges24h: liveChanges24h,
                usdToDisplayRate: rate,
                currency: currency),
            settings: settings))
    }

    @Test(arguments: [(Decimal(1), FiatCurrency.usd), (Fixture.decimal("0.9"), FiatCurrency.eur)])
    func `every panel equals today's seam over today's context`(rate: Decimal, currency: FiatCurrency) {
        let output = Self.revaluation(rate: rate, currency: currency)

        let holdings = Fixture.context(rate: rate, inputs: Self.holdingsToday)
        let holdingsWithoutFractions = Fixture.context(rate: rate, inputs: Self.holdingsToday, liveChanges24h: [:])
        let tokensWithoutFractions = Fixture.context(rate: rate, inputs: Self.tokensToday, liveChanges24h: [:])
        // What the watchlist read on master: the token table under the default rules, with the live fractions.
        let watchlistToday = Fixture.context(rate: rate, inputs: Self.pollingToday)
        let overview = output.overview
        #expect(output.valued.headline == OverviewFeature.headline(holdings))
        #expect(output.valued.pricePollingIDs == OverviewFeature.pricePollingIDs(
            Fixture.context(rate: rate, inputs: Self.pollingToday, liveChanges24h: [:]),
            watchlistIDs: Fixture.watchlistIDs))
        #expect(overview.currencyCode == currency.displayCode)
        #expect(overview.summaryCards == OverviewSummaryCardsFeature.cards(holdingsWithoutFractions, categories: Self.projection.categories))
        for tab in OverviewPositionTab.allCases {
            #expect(overview.positionTabs[tab] == OverviewPositionProjection.tab(tab, context: holdings, positions: Fixture.positions), "\(tab)")
        }
        for mode in [TopAssetMode.assets, .category] {
            #expect(overview.topAssets[mode] == OverviewFeature.topAssets(mode, context: tokensWithoutFractions), "\(mode)")
        }
        #expect(overview.health == PortfolioHealthFeature.health(tokensWithoutFractions))
        #expect(overview.watchlistRows == OverviewFeature.watchlistRows(watchlistToday, assets: Self.candidates, watchlistIDs: Fixture.watchlistIDs))
    }

    /// Guards the oracle above: each list really differs where a panel could be fed the wrong one.
    @Test func `the fixture's lists differ where a wiring mistake would show`() {
        let holdings = Fixture.context(inputs: Self.holdingsToday, liveChanges24h: [:])
        let tokens = Fixture.context(inputs: Self.tokensToday, liveChanges24h: [:])
        let holdingsLive = Fixture.context(inputs: Self.holdingsToday)
        let tokensLive = Fixture.context(inputs: Self.tokensToday)
        let watchlistToday = Fixture.context(inputs: Self.pollingToday)

        #expect(OverviewSummaryCardsFeature.cards(holdings, categories: []) != OverviewSummaryCardsFeature.cards(tokens, categories: []))
        #expect(PortfolioHealthFeature.health(holdings) != PortfolioHealthFeature.health(tokens))
        #expect(
            OverviewFeature.topAssets(.assets, context: holdings) != OverviewFeature.topAssets(.assets, context: tokens),
            "the holdings leave out a token the table has")
        #expect(
            OverviewFeature.topAssets(.category, context: tokens)
                != OverviewFeature.topAssets(.category, context: Fixture.context(inputs: Self.pollingToday, liveChanges24h: [:])),
            "the store's DEGEN rule moves a category slice")
        #expect(
            OverviewPositionTab.allCases.contains { tab in
                OverviewPositionProjection.tab(tab, context: holdingsLive, positions: Fixture.positions)
                    != OverviewPositionProjection.tab(tab, context: tokensLive, positions: Fixture.positions)
            },
            "a tab fed the token table shows other groups")
        #expect(
            OverviewFeature.watchlistRows(holdingsLive, assets: Self.candidates, watchlistIDs: Fixture.watchlistIDs)
                != OverviewFeature.watchlistRows(watchlistToday, assets: Self.candidates, watchlistIDs: Fixture.watchlistIDs),
            "a watchlist fed the holdings misses a row the token table has")
        let summary = OverviewSummaryCardsFeature.cards(holdings, categories: [])
        #expect(
            summary != OverviewSummaryCardsFeature.cards(
                Fixture.context(inputs: Array(Fixture.inputs.dropFirst()), liveChanges24h: [:]),
                categories: []),
            "the store's DEGEN rule moves an idle bucket")
    }

    /// G1–G2: Exposure and the All Assets tabs against the contexts their views built on master: the
    /// token table without live fractions, with the store's rules for Exposure and Assets and the
    /// default ones for Platforms and Networks.
    @Test(arguments: [(Decimal(1), FiatCurrency.usd), (Fixture.decimal("0.9"), FiatCurrency.eur)])
    func `every page equals today's seam over today's context`(rate: Decimal, currency: FiatCurrency) {
        let output = Self.revaluation(rate: rate, currency: currency)
        let storeRules = Fixture.context(rate: rate, inputs: Self.tokensToday, liveChanges24h: [:])
        let defaultRules = Fixture.context(rate: rate, inputs: Self.pollingToday, liveChanges24h: [:])
        let pages = output.pages

        #expect(pages.currencyCode == currency.displayCode)
        #expect(pages.exposure == ExposureFeature.dashboard(storeRules))
        #expect(pages.assets == AllAssetsFeature.assets(storeRules))
        #expect(pages.platforms == AllAssetsFeature.platforms(defaultRules, protocolNames: AllAssetsSeamFixture.protocolNames))
        #expect(pages.networks == AllAssetsFeature.networks(defaultRules))
        #expect(pages.exposure.pollingIDs == ExposureFeature.dashboard(defaultRules).pollingIDs)
        #expect(pages.allPositions == AllPositionsFeature.page(
            Fixture.context(rate: rate, inputs: Self.holdingsToday, liveChanges24h: [:]),
            cards: AllPositionsSeamFixture.cards))
    }

    /// C5: every account's row, valued as the page valued all accounts' tokens in one list, and an
    /// inactive account's token in no other output.
    @Test(arguments: [(Decimal(1), FiatCurrency.usd), (Fixture.decimal("0.9"), FiatCurrency.eur)])
    func `account rows equal today's balances over every account`(rate: Decimal, currency: FiatCurrency) {
        let output = Self.revaluation(rate: rate, currency: currency)
        let today = AccountsFeature.balances(Fixture.context(
            rate: rate,
            inputs: Self.tokensToday + [Self.inactiveToken],
            liveChanges24h: [:]))
        let rows = output.pages.accounts

        #expect(rows.map(\.name) == ["Main", "Cold", "Empty"])
        #expect(rows.map(\.totalBalance) == [today[Fixture.mainAccount]?.balance, today[Self.inactiveAccount]?.balance, 0])
        #expect(rows.map(\.providerTotal) == [today[Fixture.mainAccount]?.providerTotal, rate, 0])
        #expect(rows[1].totalBalance == 15000 * rate)
        #expect(rows[1].isActive == false)
        #expect(rows.allSatisfy { $0.group == "Family" && $0.firstAddress == "0xa" })

        var withoutInactive = Self.projection
        withoutInactive.inactiveTokens = []
        var pages = Self.revaluation(withoutInactive, rate: rate, currency: currency)
        #expect(pages.pages.accounts != rows)
        pages.pages.accounts = rows
        #expect(pages == output, "an inactive token reached another output")
    }

    /// Guards the oracle above: the wrong list, rules or names would show.
    @Test func `the pages differ where a wiring mistake would show`() {
        let tokens = Fixture.context(inputs: Self.tokensToday, liveChanges24h: [:])
        let holdings = Fixture.context(inputs: Self.holdingsToday, liveChanges24h: [:])
        let defaultRules = Fixture.context(inputs: Self.pollingToday, liveChanges24h: [:])

        #expect(ExposureFeature.dashboard(tokens) != ExposureFeature.dashboard(holdings))
        #expect(ExposureFeature.dashboard(tokens) != ExposureFeature.dashboard(defaultRules), "DEGEN's rule moves a category")
        #expect(AllAssetsFeature.assets(tokens) != AllAssetsFeature.assets(holdings))
        #expect(AllAssetsFeature.assets(tokens).rows.map(\.portfolioCategory) != AllAssetsFeature.assets(defaultRules).rows.map(\.portfolioCategory))
        #expect(AllAssetsFeature.networks(tokens) != AllAssetsFeature.networks(holdings))
        #expect(AllAssetsFeature.platforms(tokens) != AllAssetsFeature.platforms(tokens, protocolNames: AllAssetsSeamFixture.protocolNames))
    }

    /// G2: over one list, every page's total is the Overview headline.
    @Test func `every page's total equals the headline`() {
        var projection = Self.projection
        projection.holdings = projection.activeTokens
        let output = PortfolioValuator.compute(PortfolioValuationRequest(
            projection: projection,
            prices: PortfolioPriceInputs(
                livePricesUSD: Fixture.livePricesUSD,
                liveChanges24h: Fixture.liveChanges24h,
                usdToDisplayRate: 1,
                currency: .usd),
            settings: Self.settings))
        let total = output.valued.headline.total

        #expect(total != 0)
        #expect(output.pages.exposure.summary.netTotal == total)
        #expect(output.pages.assets.total == total)
        #expect(output.pages.platforms.total == total)
        #expect(output.pages.networks.total == total)
        #expect(output.pages.allPositions.typeOptions.first?.total == total)
    }

    /// The cards, the donut and health show no 24h figure, so they are valued with the live
    /// fractions and still don't move when only the fractions do.
    @Test func `a change to the live fractions alone leaves the cards, donut and health equal`() {
        let before = Self.revaluation().overview
        var fractions = Fixture.liveChanges24h
        for key in fractions.keys {
            fractions[key] = -(fractions[key] ?? 0)
        }

        let after = Self.revaluation(liveChanges24h: fractions).overview

        #expect(after.summaryCards == before.summaryCards)
        #expect(after.topAssets == before.topAssets)
        #expect(after.health == before.health)
        #expect(Self.revaluation(liveChanges24h: fractions).pages == Self.revaluation().pages, "no page shows a 24h change")
        #expect(after.positionTabs != before.positionTabs, "the tabs show a 24h change")
        #expect(after.watchlistRows != before.watchlistRows, "the watchlist shows a 24h change")
    }

    /// One valuation per list feeds every seam over it; each seam gives what it gave valuing alone.
    @Test func `a memoized context gives every seam today's output`() {
        let plain = Fixture.context()
        let memoized = plain.memoized()

        #expect(OverviewFeature.headline(memoized) == OverviewFeature.headline(plain))
        #expect(OverviewSummaryCardsFeature.cards(memoized, categories: []) == OverviewSummaryCardsFeature.cards(plain, categories: []))
        #expect(OverviewFeature.topAssets(.assets, context: memoized) == OverviewFeature.topAssets(.assets, context: plain))
        #expect(PortfolioHealthFeature.health(memoized) == PortfolioHealthFeature.health(plain))
        #expect(OverviewFeature.watchlistRows(memoized, assets: Self.candidates, watchlistIDs: Fixture.watchlistIDs)
            == OverviewFeature.watchlistRows(plain, assets: Self.candidates, watchlistIDs: Fixture.watchlistIDs))
        #expect(OverviewFeature.pricePollingIDs(memoized, watchlistIDs: []) == OverviewFeature.pricePollingIDs(plain, watchlistIDs: []))
        for tab in OverviewPositionTab.allCases {
            #expect(
                OverviewPositionProjection.tab(tab, context: memoized, positions: Fixture.positions)
                    == OverviewPositionProjection.tab(tab, context: plain, positions: Fixture.positions),
                "\(tab)")
        }
    }

    private static func recategorized(_ input: ValuationInput, as category: PortfolioCategorySnapshot) -> ValuationInput {
        let token = input.token
        return ValuationInput(
            tokenId: input.tokenId,
            token: TokenEntry(
                assetId: token.assetId,
                symbol: token.symbol,
                name: token.name,
                category: token.category,
                portfolioCategory: category,
                coinGeckoId: token.coinGeckoId,
                onchainIdentity: token.onchainIdentity,
                role: token.role,
                amount: token.amount,
                usdValue: token.usdValue,
                logoURL: token.logoURL,
                syncedAt: token.syncedAt),
            position: input.position)
    }
}

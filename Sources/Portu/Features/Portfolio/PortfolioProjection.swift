import Foundation
import PortuCore

/// The active portfolio as values, built off the main actor by `PortfolioProjector` once per data
/// change (#123). It holds no model, so it outlives the rows it was built from, and nothing in it
/// depends on a price, the display currency or the dashboard settings.
struct PortfolioProjection: Equatable, Sendable {
    /// The active accounts' inputs, position by position in fetch order, categorized with the
    /// store's rules and prepared (mapped and overridden): the headline, the summary cards, the
    /// position tabs and All Positions.
    var holdings: [PreparedValuationInput]
    /// The same tokens in token fetch order, each carrying its sync-time value: what polling ranks,
    /// and the watchlist, the donut and health. Unranked. Polling and the watchlist read no
    /// category, so the store's rules leave them as the default rules did.
    var activeTokens: [PreparedValuationInput]
    /// The inactive accounts' tokens, for their balances on Accounts. Nothing else may count them.
    var inactiveTokens: [PreparedValuationInput]
    /// One card per active position, including a position with no token.
    var positionGroups: [AllPositionsCardInfo]
    /// Every active position's title, type and chain, for the position tabs.
    var positionMeta: [UUID: OverviewPositionMeta]
    var assets: [UUID: PortfolioAssetEntry]
    /// Every account, active or not, in fetch order: the Accounts page, and Performance's picker and
    /// analytics scope.
    var accounts: [PortfolioAccountEntry]
    var overrides: [TokenPricingOverrideSnapshot]
    var mappings: [TokenIdentityMappingSnapshot]
    /// The store's categories, or the defaults when it has none: the summary cards' majors label.
    var categories: [PortfolioCategorySnapshot]
    /// Every asset with a CoinGecko ID (the override's first), in fetch order: what the watchlist
    /// can add and how a watched coin finds its asset.
    var watchlistCandidates: [OverviewAssetCandidate]
    /// The recent-window USD closes and fractions, as `HistoricalMarketPricesFeature.prices` builds them.
    var historical: HistoricalMarketPrices
}

/// An asset as stored: overrides are not applied.
struct PortfolioAssetEntry: Equatable, Sendable {
    let symbol: String
    let name: String
    let category: AssetCategory
    /// `category` and `symbol` under the store's categories and rules.
    let portfolioCategory: PortfolioCategorySnapshot
    let coinGeckoId: String?
    let onchainIdentity: OnchainTokenIdentity?
    let logoURL: String?
    let isVerified: Bool
}

struct PortfolioAccountEntry: Equatable, Sendable, Identifiable {
    let name: String
    let kind: AccountKind
    let exchangeType: ExchangeType?
    let group: String?
    let lastSyncError: String?
    let analytics: PortfolioAnalyticsAccountInput

    var id: UUID {
        analytics.id
    }

    var isActive: Bool {
        analytics.isActive
    }

    /// The addresses and token identities are distinct and sorted: relationship order varies between
    /// builds, and an order change alone must not make two projections unequal.
    static func entries(_ accounts: [Account], addresses: [WalletAddress], tokens: [PositionToken]) -> [PortfolioAccountEntry] {
        var addressesByAccount: [UUID: Set<PortfolioAnalyticsAddressInput>] = [:]
        for address in addresses {
            guard let accountID = address.account?.id else { continue }
            addressesByAccount[accountID, default: []].insert(
                PortfolioAnalyticsAddressInput(chain: address.chain, address: address.address))
        }
        var identitiesByAccount: [UUID: Set<OnchainTokenIdentity>] = [:]
        for token in tokens {
            guard
                let accountID = token.position?.account?.id,
                let identity = OnchainTokenIdentity(
                    chain: token.asset?.upsertChain,
                    contractAddress: token.asset?.upsertContract)
            else { continue }
            identitiesByAccount[accountID, default: []].insert(identity)
        }
        return accounts.map { account in
            PortfolioAccountEntry(
                name: account.name,
                kind: account.kind,
                exchangeType: account.exchangeType,
                group: account.group,
                lastSyncError: account.lastSyncError,
                analytics: PortfolioAnalyticsAccountInput(
                    id: account.id,
                    dataSource: account.dataSource,
                    isActive: account.isActive,
                    addresses: addressesByAccount[account.id, default: []].sorted {
                        ($0.chain?.rawValue ?? "", $0.address) < ($1.chain?.rawValue ?? "", $1.address)
                    },
                    implementations: identitiesByAccount[account.id, default: []].sorted {
                        $0.canonicalPriceID < $1.canonicalPriceID
                    }))
        }
    }
}

extension PortfolioProjection {
    /// The active positions' protocol names, by position ID.
    var protocolNames: [UUID: String] {
        Dictionary(
            positionGroups.compactMap { card in card.protocolName.map { (card.id, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// The valuation context of `inputs`, one of this projection's token lists or a part of one.
    func context(
        _ inputs: [PreparedValuationInput],
        prices: PortfolioPriceInputs,
        settings: TokenDashboardSettings) -> ValuationContext {
        .prepared(
            inputs,
            overrides: overrides,
            mappings: mappings,
            settings: settings,
            usdToDisplayRate: prices.usdToDisplayRate,
            prices: ValuationPriceInputs(
                livePricesUSD: prices.livePricesUSD,
                liveChanges24h: prices.liveChanges24h,
                historical: historical))
    }
}

/// What a build depends on besides the store.
struct PortfolioProjectionRequest: Equatable, Sendable {
    var isHistoricalBackfillEnabled: Bool
    var now: Date
}

extension PortfolioProjection {
    /// Projects the store's rows. `positions`, `tokens` and `assets` keep their fetch order, which
    /// decides the headline's input order, polling's tie-break and the order labels are taken in.
    init(
        positions: [Position],
        tokens: [PositionToken],
        assets: [Asset],
        accounts: [Account],
        addresses: [WalletAddress],
        overrides: [TokenPricingOverride],
        mappings: [TokenIdentityMapping],
        categoryResolver: PortfolioCategoryResolver,
        historicalRows: [HistoricalPricePoint],
        request: PortfolioProjectionRequest) {
        let overrideSnapshots = overrides.map(TokenPricingOverrideSnapshot.init)
        let mappingSnapshots = mappings.map(TokenIdentityMappingSnapshot.init)
        let headline = ActivePortfolioProjection(positions, categoryResolver: categoryResolver)
        self.init(
            holdings: PortfolioValuation.prepare(headline.inputs, overrides: overrideSnapshots, mappings: mappingSnapshots),
            activeTokens: PortfolioValuation.prepare(
                ValuationInput.activeAccounts(tokens, categoryResolver: categoryResolver),
                overrides: overrideSnapshots,
                mappings: mappingSnapshots),
            inactiveTokens: PortfolioValuation.prepare(
                ValuationInput.allAccounts(
                    tokens.filter { $0.position?.account?.isActive == false },
                    categoryResolver: categoryResolver),
                overrides: overrideSnapshots,
                mappings: mappingSnapshots),
            positionGroups: headline.cards,
            positionMeta: Dictionary(
                positions.lazy.filter { $0.account?.isActive == true }.map { ($0.id, OverviewPositionMeta($0)) },
                uniquingKeysWith: { first, _ in first }),
            assets: Dictionary(assets.map { asset in
                (asset.id, PortfolioAssetEntry(
                    symbol: asset.symbol,
                    name: asset.name,
                    category: asset.category,
                    portfolioCategory: categoryResolver.resolve(symbol: asset.symbol, legacyCategory: asset.category),
                    coinGeckoId: asset.coinGeckoId,
                    onchainIdentity: OnchainTokenIdentity(chain: asset.upsertChain, contractAddress: asset.upsertContract),
                    logoURL: asset.logoURL,
                    isVerified: asset.isVerified))
            }, uniquingKeysWith: { first, _ in first }),
            accounts: PortfolioAccountEntry.entries(accounts, addresses: addresses, tokens: tokens),
            overrides: overrideSnapshots,
            mappings: mappingSnapshots,
            categories: categoryResolver.categories,
            watchlistCandidates: OverviewAssetCandidate.fromAssets(assets, overrides: overrideSnapshots),
            historical: HistoricalMarketPricesFeature.prices(
                from: historicalRows,
                isBackfillEnabled: request.isHistoricalBackfillEnabled,
                now: request.now))
    }
}

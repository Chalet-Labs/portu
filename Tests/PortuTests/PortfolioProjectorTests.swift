import Foundation
@testable import Portu
import PortuCore
import SwiftData
import Testing

/// The projector against today's in-view pipeline (#123, spec P1–P4, B2; #124 PR 1). One in-memory
/// store holds an active wallet (ETH idle, a manually priced and an ignored token, a mapped onchain
/// token, an empty lending position), an inactive wallet (BTC), the user's categories with a DEGEN →
/// Stablecoins rule, and historical rows inside and outside the window, USD and CHF.
@MainActor
struct PortfolioProjectorTests {
    private typealias Fixture = PortfolioValuationFixture

    /// 2025-10-06 12:00 UTC: the window starts 2025-10-04.
    private static let now = Fixture.noon(0)
    private static let degenContract = "0xde9e000000000000000000000000000000000de9"

    @Test func `the projection equals today's in-view pipeline`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container)

        let context = store.container.mainContext
        let positions = try context.fetch(FetchDescriptor<Position>())
        let tokens = try context.fetch(FetchDescriptor<PositionToken>())
        let assets = try context.fetch(FetchDescriptor<Asset>())
        let overrides = try context.fetch(FetchDescriptor<TokenPricingOverride>()).map(TokenPricingOverrideSnapshot.init)
        let mappings = try context.fetch(FetchDescriptor<TokenIdentityMapping>()).map(TokenIdentityMappingSnapshot.init)
        let resolver = try PortfolioCategoryResolver.live(
            categories: context.fetch(FetchDescriptor<PortfolioCategory>(sortBy: [
                SortDescriptor(\PortfolioCategory.sortOrder), SortDescriptor(\PortfolioCategory.name)
            ])),
            rules: context.fetch(FetchDescriptor<CategorySymbolRule>(sortBy: [SortDescriptor(\CategorySymbolRule.normalizedSymbol)])))
        let headline = ActivePortfolioProjection(positions, categoryResolver: resolver)
        let windowStart = MarketPrices.closeWindowStart(now: Self.now)
        let rows = try context.fetch(FetchDescriptor<HistoricalPricePoint>(
            predicate: #Predicate { $0.day >= windowStart },
            sortBy: [SortDescriptor(\HistoricalPricePoint.day), SortDescriptor(\HistoricalPricePoint.coinGeckoId)]))

        #expect(resolver != .defaults, "the store's categories must differ from the defaults")
        #expect(projection.holdings == PortfolioValuation.prepare(headline.inputs, overrides: overrides, mappings: mappings))
        #expect(projection.positionGroups == headline.cards)
        #expect(projection.activeTokens == PortfolioValuation.prepare(
            ValuationInput.activeAccounts(tokens, categoryResolver: resolver),
            overrides: overrides,
            mappings: mappings))
        #expect(projection.inactiveTokens == PortfolioValuation.prepare(
            ValuationInput.allAccounts(tokens.filter { $0.position?.account?.isActive == false }, categoryResolver: resolver),
            overrides: overrides,
            mappings: mappings))
        #expect(projection.inactiveTokens.map(\.input.token.symbol) == ["BTC"])
        #expect(projection.categories == resolver.categories)
        #expect(projection.watchlistCandidates == OverviewAssetCandidate.fromAssets(assets, overrides: overrides))
        #expect(projection.historical == HistoricalMarketPricesFeature.prices(from: rows, isBackfillEnabled: true, now: Self.now))
        #expect(projection.overrides == overrides)
        #expect(projection.mappings == mappings)
    }

    /// Every active position has an entry, including the lending one with no token, titled by its
    /// protocol and else by its account; the inactive wallet's position has none.
    @Test func `the position metadata holds every active position's title, type and chain`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container)

        let positions = try store.container.mainContext.fetch(FetchDescriptor<Position>())
        let wallet = try #require(positions.first { $0.positionType == .idle && $0.account?.id == store.activeID })
        let lending = try #require(positions.first { $0.positionType == .lending })
        #expect(positions.count == 3, "the inactive wallet's position is in the store")
        #expect(projection.positionMeta == [
            wallet.id: OverviewPositionMeta(id: wallet.id, title: "Active Wallet", positionType: .idle, chain: .ethereum),
            lending.id: OverviewPositionMeta(id: lending.id, title: "Aave V3", positionType: .lending, chain: nil)
        ])
    }

    /// With no category in the store the resolver falls back to the defaults, and the majors label
    /// reads the defaults' names, not the generic "Majors".
    @Test func `an empty category table yields the default categories`() async throws {
        let container = try ModelContainerFactory().makeInMemory()

        let projection = try await Self.build(container)

        #expect(projection.categories == PortfolioCategoryResolver.defaults.categories)
        #expect(OverviewSummaryLabels.majorCategoryTitle(categories: projection.categories) != OverviewSummaryLabels.genericMajorsTitle)
    }

    @Test func `watchlist candidates follow the coin gecko override and skip assets without an id`() async throws {
        let store = try Self.seededStore()
        let context = store.container.mainContext
        let degen = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "DEGEN" })
        context.insert(TokenPricingOverride(assetId: degen.id, coinGeckoIdOverride: " Degen-Base "))
        try context.save()

        let projection = try await Self.build(store.container)

        let ids = Dictionary(uniqueKeysWithValues: projection.watchlistCandidates.map { ($0.symbol, $0.coinGeckoId) })
        #expect(ids["DEGEN"] == "degen-base", "the override gives the onchain asset a coin")
        #expect(ids["ETH"] == "ethereum")
        #expect(ids["BTC"] == "bitcoin", "an inactive account's asset is still a candidate")
    }

    @Test func `the projection holds the store's categories, mappings and overrides already resolved`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container)

        let bySymbol = Dictionary(uniqueKeysWithValues: projection.holdings.map { ($0.input.token.symbol, $0) })
        #expect(bySymbol["DEGEN"]?.input.token.portfolioCategory.name == "Stablecoins", "the store's DEGEN rule applies to holdings")
        #expect(bySymbol["DEGEN"]?.priceID == "degen-base", "the identity mapping is applied")
        #expect(bySymbol["MNL"]?.priceID == nil, "a manual price needs no price ID")
        #expect(bySymbol["MNL"]?.override?.manualPriceUSD == 7)
        #expect(bySymbol["SCAM"]?.override?.isIgnored == true)
        let tokenDegen = projection.activeTokens.first { $0.input.token.symbol == "DEGEN" }
        #expect(tokenDegen?.input.token.portfolioCategory.name == "Stablecoins", "active tokens use the store's rules too")
        #expect(tokenDegen?.input.token.usdValue == 95, "active tokens carry their sync-time value")
    }

    @Test func `inactive accounts are excluded from every list but the account index`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container)

        let symbols = Set(projection.holdings.map(\.input.token.symbol) + projection.activeTokens.map(\.input.token.symbol))
        #expect(!symbols.contains("BTC"))
        #expect(symbols == ["ETH", "MNL", "SCAM", "DEGEN"])
        #expect(projection.positionGroups.count == 2, "the active wallet and its empty lending position")
        #expect(projection.accounts.first { $0.id == store.inactiveID }?.isActive == false)
        #expect(projection.accounts.first { $0.id == store.inactiveID }?.name == "Old Wallet")
        #expect(projection.accounts.first { $0.id == store.activeID }?.isActive == true)
        #expect(projection.assets.count == 5, "every asset, held or not")
        #expect(projection.assets.values.contains { $0.symbol == "BTC" && $0.coinGeckoId == "bitcoin" })
    }

    /// J2: the accounts carry what Performance built from the models, in the picker's fetch order.
    /// The analytics inputs are distinct and sorted; the scope factory reads them as sets.
    @Test func `accounts keep fetch order and carry their analytics inputs`() async throws {
        let store = try Self.seededStore()
        let context = store.container.mainContext
        let active = try #require(context.fetch(FetchDescriptor<Account>()).first { $0.id == store.activeID })
        for (chain, address) in [(Chain?.some(.solana), "So1"), (nil, "0xb"), (nil, "0xa"), (.solana, "So1"), (.base, "0xa")] {
            context.insert(WalletAddress(chain: chain, address: address, account: active))
        }
        let wrapped = Asset(
            symbol: "ARBX",
            name: "Arb X",
            upsertChain: .arbitrum,
            upsertContract: "0x00000000000000000000000000000000000000aa",
            category: .other)
        context.insert(wrapped)
        for usdValue in [Decimal(1), 2] {
            context.insert(Position(
                positionType: .staking,
                chain: .arbitrum,
                tokens: [PositionToken(role: .balance, amount: 1, usdValue: usdValue, asset: wrapped)],
                account: active,
                syncedAt: Fixture.noon(-1)))
        }
        try context.save()

        let projection = try await Self.build(store.container)

        #expect(try projection.accounts.map(\.id) == context.fetch(FetchDescriptor<Account>()).map(\.id))
        let entry = try #require(projection.accounts.first { $0.id == store.activeID })
        #expect(entry.analytics.id == store.activeID)
        #expect(entry.analytics.dataSource == .zerion)
        #expect(entry.analytics.isActive)
        #expect(entry.analytics.addresses == [
            PortfolioAnalyticsAddressInput(chain: nil, address: "0xa"),
            PortfolioAnalyticsAddressInput(chain: nil, address: "0xb"),
            PortfolioAnalyticsAddressInput(chain: .base, address: "0xa"),
            PortfolioAnalyticsAddressInput(chain: .solana, address: "So1")
        ])
        let identities = active.positions.flatMap(\.tokens).compactMap {
            OnchainTokenIdentity(chain: $0.asset?.upsertChain, contractAddress: $0.asset?.upsertContract)
        }
        #expect(identities.count == 3, "two tokens share one contract")
        #expect(entry.analytics.implementations == Set(identities).sorted { $0.canonicalPriceID < $1.canonicalPriceID })
        let inactive = try #require(projection.accounts.first { $0.id == store.inactiveID })
        #expect(inactive.analytics == PortfolioAnalyticsAccountInput(
            id: store.inactiveID, dataSource: .zerion, isActive: false, addresses: [], implementations: []))
    }

    /// C5, D1: what the Accounts rows and Asset Detail's sidebar show of a stored account and asset.
    @Test func `accounts and assets carry the fields their pages show`() async throws {
        let store = try Self.seededStore()
        let context = store.container.mainContext
        let kraken = Account(name: "Kraken", kind: .exchange, exchangeType: .kraken, dataSource: .exchange, group: "Trading")
        kraken.lastSyncError = "bad key"
        context.insert(kraken)
        let degen = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "DEGEN" })
        degen.isVerified = true
        degen.logoURL = "degen.png"
        try context.save()

        let projection = try await Self.build(store.container)

        let entry = try #require(projection.accounts.first { $0.id == kraken.id })
        #expect(entry.kind == .exchange)
        #expect(entry.exchangeType == .kraken)
        #expect(entry.group == "Trading")
        #expect(entry.lastSyncError == "bad key")
        let asset = try #require(projection.assets[degen.id])
        #expect(asset.portfolioCategory.name == "Stablecoins", "the store's DEGEN rule")
        #expect(asset.onchainIdentity == OnchainTokenIdentity(chain: .degen, contractAddress: Self.degenContract))
        #expect(asset.isVerified)
        #expect(asset.logoURL == "degen.png")
    }

    @Test func `the historical book keeps usd rows in the window and drops the rest`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container)

        #expect(projection.historical.closesUSD["ethereum"]?.price == 3000)
        #expect(projection.historical.closesUSD["ethereum"]?.day == Fixture.day(0))
        #expect(projection.historical.changes24h["ethereum"] == Fixture.decimal("0.2"), "3000 over yesterday's 2500")
        #expect(projection.historical.closesUSD["chainlink"] == nil, "a CHF row is dropped, never converted")
        #expect(projection.historical.closesUSD["bitcoin"] == nil, "a row before the window is left out")
    }

    @Test func `with backfill disabled the historical book is empty`() async throws {
        let store = try Self.seededStore()

        let projection = try await Self.build(store.container, isBackfillEnabled: false)

        #expect(projection.historical == .empty)
        #expect(!projection.holdings.isEmpty)
    }

    @Test func `a category rule change shows in the next build`() async throws {
        let store = try Self.seededStore()
        let context = store.container.mainContext
        let before = try await Self.build(store.container)

        for rule in try context.fetch(FetchDescriptor<CategorySymbolRule>()) where rule.normalizedSymbol == "DEGEN" {
            context.delete(rule)
        }
        try context.save()
        let after = try await Self.build(store.container)

        let category = { (projection: PortfolioProjection) in
            projection.holdings.first { $0.input.token.symbol == "DEGEN" }?.input.token.portfolioCategory.name
        }
        #expect(category(before) == "Stablecoins")
        #expect(category(after) != "Stablecoins")
        #expect(before != after)
    }

    @Test func `two builds from unchanged rows are equal`() async throws {
        let store = try Self.seededStore()

        let first = try await Self.build(store.container)
        let second = try await Self.build(store.container)

        #expect(first == second)
    }

    @Test func `the projection outlives deletion of its source models`() async throws {
        let store = try Self.seededStore()
        let projection = try await Self.build(store.container)
        let context = store.container.mainContext

        for position in try context.fetch(FetchDescriptor<Position>()) {
            context.delete(position)
        }
        try context.save()

        #expect(projection.holdings.map(\.input.token.symbol).sorted() == ["DEGEN", "ETH", "MNL", "SCAM"])
        #expect(projection.positionGroups.count == 2)
        #expect(Set(projection.positionMeta.values.map(\.title)) == ["Active Wallet", "Aave V3"])
    }

    @Test func `the client factory keeps the projector off the main thread`() async throws {
        let store = try Self.seededStore()
        let projector = await PortfolioProjectorClient.makeProjector(modelContainer: store.container)

        #expect(await projector.isExecutingOnMainThread() == false)
    }

    /// Production keeps one projector, and so one model context, for the app's life
    /// (`PortfolioProjectorClient.live`). Edits other contexts save to rows it has already read
    /// must show in its next build: an account turned off, a manual price changed, an asset renamed.
    @Test func `one long lived projector sees rows another context updates`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PortfolioProjectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.seededStore(at: directory.appendingPathComponent("Portu.store"))
        let client = PortfolioProjectorClient.live(modelContainer: store.container)
        let request = PortfolioProjectionRequest(isHistoricalBackfillEnabled: true, now: Self.now)
        let before = try await client.build(request)

        let context = store.container.mainContext
        let accounts = try context.fetch(FetchDescriptor<Account>())
        try #require(accounts.first { $0.id == store.activeID }).isActive = false
        try #require(accounts.first { $0.id == store.inactiveID }).isActive = true
        try #require(context.fetch(FetchDescriptor<TokenPricingOverride>()).first { $0.manualPriceUSD != nil }).manualPriceUSD = 9
        try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "BTC" }).symbol = "XBT"
        try context.save()
        let after = try await client.build(request)

        #expect(Set(before.holdings.map(\.input.token.symbol)) == ["ETH", "MNL", "SCAM", "DEGEN"])
        #expect(after.holdings.map(\.input.token.symbol) == ["XBT"], "the account switch and the rename are seen")
        #expect(after.accounts.first { $0.id == store.activeID }?.isActive == false)
        #expect(after.overrides.contains { $0.manualPriceUSD == 9 })
    }

    // MARK: - Fixture

    private static func build(_ container: ModelContainer, isBackfillEnabled: Bool = true) async throws -> PortfolioProjection {
        let projector = await PortfolioProjectorClient.makeProjector(modelContainer: container)
        return try await projector.build(PortfolioProjectionRequest(isHistoricalBackfillEnabled: isBackfillEnabled, now: now))
    }

    struct Store {
        let container: ModelContainer
        let activeID: UUID
        let inactiveID: UUID
    }

    /// The seeded store, in memory, or in an SQLite file at `url` as production keeps it.
    private static func seededStore(at url: URL? = nil) throws -> Store {
        let container = if let url {
            try ModelContainer(
                for: ModelContainerFactory.schema,
                configurations: [ModelConfiguration(schema: ModelContainerFactory.schema, url: url)])
        } else {
            try ModelContainerFactory().makeInMemory()
        }
        let context = container.mainContext
        try PortfolioCategorySeeder.seedIfNeeded(in: context)

        let eth = Asset(symbol: "ETH", name: "Ethereum", coinGeckoId: "ethereum", category: .major)
        let manual = Asset(symbol: "MNL", name: "Manual", coinGeckoId: "manual-coin", category: .other)
        let scam = Asset(symbol: "SCAM", name: "Scam", coinGeckoId: "scam", category: .meme)
        let degen = Asset(symbol: "DEGEN", name: "Degen", upsertChain: .degen, upsertContract: degenContract, category: .meme)
        let btc = Asset(symbol: "BTC", name: "Bitcoin", coinGeckoId: "bitcoin", category: .major)
        let active = Account(name: "Active Wallet", kind: .wallet, dataSource: .zerion)
        let inactive = Account(name: "Old Wallet", kind: .wallet, dataSource: .zerion, isActive: false)
        let syncedAt = Fixture.noon(-1)
        active.positions = [
            Position(
                positionType: .idle,
                chain: .ethereum,
                netUSDValue: 6000,
                tokens: [
                    PositionToken(role: .balance, amount: 2, usdValue: 5800, asset: eth),
                    PositionToken(role: .balance, amount: 10, usdValue: 50, asset: manual),
                    PositionToken(role: .balance, amount: 1000, usdValue: 10, asset: scam),
                    PositionToken(role: .balance, amount: 10000, usdValue: 95, asset: degen)
                ],
                account: active,
                syncedAt: syncedAt),
            Position(positionType: .lending, protocolId: "aave-v3", protocolName: "Aave V3", account: active, syncedAt: syncedAt)
        ]
        inactive.positions = [
            Position(
                positionType: .idle,
                chain: .ethereum,
                netUSDValue: 60000,
                tokens: [PositionToken(role: .balance, amount: 1, usdValue: 60000, asset: btc)],
                account: inactive,
                syncedAt: syncedAt)
        ]
        for model in [eth, manual, scam, degen, btc] {
            context.insert(model)
        }
        context.insert(active)
        context.insert(inactive)
        context.insert(TokenIdentityMapping(chain: .degen, contractAddress: degenContract, coinGeckoId: "degen-base"))
        context.insert(TokenPricingOverride(assetId: manual.id, manualPriceUSD: 7))
        context.insert(TokenPricingOverride(assetId: scam.id, isIgnored: true))
        let stablecoins = try #require(try context.fetch(FetchDescriptor<PortfolioCategory>()).first { $0.name == "Stablecoins" })
        context.insert(CategorySymbolRule(normalizedSymbol: "DEGEN", category: stablecoins))
        context.insert(HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(0), currency: .usd, price: 3000))
        context.insert(HistoricalPricePoint(coinGeckoId: "ethereum", day: Fixture.day(-1), currency: .usd, price: 2500))
        context.insert(HistoricalPricePoint(coinGeckoId: "chainlink", day: Fixture.day(0), currency: .chf, price: 12))
        context.insert(HistoricalPricePoint(coinGeckoId: "bitcoin", day: Fixture.day(-5), currency: .usd, price: 60000))
        try context.save()
        return Store(container: container, activeID: active.id, inactiveID: inactive.id)
    }
}

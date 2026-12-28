import AppKit
import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Testing

/// The Tokens tab rendered over an in-memory store and read back as text (S8, T4, U4). The seeded
/// store holds ETH (idle, live 3050) and an Aave V3 USDC supply and borrow (live 1).
extension ViewRenderSmokeTests {
    /// The Settings window is a scene of its own and takes its closes from the read model. CLS has no live price and no sync value, so a
    /// today's close is its only possible source. The real root is hosted, on the Tokens tab.
    @Test(.renderedTextReadable) func `the settings window values a token from its close`() async throws {
        let container = try ModelContainerFactory().makeInMemory()
        let today = HistoricalPriceCalendar.utcStartOfDay(for: .now)
        let asset = Asset(symbol: "CLS", name: "Close Coin", coinGeckoId: "close-coin", category: .other)
        let account = Account(name: "Close Wallet", kind: .wallet, dataSource: .zerion)
        container.mainContext.insert(asset)
        container.mainContext.insert(account)
        container.mainContext.insert(Position(
            positionType: .idle,
            chain: .ethereum,
            tokens: [PositionToken(role: .balance, amount: 2, usdValue: 0, asset: asset)],
            account: account,
            syncedAt: today.addingTimeInterval(-86400)))
        container.mainContext.insert(HistoricalPricePoint(coinGeckoId: "close-coin", day: today, currency: .usd, price: 20))
        try container.mainContext.save()
        let store = Self.sliceStore(
            projector: .live(modelContainer: container),
            now: .now,
            settings: DashboardSettings(dashboard: .defaults, isHistoricalBackfillEnabled: true, watchlistIDs: []))
        let value = TokenSettingsFormat.currency(36, currency: .eur)

        try await Self.built(store)
        let texts = try await tokenSettingsTexts(
            store,
            container: container,
            until: { $0.contains("CLS") },
            view: { SettingsView(store: $0, secretStore: InMemorySecretStore(), initialTab: .tokens) })

        #expect(texts.contains("CLS"), "\(texts)")
        #expect(texts.contains(value), "\(texts)")
        #expect(Array(texts.drop { $0 != "CLS" }).contains(TokenPricingSource.close.rawValue), "\(texts)")
    }

    /// S8 and T4: an ignored asset stays listed, greyed, with its Ignored badge, "—" as its source and
    /// no value. ETH sorts last, as it has no value.
    @Test(.renderedTextReadable) func `an ignored token settings row is listed with no value`() async throws {
        let container = try makeContainer()
        let eth = try #require(container.mainContext.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "ETH" })
        container.mainContext.insert(TokenPricingOverride(assetId: eth.id, isIgnored: true))
        try container.mainContext.save()

        let texts = try await tokenSettingsTexts(over: container)
        let ethRow = Self.rowTexts(texts, symbol: "ETH")

        #expect(ethRow.first == "ETH", "\(texts)")
        #expect(ethRow.contains(TokenRowLabels.ignored), "\(texts)")
        #expect(ethRow.contains("—"), "\(texts)")
        #expect(!ethRow.contains { $0.hasPrefix(Self.currencyPrefix) }, "\(ethRow)")
    }

    /// U4: a reward-only asset carries the Not counted badge, and the counts bar a Not counted chip.
    /// Its value line shows the reward's own value, 5 × $1 (S8 as amended), above the reward's amount,
    /// 5, not 0; the muting is a colour, which the text tree does not carry.
    @Test(.renderedTextReadable) func `a reward-only token settings row is marked not counted`() async throws {
        let container = try makeContainer()
        let account = try #require(container.mainContext.fetch(FetchDescriptor<Account>()).first)
        let reward = Asset(symbol: "RWD", name: "Reward Coin", coinGeckoId: "usd-coin", category: .other)
        container.mainContext.insert(reward)
        container.mainContext.insert(Position(
            positionType: .staking,
            chain: .ethereum,
            protocolId: "lido",
            protocolName: "Lido",
            tokens: [PositionToken(role: .reward, amount: 5, usdValue: 5, asset: reward)],
            account: account,
            syncedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)))
        try container.mainContext.save()

        let texts = try await tokenSettingsTexts(over: container)
        let rewardRow = Self.rowTexts(texts, symbol: "RWD")

        #expect(rewardRow.first == "RWD", "\(texts)")
        #expect(rewardRow.contains(TokenRowLabels.notCounted), "\(texts)")
        #expect(rewardRow.contains(TokenSettingsFormat.currency(5, currency: .default)), "\(rewardRow)")
        #expect(rewardRow.contains(TokenSettingsFormat.decimal(5)), "\(rewardRow)")
        #expect(texts.count { $0 == TokenRowLabels.notCounted } == 2, "\(texts)")
    }

    /// U4: a counted, unpriced row shows its Unpriced caption and no value. NOPE has no price ID and
    /// no sync value, so it sorts last, after ETH and USDC.
    @Test(.renderedTextReadable) func `an unpriced token settings row shows no value`() async throws {
        let container = try makeContainer()
        let account = try #require(container.mainContext.fetch(FetchDescriptor<Account>()).first)
        let unpriced = Asset(symbol: "NOPE", name: "No Price", category: .other)
        container.mainContext.insert(unpriced)
        container.mainContext.insert(Position(
            positionType: .idle,
            chain: .ethereum,
            tokens: [PositionToken(role: .balance, amount: 1, usdValue: 0, asset: unpriced)],
            account: account,
            syncedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)))
        try container.mainContext.save()

        let texts = try await tokenSettingsTexts(over: container)
        let unpricedRow = Self.rowTexts(texts, symbol: "NOPE")

        #expect(unpricedRow.first == "NOPE", "\(texts)")
        #expect(unpricedRow.contains(TokenPricingSource.unpriced.rawValue), "\(texts)")
        #expect(!unpricedRow.contains { $0.hasPrefix(Self.currencyPrefix) }, "\(unpricedRow)")
    }

    /// S8: the tab lists the active accounts only. OFF is held by an archived account alone, and its
    /// sync value would price it, so it would show up on any all-accounts input.
    @Test(.renderedTextReadable) func `token settings leaves out tokens held only by inactive accounts`() async throws {
        let container = try makeContainer()
        let archived = Account(name: "Archived Wallet", kind: .wallet, dataSource: .zerion, isActive: false)
        let offline = Asset(symbol: "OFF", name: "Archived Coin", category: .other)
        container.mainContext.insert(archived)
        container.mainContext.insert(offline)
        container.mainContext.insert(Position(
            positionType: .idle,
            chain: .ethereum,
            tokens: [PositionToken(role: .balance, amount: 1, usdValue: 50, asset: offline)],
            account: archived,
            syncedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)))
        try container.mainContext.save()

        let texts = try await tokenSettingsTexts(over: container)

        #expect(texts.contains("ETH"), "\(texts)")
        #expect(texts.contains("USDC"), "\(texts)")
        #expect(!texts.contains("OFF"), "\(texts)")
        #expect(!texts.contains("Archived Coin"), "\(texts)")
    }

    /// T1: an open page shows its own edits without a projection build. The read model is built once
    /// and then held: ETH is ignored and NOPE takes ETH's price ID, in the store only.
    @Test(.renderedTextReadable) func `an edit shows while the read model stays the same`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let nope = Asset(symbol: "NOPE", name: "No Price", category: .other)
        context.insert(nope)
        context.insert(Position(
            positionType: .idle,
            chain: .ethereum,
            tokens: [PositionToken(role: .balance, amount: 2, usdValue: 0, asset: nope)],
            account: account,
            syncedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)))
        try context.save()
        let store = makeStore(section: .overview, container: container)
        try await Self.built(store)
        let projection = store.portfolio.projection
        let suiteName = "ViewRenderSmokeTests.tokenSettings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let size = CGSize(width: 1400, height: 2400)
        let page = render(
            TokenSettingsView(store: store)
                .modelContainer(container)
                .defaultAppStorage(defaults)
                .frame(width: size.width, height: size.height),
            size: size)
        let before = Self.accessibilityLabels(page)

        let eth = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "ETH" })
        context.insert(TokenPricingOverride(assetId: eth.id, isIgnored: true))
        context.insert(TokenPricingOverride(assetId: nope.id, coinGeckoIdOverride: "ethereum"))
        try context.save()
        var after = before
        let deadline = Date().addingTimeInterval(5)
        while !Self.rowTexts(after, symbol: "ETH").contains(TokenRowLabels.ignored), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            page.needsLayout = true
            page.layoutSubtreeIfNeeded()
            page.displayIfNeeded()
            after = Self.accessibilityLabels(page)
        }

        #expect(store.portfolio.projection == projection)
        #expect(!Self.rowTexts(before, symbol: "ETH").contains(TokenRowLabels.ignored), "\(before)")
        #expect(Self.rowTexts(after, symbol: "ETH").contains(TokenRowLabels.ignored), "\(after)")
        #expect(Self.rowTexts(before, symbol: "NOPE").contains(TokenPricingSource.unpriced.rawValue), "\(before)")
        #expect(Self.rowTexts(after, symbol: "NOPE").contains(TokenSettingsFormat.currency(6100, currency: .default)), "\(after)")
    }

    /// T1: with the dashboard never opened nothing is built, which is not "no matching tokens".
    @Test(.renderedTextReadable) func `token settings say that tokens load with the dashboard`() async throws {
        let container = try makeContainer()
        let loading = try await tokenSettingsTexts(OverviewModelWiringTests.unbuiltStore(), container: container) { TokenSettingsView(store: $0) }
        let failed = try await tokenSettingsTexts(OverviewModelWiringTests.unbuiltStore(buildError: "disk full"), container: container) {
            TokenSettingsView(store: $0)
        }

        #expect(loading.contains("Tokens load with the dashboard"), "\(loading)")
        #expect(failed.contains("Tokens unavailable") && failed.contains("disk full"), "\(failed)")
        #expect(!(loading + failed).contains("No matching tokens"))
    }

    /// The value line is the only text the row formats with the currency symbol; the amount has none.
    private static let currencyPrefix = "\(FiatCurrency.default.symbol) "

    /// One row's texts: from its symbol up to the next seeded row's symbol.
    private static func rowTexts(_ texts: [String], symbol: String) -> [String] {
        let rowSymbols: Set = ["ETH", "USDC", "NOPE", "RWD", "CLS"]
        let row = texts.drop { $0 != symbol }
        return [String](row.prefix(1)) + row.dropFirst().prefix { !rowSymbols.contains($0) }
    }

    /// The Tokens tab over the built read model.
    private func tokenSettingsTexts(over container: ModelContainer) async throws -> [String] {
        let store = makeStore(section: .overview, container: container)
        try await Self.built(store)
        return try await tokenSettingsTexts(store, container: container) { TokenSettingsView(store: $0) }
    }

    /// `view` rendered tall enough for every row, with the settings on a fresh defaults suite, and read
    /// while that suite still exists, once `isReady` or after two seconds: the Settings window lays its
    /// lazy rows out a turn later.
    private func tokenSettingsTexts(
        _ store: StoreOf<AppFeature>,
        container: ModelContainer,
        until isReady: ([String]) -> Bool = { _ in true },
        view: (StoreOf<AppFeature>) -> some View) async throws -> [String] {
        let suiteName = "ViewRenderSmokeTests.tokenSettings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let size = CGSize(width: 1400, height: 2400)
        let hostingView = render(
            view(store)
                .modelContainer(container)
                .defaultAppStorage(defaults)
                .environment(\.colorScheme, .dark)
                .frame(width: size.width, height: size.height),
            size: size)
        var texts = Self.accessibilityLabels(hostingView)
        let deadline = Date().addingTimeInterval(2)
        while !isReady(texts), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            hostingView.layoutSubtreeIfNeeded()
            texts = Self.accessibilityLabels(hostingView)
        }
        return texts
    }
}

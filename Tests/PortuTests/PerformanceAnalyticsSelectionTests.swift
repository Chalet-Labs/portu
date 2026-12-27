import Foundation
@testable import Portu
import PortuCore
import SwiftData
import Testing

/// What Performance derives from the selected account, once from the projection and once from the
/// account's model as the page did before #124 (spec F2). The wallet has its addresses and tokens
/// stored out of order, an address twice and a contract held twice, which the projection sorts and
/// deduplicates.
@MainActor
struct PerformanceAnalyticsSelectionTests {
    private typealias Fixture = PortfolioValuationFixture

    private static let asOf = Fixture.noon(0)
    private static let accountID = Fixture.uuid(1)
    private static let evm = "0x1111111111111111111111111111111111111111"
    private static let solana = "8BH9pjtgyZDC4iAQH5ZiYDZ1MDWC98xki2V8NzqqKW3K"

    private static func makeContainer(isActive: Bool) throws -> ModelContainer {
        let container = try ModelContainerFactory().makeInMemory()
        let context = container.mainContext
        let account = Account(id: accountID, name: "Wallet", kind: .wallet, dataSource: .zerion, isActive: isActive)
        let tokens = [(Chain.optimism, "0xbb"), (.arbitrum, "0xaa"), (.optimism, "0xbb")].map { chain, contract in
            PositionToken(
                role: .balance,
                amount: 1,
                usdValue: 1,
                asset: Asset(symbol: contract, name: contract, upsertChain: chain, upsertContract: contract))
        }
        account.positions = [Position(positionType: .idle, tokens: tokens, account: account)]
        context.insert(account)
        for (chain, address) in [(Chain.solana, solana), (.optimism, evm), (.base, evm), (.base, evm)] {
            context.insert(WalletAddress(chain: chain, address: address, account: account))
        }
        try context.save()
        return container
    }

    /// The input the page built from the account's model on master.
    private static func modelInput(_ container: ModelContainer) throws -> PortfolioAnalyticsAccountInput? {
        let accounts = try container.mainContext.fetch(FetchDescriptor<Account>())
        guard let account = accounts.first(where: { $0.id == accountID }) else { return nil }
        return PortfolioAnalyticsAccountInput(
            id: account.id,
            dataSource: account.dataSource,
            isActive: account.isActive,
            addresses: account.addresses.map { PortfolioAnalyticsAddressInput(chain: $0.chain, address: $0.address) },
            implementations: account.positions.flatMap(\.tokens).compactMap {
                OnchainTokenIdentity(chain: $0.asset?.upsertChain, contractAddress: $0.asset?.upsertContract)
            })
    }

    private static func projectedInput(_ container: ModelContainer) async throws -> PortfolioAnalyticsAccountInput? {
        let projection = try await PortfolioProjectorClient.makeProjector(modelContainer: container)
            .build(PortfolioProjectionRequest(isHistoricalBackfillEnabled: true, now: asOf))
        return projection.accounts.first { $0.id == accountID }?.analytics
    }

    private static func state(scope: String? = nil) -> PerformanceFeature.State {
        var state = PerformanceFeature.State()
        state.selectedAccountId = accountID
        state.analytics.isAvailable = true
        state.analytics.selectedWalletScopeFingerprint = scope
        return state
    }

    /// Everything derived from `projected` equals what is derived from `model`, under `state`.
    private static func expectEqualSelection(
        _ projected: PortfolioAnalyticsAccountInput?,
        _ model: PortfolioAnalyticsAccountInput?,
        in state: PerformanceFeature.State) {
        let projectedContext = state.analyticsContext(account: projected, currency: .eur, asOf: asOf)
        let modelContext = state.analyticsContext(account: model, currency: .eur, asOf: asOf)

        #expect(projectedContext == modelContext)
        #expect(projected.map(PortfolioAnalyticsScopeFactory.scopeOptions) == model.map(PortfolioAnalyticsScopeFactory.scopeOptions))
        #expect(state.historyScopeFingerprint(account: projected, context: projectedContext)
            == state.historyScopeFingerprint(account: model, context: modelContext))
        #expect(state.analyticsTaskID(account: projected, currency: .eur) == state.analyticsTaskID(account: model, currency: .eur))
    }

    @Test(arguments: [true, false])
    func `the projection's account derives what its model did`(isActive: Bool) async throws {
        let container = try Self.makeContainer(isActive: isActive)
        let projected = try #require(try await Self.projectedInput(container))
        let model = try #require(try Self.modelInput(container))
        let state = Self.state()

        Self.expectEqualSelection(projected, model, in: state)

        let context = try #require(state.analyticsContext(account: projected, currency: .eur, asOf: Self.asOf))
        #expect(context.isAccountActive == isActive)
        #expect(context.implementations.count == 2, "the contract held twice counts once")
        #expect(state.historyScopeFingerprint(account: projected, context: context) == context.scope.fingerprint)

        // One address of the two covers only part of the account, so the chart gets no history.
        let options = PortfolioAnalyticsScopeFactory.scopeOptions(account: projected)
        #expect(options.count == 3)
        let partial = try Self.state(scope: #require(options.last).id)
        Self.expectEqualSelection(projected, model, in: partial)
        let partialContext = partial.analyticsContext(account: projected, currency: .eur, asOf: Self.asOf)
        #expect(partial.historyScopeFingerprint(account: projected, context: partialContext) == nil)
    }

    @Test func `a deleted account leaves no selection to analyze`() async throws {
        let container = try Self.makeContainer(isActive: true)
        let context = container.mainContext
        for account in try context.fetch(FetchDescriptor<Account>()) {
            context.delete(account)
        }
        try context.save()

        let projected = try await Self.projectedInput(container)
        let model = try Self.modelInput(container)

        #expect(projected == nil)
        #expect(model == nil)
        Self.expectEqualSelection(projected, model, in: Self.state())
    }
}

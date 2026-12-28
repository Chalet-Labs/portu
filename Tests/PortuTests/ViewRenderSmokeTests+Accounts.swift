import AppKit
import Foundation
@testable import Portu
import PortuCore
import SwiftData
import SwiftUI
import Testing

/// Accounts rendered over the in-memory store and read back from its table (S9). The seeded
/// Primary Wallet holds ETH 2 (synced at 6000, live 3050) and an Aave V3 USDC supply of 4000 and
/// borrow of 500 (live 1), so its balance is 6100 + 3500 = 9600 against a provider total of 9500.
extension ViewRenderSmokeTests {
    /// "Number changes → Accounts": the balance is Σ contributions at the live value, and the new
    /// "Provider total at last sync" tooltip shows on wallet and manual accounts (AGENT-DECIDED 12).
    /// The manual account's 1 ETH was entered at 3000 and is now live at 3050. U6: the exchange
    /// stored its 1 ETH at 0, so its live balance has no tooltip. Rows are in name order.
    @Test(.renderedTextReadable) func `accounts show live balances with the provider total tooltip`() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let eth = try #require(context.fetch(FetchDescriptor<Asset>()).first { $0.symbol == "ETH" })
        let manual = Account(name: "Cold Storage", kind: .manual, dataSource: .manual)
        let kraken = Account(name: "Kraken", kind: .exchange, exchangeType: .kraken, dataSource: .exchange)
        context.insert(manual)
        context.insert(kraken)
        context.insert(Position(
            positionType: .idle,
            netUSDValue: 3000,
            tokens: [PositionToken(role: .balance, amount: 1, usdValue: 3000, asset: eth)],
            account: manual))
        context.insert(Position(
            positionType: .idle,
            netUSDValue: 0,
            tokens: [PositionToken(role: .balance, amount: 1, usdValue: 0, asset: eth)],
            account: kraken))
        try context.save()

        let (cells, code) = try await readAccountBalances(in: container)
        let currency = { (value: Decimal) in AccountsFormat.currency(value, code: code) }
        let help = { (value: Decimal) in AccountsFormat.providerTotalHelp(value, code: code) }

        try #require(cells.count == 3, "\(cells)")
        #expect(cells.map(\.texts) == [[currency(3050)], [currency(3050)], [currency(9600)]], "\(cells)")
        #expect(cells.map(\.help) == [help(3000), nil, help(9500)], "\(cells)")
    }

    struct BalanceCell: Equatable {
        let texts: [String]
        let help: String?
    }

    /// Each row's Balance cell: its texts and its tooltip. `Table` keeps its cells out of the
    /// accessibility tree, so they are read from the table view itself.
    private static func balanceCells(_ view: NSView) -> [BalanceCell] {
        guard
            let table = tableView(in: view),
            let column = table.tableColumns.firstIndex(where: { $0.title == "Balance" })
        else { return [] }
        return (0 ..< table.numberOfRows).compactMap { row in
            table.view(atColumn: column, row: row, makeIfNecessary: true).map { cell in
                BalanceCell(texts: OverviewModelWiringTests.accessibilityTexts(cell), help: helpText(cell))
            }
        }
    }

    /// The first tooltip in the element's subtree, read through `accessibilityHelp`.
    static func helpText(_ element: Any) -> String? {
        let object = element as AnyObject
        let selector = NSSelectorFromString("accessibilityHelp")
        if
            let object = object as? NSObject,
            object.responds(to: selector),
            let help = object.perform(selector)?.takeUnretainedValue() as? String,
            !help.isEmpty {
            return help
        }
        for child in object.accessibilityChildren?() ?? [] {
            if let help = helpText(child) {
                return help
            }
        }
        return nil
    }

    /// C6: the row can lag a save, so an action finds the stored account by ID and never toggles it.
    @Test func `an account action needs the stored account`() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let accountID = account.id
        context.insert(Account(name: "Other", kind: .manual, dataSource: .manual))
        try context.save()

        #expect(try AccountSheetSaveCoordinator.account(accountID, in: context) === account)

        context.delete(account)
        try context.save()

        #expect(throws: AccountSheetSaveError.missingEditedAccount) {
            try AccountSheetSaveCoordinator.account(accountID, in: context)
        }
    }

    /// C6: a second Deactivate on a row that hasn't caught up with the first must not reactivate.
    @Test func `a repeated deactivate keeps the account off`() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let row = AccountRowData(
            id: account.id, name: account.name, group: "", address: "", type: "", balance: 0, dataSource: .zerion, isActive: true, lastSyncError: nil)

        for _ in 0 ..< 2 {
            try AccountSheetSaveCoordinator.toggleActive(row, in: context)
            #expect(!account.isActive)
        }
        #expect(!context.hasChanges)
    }

    /// C6: the edit sheet shows the account it was opened for, and says so once that is deleted.
    @Test(.renderedTextReadable) func `the edit sheet follows its account's existence`() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let account = try #require(context.fetch(FetchDescriptor<Account>()).first)
        let accountID = account.id
        let store = makeStore(section: .accounts)
        let texts = {
            Self.accessibilityLabels(self.render(
                EditAccountSheet(
                    accountID: accountID,
                    syncState: AccountSheetSyncState(isSyncing: false, isSyncBlocked: false),
                    store: store,
                    secretStore: InMemorySecretStore())
                    .modelContainer(container),
                size: CGSize(width: 600, height: 700)))
        }

        #expect(!texts().contains("Account not found"))
        context.delete(account)
        try context.save()
        #expect(texts().contains("Account not found"))
    }

    /// The table over the built read model: its Balance cells and the currency code they are in.
    private func readAccountBalances(in container: ModelContainer) async throws -> (cells: [BalanceCell], currencyCode: String) {
        let store = makeStore(section: .accounts, container: container)
        try await Self.built(store)
        let view = render(
            AccountsView(store: store, secretStore: InMemorySecretStore())
                .modelContainer(container)
                .frame(width: 1400, height: 900))
        return try (Self.balanceCells(view), #require(store.portfolio.pages.currencyCode))
    }
}

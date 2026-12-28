import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftData
import SwiftUI

/// The edit sheet over the stored account. It queries that one account, so a deletion while the
/// sheet is open shows, and whether the account can sync stays current.
struct EditAccountSheet: View {
    let accountID: UUID
    let syncState: AccountSheetSyncState
    let store: StoreOf<AppFeature>
    let secretStore: any SecretStore

    @Query private var accounts: [Account]

    init(accountID: UUID, syncState: AccountSheetSyncState, store: StoreOf<AppFeature>, secretStore: any SecretStore) {
        self.accountID = accountID
        self.syncState = syncState
        self.store = store
        self.secretStore = secretStore
        _accounts = Query(filter: #Predicate<Account> { $0.id == accountID })
    }

    var body: some View {
        if let account = accounts.first {
            AddAccountSheet(
                mode: .edit(accountID),
                account: account,
                isSyncing: syncState.isSyncing,
                canSync: account.isSyncable,
                isSyncBlocked: syncState.isSyncBlocked,
                onSync: { id in store.send(.accountSyncTapped(id)) },
                secretStore: secretStore)
        } else {
            VStack(spacing: 12) {
                Text("Account not found")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(PortuTheme.dashboardText)
                Button("Close") {
                    store.send(.accounts(.accountSheetDismissed))
                }
            }
            .frame(width: 420, height: 180)
            .background(PortuTheme.dashboardPanelBackground)
        }
    }
}

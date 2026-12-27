import ComposableArchitecture
import SwiftUI

/// Starts and stops polling with a page's IDs from the portfolio read model (#123). Polling stays
/// owned by the page until #101: each mounts its own driver and stops polling when it disappears.
/// The driver sits in its own view so a revaluation re-evaluates only this small body, not the
/// page's; polling restarts only when the set of IDs changes. It polls nothing before the first
/// projection build, so launch never starts a watchlist-only poll first.
struct PricePollingDriver: View {
    let store: StoreOf<AppFeature>
    /// Reads the IDs, `nil` before the first build. Called in `body`, whose observation tracks it.
    let pollingIDs: (StoreOf<AppFeature>) -> [String]?

    var body: some View {
        let pollingIDs = pollingIDs(store)

        Color.clear
            // Live prices reorder ranked IDs. Polling is identified by the set, which only changes
            // when a token really enters or leaves.
            .task(id: pollingIDs.map(Set.init)) {
                guard let pollingIDs else { return }
                if pollingIDs.isEmpty {
                    store.send(.stopPricePolling)
                } else {
                    store.send(.startPricePolling(pollingIDs))
                }
            }
    }
}

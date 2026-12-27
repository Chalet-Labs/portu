import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

struct OverviewView: View {
    let store: StoreOf<AppFeature>
    @Environment(AppState.self) private var appState

    var body: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width >= 1080

            Group {
                if isWide {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            pageHeader
                                .padding(.horizontal, DashboardStyle.pagePadding)
                                .padding(.top, DashboardStyle.pagePadding)
                                .padding(.bottom, 10)

                            mainScrollColumn
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        InspectorPanel(store: store)
                            .frame(width: PortuTheme.dashboardInspectorWidth + OverviewLayout.inspectorRailWidthAdjustment)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        pageHeader
                            .padding(.horizontal, DashboardStyle.pagePadding)
                            .padding(.top, DashboardStyle.pagePadding)
                            .padding(.bottom, 10)

                        compactScrollColumn
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(PortuTheme.dashboardBackground)
        }
        .dashboardPage()
        .background {
            PricePollingDriver(store: store) { $0.portfolio.valued?.pricePollingIDs }
        }
        .onDisappear {
            store.send(.stopPricePolling)
        }
    }

    private var pageHeader: some View {
        DashboardPageHeader("Overview") {
            DashboardHeaderSyncActions(
                lastPriceUpdate: store.lastPriceUpdate,
                isSyncing: appState.syncStatus.isSyncing) {
                    appState.onSyncRequested?()
                }
        }
    }

    private var mainScrollColumn: some View {
        ScrollView {
            overviewMainContent
                .padding(.horizontal, DashboardStyle.pagePadding)
                .padding(.bottom, DashboardStyle.pagePadding)
        }
        .background(PortuTheme.dashboardBackground)
    }

    private var compactScrollColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PortuTheme.dashboardContentSpacing) {
                overviewMainContent
                InspectorPanel(store: store, showsLeadingDivider: false)
                    .dashboardCard(horizontalPadding: 0, verticalPadding: 0)
            }
            .padding(.horizontal, DashboardStyle.pagePadding)
            .padding(.bottom, DashboardStyle.pagePadding)
        }
        .background(PortuTheme.dashboardBackground)
    }

    private var overviewMainContent: some View {
        let portfolio = store.scope(state: \.portfolio, action: \.portfolio)

        return VStack(alignment: .leading, spacing: PortuTheme.dashboardContentSpacing) {
            DashboardCard {
                HStack(alignment: .top, spacing: 22) {
                    OverviewTopBar(store: portfolio)
                        .frame(width: 260, alignment: .leading)

                    PortfolioValueChart(store: portfolio)
                        .frame(maxWidth: .infinity)
                }
            }

            OverviewSummaryCards(store: portfolio)

            OverviewPositionTabs(store: portfolio)
                .dashboardCard(horizontalPadding: 0, verticalPadding: 0)
        }
    }
}

enum OverviewLayout {
    static let inspectorRailWidthAdjustment: CGFloat = 22
}

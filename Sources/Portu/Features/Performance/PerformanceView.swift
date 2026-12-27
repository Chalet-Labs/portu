import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

struct PerformanceView: View {
    let store: StoreOf<AppFeature>

    var body: some View {
        // Read here, not in a `ForEach` or `Chart` closure, so the body's observation tracks it.
        let performance = store.performance
        let currency = store.selectedCurrency
        let settings = store.portfolio.settings
        let accounts = store.portfolio.projection?.accounts ?? []

        let currencyCode = currency.displayCode
        let accountInput = accounts.first { $0.id == performance.selectedAccountId }?.analytics
        let analyticsContext = performance.analyticsContext(account: accountInput, currency: currency, asOf: .now)
        let dataTaskID = PerformanceDataTaskID(
            isObservingSaves: performance.isObservingSaves,
            accountId: performance.selectedAccountId,
            range: performance.selectedRange,
            chartMode: performance.chartMode,
            analyticsScopeFingerprint: performance.historyScopeFingerprint(account: accountInput, context: analyticsContext),
            displayCurrency: currency,
            currentUSDToDisplayRate: store.currentUSDToDisplayRate,
            dashboard: settings.dashboard,
            historicalBackfillEnabled: settings.isHistoricalBackfillEnabled,
            dataRevision: performance.dataRevision)

        return ScrollView {
            VStack(alignment: .leading, spacing: PortuTheme.dashboardContentSpacing) {
                PerformancePageHeader(
                    isLoading: performance.isDataLoading,
                    error: performance.dataLoadError)

                controlStrip(
                    accounts: accounts.filter(\.isActive),
                    chartMode: performance.chartMode,
                    isPnLAvailable: performance.analytics.isAvailable)

                DashboardCard(horizontalPadding: 18, verticalPadding: 16) {
                    switch performance.chartMode {
                    case .value:
                        ValueChartMode(
                            data: performance.valueChartData,
                            historyStatus: performance.analytics.historyStatus,
                            currencyCode: currencyCode)
                    case .assets:
                        AssetsChartMode(
                            categories: performance.categories,
                            chartData: performance.assetChartPoints,
                            store: store)
                    case .valueChange:
                        ValueChangeChartMode(
                            series: performance.valueChangeSeries(in: currency),
                            currencyCode: currencyCode,
                            store: store)
                    case .pnl:
                        WalletPnLChartMode(
                            store: store,
                            context: analyticsContext,
                            scopeOptions: accountInput.map(PortfolioAnalyticsScopeFactory.scopeOptions) ?? [])
                    }
                }

                PerformanceBottomPanel(
                    data: performance.bottomPanelData,
                    currencyCode: currencyCode,
                    historicalBackfillEnabled: settings.isHistoricalBackfillEnabled)
                    .dashboardCard(horizontalPadding: 18, verticalPadding: 16)
            }
            .padding(DashboardStyle.pagePadding)
        }
        .dashboardPage()
        .task(id: dataTaskID) {
            guard dataTaskID.isObservingSaves else { return }
            // Live prices are read here and not in `body`: a price tick then never re-evaluates
            // the page or restarts the load. The load reads the stored closes itself.
            store.send(.performance(.dataRequested(dataTaskID.request(
                asOf: .now,
                livePricesUSD: store.livePricesUSD))))
        }
        .task(id: performance.analyticsTaskID(account: accountInput, currency: currency)) {
            if let context = store.performance.analyticsContext(account: accountInput, currency: currency, asOf: .now) {
                store.send(.performance(.analytics(.load(context))))
            } else {
                store.send(.performance(.analytics(.selectionUnavailable)))
            }
        }
        // One model-boundary hook covers every writer: sync snapshots, analytics/price/FX
        // caches, category-rule and override edits from the separate Settings scene, and
        // manual position saves. Retention prunes delete in the store and post no didSave of
        // their own; the sync's save that follows them inserts snapshots, which is what reloads
        // the page. The feature owns the subscription and the debounce, so body recomputation
        // cannot reset a pending reload. The first load waits for the subscription.
        .onAppear {
            store.send(.performance(.screenEntered))
        }
        .onDisappear {
            store.send(.performance(.screenExited))
            store.send(.performance(.analytics(.featureExited)))
        }
    }

    /// The arguments are what the pickers' `ForEach`es show, read in `body`.
    private func controlStrip(
        accounts: [PortfolioAccountEntry],
        chartMode: PerformanceChartMode,
        isPnLAvailable: Bool) -> some View {
        HStack(spacing: 10) {
            Picker("Account", selection: Binding(
                get: { store.performance.selectedAccountId },
                set: { store.send(.performance(.accountSelected($0))) })) {
                    Text("All Accounts").tag(nil as UUID?)
                    ForEach(accounts) { account in
                        Text(account.name).tag(account.id as UUID?)
                    }
                }
                .frame(width: 220)

            if chartMode != .pnl {
                Picker("Range", selection: Binding(
                    get: { store.performance.selectedRange },
                    set: { store.send(.performance(.timeRangeChanged($0))) })) {
                        ForEach(ChartTimeRange.allCases, id: \.self) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 300)
            }

            Picker("Mode", selection: Binding(
                get: { store.performance.chartMode },
                set: { store.send(.performance(.chartModeChanged($0))) })) {
                    ForEach(PerformanceChartMode.allCases.filter { $0 != .pnl || isPnLAvailable }, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: isPnLAvailable ? 300 : 220)

            Spacer(minLength: 0)
        }
        .dashboardControl()
        .dashboardCard(horizontalPadding: 10, verticalPadding: 10)
    }

    /// Identity for the off-main-actor load. Deliberately excludes the concrete window
    /// start: `ChartTimeRange.startDate` is relative to `.now`, so including it would
    /// make every body pass a fresh identity and relaunch the load forever. The range
    /// enum plus `dataRevision` capture every real reason to refetch.
    ///
    /// Live prices are left out too: they change on every polling tick, which is no reason to
    /// reload; a load that does fire is handed the prices of that moment instead. Of the read
    /// model, only the display settings, the backfill flag and the selected account's scope count:
    /// a watchlist edit or a rebuilt projection reloads nothing by itself.
    private struct PerformanceDataTaskID: Equatable {
        /// Nothing loads while this is false; turning true starts the first load of a visit.
        var isObservingSaves: Bool
        var accountId: UUID?
        var range: ChartTimeRange
        var chartMode: PerformanceChartMode
        var analyticsScopeFingerprint: String?
        var displayCurrency: FiatCurrency
        var currentUSDToDisplayRate: Decimal
        var dashboard: TokenDashboardSettings
        var historicalBackfillEnabled: Bool
        var dataRevision: Int

        func request(asOf date: Date, livePricesUSD: [String: Decimal]) -> PerformanceDataRequest {
            PerformanceDataRequest(
                accountId: accountId,
                startDate: range.startDate(at: date),
                range: range,
                asOf: date,
                chartMode: chartMode,
                analyticsScopeFingerprint: analyticsScopeFingerprint,
                displayCurrency: displayCurrency,
                currentUSDToDisplayRate: currentUSDToDisplayRate,
                livePricesUSD: livePricesUSD,
                minimumDashboardValue: dashboard.minimumDashboardValue,
                hideUnpriced: dashboard.hideUnpriced,
                hideDust: dashboard.hideDust,
                historicalBackfillEnabled: historicalBackfillEnabled)
        }
    }
}
